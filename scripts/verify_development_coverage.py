"""Audit complete native invocations across immutable sources, offline after CMS decryption.

No GitHub requests, secret handling, dispatch or release qualification. Both the downloaded
GitHub ZIP and the decrypted evidence ZIP are pinned before selecting an older invocation.
A historical pass is never a substitute for verifying all jobs of the new run together.
"""
import argparse
import ast
from collections import Counter
from functools import lru_cache
import hashlib
import io
import json
from pathlib import Path, PurePosixPath
import re
import subprocess
import zipfile

import workflow_development as dev
import development_host_log
from development_schedule import assignment, baseline, group_id, require, scheme
from device_registry import REGISTRY_PATH, load_registry


def sha(data):
    return hashlib.sha256(data).hexdigest()


def digest(obj):
    return sha(json.dumps(obj, sort_keys=True, separators=(',', ':')).encode())


def git(*args, data=None):
    return subprocess.run(['git', *args], input=data, cwd=dev.ROOT,
                          stdout=subprocess.PIPE, check=True).stdout


@lru_cache(maxsize=4)
def source_at(revision):
    """Hash the original Git blobs, independently of working tree or local line endings."""
    require(re.fullmatch('[0-9a-f]{40}', revision), 'Full source SHA required')
    files = {}
    for item in git('ls-tree', '-r', '-z', revision).split(b'\0'):
        if item:
            meta, path = item.split(b'\t', 1)
            mode, kind, ref = meta.split()
            require(mode in (b'100644', b'100755') and kind == b'blob', 'Nonregular tracked input')
            files[path.decode()] = ref
    stream = io.BytesIO(git('cat-file', '--batch', data=b''.join(ref+b'\n' for ref in files.values())))
    result = {}
    for name, ref in files.items():
        oid, kind, length = stream.readline().split()
        body = stream.read(int(length))
        require(oid == ref and kind == b'blob' and len(body) == int(length)
                and stream.read(1) == b'\n', 'Invalid Git blob')
        result[name] = sha(body)
    require(not stream.read(1), 'Unexpected Git content')
    return result


def historical_specs(plan, revision, partition):
    """Read declaration data as literals. Never import or execute scripts from old revisions."""
    require(plan['schema'] in (2, 3), 'History requires grouped evidence')
    text = git('show', f'{revision}:scripts/task3_test_inventory.py').decode()
    assignments = {s.targets[0].id: s.value for s in ast.parse(text).body
                   if isinstance(s, ast.Assign) and isinstance(s.targets[0], ast.Name)}
    files = ast.literal_eval(assignments['FILES'])
    # Refuse to reinterpret an older parameter matrix under today's signatures.
    matrix = assignments['PARAMETERIZED']
    for i, key in enumerate(matrix.keys):
        if isinstance(key, ast.Name) and key.id == 'MIGRATION_TEST':
            matrix.keys[i] = assignments['MIGRATION_TEST']
    require(ast.literal_eval(matrix) == dev.inventory.PARAMETERIZED, 'Parameter matrix changed')
    specs = dev.groups.expand(plan, reviewed_files=files)
    require(dev.groups.selection_digest(specs) == plan['expanded_sha256'], 'Frozen expansion drift')
    if plan['schema'] == 3:
        dev.schedule.impact.check_source(plan, dev.ROOT, revision, check_base=True)
        return assignment(plan, specs, files)[partition]  # History of history is never imported.
    require(partition in plan['scheme_partitions'], 'Unknown source partition')
    return [s for s in specs if s['scheme'] == partition]


def archive_receipt(folder, revision, run, partition, branch):
    """The trusted collector verifies the GitHub digest and decrypts the CMS locally."""
    record, = (folder/'github').glob('*.json')
    meta = json.loads(record.read_bytes())
    archive = record.with_suffix('.zip')
    packed = archive.read_bytes()
    workflow = meta['workflow_run']
    require(meta['name'] == f'development-evidence-{partition}-{run}-{revision}' and
            str(workflow['id']) == run and workflow['head_sha'] == revision and
            workflow['head_branch'] == branch and str(meta['id']) == record.stem and
            workflow['head_repository_id'] == workflow['repository_id'] == 1435377188 and
            meta['size_in_bytes'] == len(packed) and meta['digest'] == 'sha256:' + sha(packed),
            'Wrong workflow, source or artifact digest')
    with zipfile.ZipFile(io.BytesIO(packed)) as outer:
        require(outer.namelist() == ['development-evidence.cms'] and not outer.testzip(),
                'Unexpected CMS container')
    return dict(source=revision, run_id=run, partition=partition, artifact_sha256=sha(packed),
                evidence_sha256=dev.sha(folder/'development-evidence.zip'))


def checked_runtime(spec, counts, tree, summary, simulator):
    dev.groups.check_result(spec, counts, tree, summary)
    config, = summary['devicesAndConfigurations']
    require(config['passedTests'] == counts['executions'] and
            config['expectedFailures'] == config['failedTests'] == config['skippedTests'] == 0,
            'Wrong result totals')
    return runtime_identity(config['device'], simulator)


def runtime_identity(device, simulator):
    require(device['platform'] == 'iOS Simulator' and device['deviceId'] == simulator['udid']
            and device['osVersion'] == simulator['runtime_version'] and device['osBuildNumber']
            and device['architecture'] == simulator['architecture'] == 'arm64'
            and device['modelName'] == simulator['device_name'] and simulator['physical_device'] is False,
            'Wrong simulator')
    return {k: device[k] for k in ('platform', 'architecture', 'modelName', 'osVersion', 'osBuildNumber')}


def check_group(spec, invocation, log, counts, tree, summary, simulator, cases):
    require(invocation['status'] == 'passed' and invocation['invocation_started'] is True
            and invocation['target'] == spec['target'] and invocation['exit_code'] == 0
            and not invocation['timed_out'] and not invocation['case_timed_out'], 'Failed native group')
    parsed = development_host_log.parse(str(invocation['index']), spec, log, 0, False, action='test-without-building')
    require(parsed == counts and parsed['executions'] == invocation['executions'], 'Native log drift')
    runtime = checked_runtime(spec, counts, tree, summary, simulator)
    events = {event['name']: event for event in parsed['events']['cases']}
    for (file, name), case in zip(spec['pairs'], cases, strict=True):
        require(case['file'] == file and case['name'] == name and case['target'] == spec['target']
                and case['status'] == case['invocation_status'] == 'passed'
                and case['executions'] == dev.groups.executions(name) and case['log_sha256'] == sha(log)
                and case['start_line'] == events[name]['starts'][0]['line']
                and case['finish_line'] == events[name]['finishes'][0]['line'], 'Case attribution drift')
    return runtime


def isolate_console_error(spec, invocation, log, tree, summary, simulator, cases):
    """Diagnose an old collector failure. Never return a passing receipt for this group."""
    require(spec['kind'] == 'host' and invocation['target'] == spec['target']
            and invocation['status'] == 'failed' and invocation['error'] == 'Impure/incomplete events'
            and invocation['invocation_started'] is True and invocation['exit_code'] == 0
            and not invocation['timed_out'] and not invocation['case_timed_out']
            and not invocation.get('export_error') and 'executions' not in invocation,
            'Cannot isolate a test, build or export failure')
    for (file, name), row in zip(spec['pairs'], cases, strict=True):
        require(row['target'] == spec['target'] and row['file'] == file and row['name'] == name
                and row['invocation_status'] == 'failed' and row['status'] == 'unverified'
                and 'executions' not in row, 'Invalid excluded group receipt')
    parsed = development_host_log.parse(str(invocation['index']), spec, log, 0, False, action='test-without-building')
    spans = parsed['events'].get('host_interleaves')
    require(spans and parsed['log_sha256'] == sha(log), 'No confirmed console interleave')
    runtime = checked_runtime(spec, parsed, tree, summary, simulator)
    return runtime, dict(group=group_id(spec), log_sha256=sha(log), reason=invocation['error'],
                         spans=[{k: s[k] for k in ('name', 'field', 'line', 'end_line', 'raw_span_sha256')}
                                for s in spans])


def exclude_host_assertion(spec, invocation, log, tree, summary, simulator, cases):
    """Account for one completed, failed host suite. No case in this invocation gets credit."""
    layers = invocation.get('layers', {})
    business = layers.get('business', {})
    require(spec['kind'] == 'host' and invocation['target'] == spec['target'] == 'YueJingHostTests'
            and invocation['status'] == layers.get('native_status') == 'failed'
            and business.get('outcome') == 'assertion_failed' and invocation['invocation_started'] is True
            and invocation['exit_code'] == 65 and not invocation['timed_out'] and not invocation['case_timed_out']
            and not invocation.get('error') and not invocation.get('export_error') and 'executions' not in invocation
            and layers.get('export') == {'error': None, 'sections': {'summary': 'readable', 'tests': 'readable'}},
            'Expected a completed host assertion with readable results')
    for (file, name), row in zip(spec['pairs'], cases, strict=True):
        require(row['target'] == spec['target'] and row['file'] == file and row['name'] == name
                and row['invocation_status'] == 'failed' and row['status'] == 'unverified'
                and name not in dev.inventory.PARAMETERIZED and 'executions' not in row,
                'Ambiguous or credited case in failed suite')
    suite, = {Path(file).stem for file, _ in spec['pairs']}
    expected = {suite+'/'+name+'()' for name in spec['cases']}
    n = len(expected)
    config, = summary['devicesAndConfigurations']
    failure, = summary['testFailures']
    failed = failure['testIdentifierString']
    require(n == len(cases) and summary['result'] == 'Failed' and summary['totalTestCount'] == n
            and all(r['expectedFailures'] == r['skippedTests'] == 0 and r['failedTests'] == 1
                    and r['passedTests'] == n-1 for r in (summary, config))
            and tree['devices'] == [config['device']] and failed in expected
            and failure['targetName'] == spec['target'] and failure['testName'] == failed.split('/')[1]
            and failure['failureText'].startswith('Expectation failed: '), 'Mismatched assertion summary')
    node, = tree['testNodes']
    for kind, owner in [('Test Plan', spec['scheme']), ('Unit test bundle', spec['target']), ('Test Suite', suite)]:
        require(node['nodeType'] == kind and node['name'] == owner and node['result'] == 'Failed',
                'Wrong result path for failed suite')
        if kind != 'Test Suite':
            node, = node['children']
    require(Counter(c['nodeIdentifier'] for c in node['children']) == Counter(expected),
            'Missing, duplicate or unrelated cases in failed suite')
    for case in node['children']:
        key = case['nodeIdentifier']
        require(case['nodeType'] == 'Test Case' and key == suite + '/' + case['name'],
                'Wrong case identity in failed suite')
        if key == failed:
            issue, = case['children']
            require(case['result'] == issue['result'] == 'Failed' and issue['nodeType'] == 'Failure Message'
                    and issue['name'].endswith(': ' + failure['failureText']), 'Wrong failure leaf')
        else:
            require(case['result'] == 'Passed' and not case.get('children'), 'Additional failure or skip')

    lines = log.decode('utf8').splitlines()
    first = business['first_assertion']
    ident = re.escape(failure['testName'])
    problem = re.fullmatch(r'✘ Test ' + ident + r' recorded an issue at ' + re.escape(suite)
                           + r'\.swift:(\d+):\d+: (Expectation failed: .+)', first['message'])
    require(problem and 0 < first['line'] <= len(lines) and lines[first['line']-1] == first['message']
            and failure['failureText'].split(' - ', 1)[0] == problem[2]
            and issue['name'] == f"{suite}.swift:{problem[1]}: {failure['failureText']}",
            'Raw assertion differs from Xcode')
    failures = [line for line in lines if line.startswith('✘')]
    require(len(failures) == 4 and failures[0] == first['message']
            and all(re.fullmatch(r'✘ ' + label + r' failed after [\d.]+ seconds with 1 issue\.', line)
                    for label, line in zip(('Test '+ident, 'Suite '+re.escape(suite), f'Test run with {n} tests'),
                                           failures[1:], strict=True))
            and lines.count('** TEST EXECUTE FAILED **') == 1 and '** TEST EXECUTE SUCCEEDED **' not in lines,
            'Incomplete native failure events')
    starts = Counter(x for x in lines if x.startswith('◇ Test ') and x != '◇ Test run started.')
    passed = Counter(x.partition(' passed after ')[0] for x in lines if x.startswith('✔ Test '))
    require(starts == Counter('◇ Test ' + k.split('/')[1] + ' started.' for k in expected)
            and passed == Counter('✔ Test ' + k.split('/')[1] for k in expected-{failed}),
            'Unexpected host test events in excluded suite')
    return runtime_identity(config['device'], simulator), dict(
        group=group_id(spec), log_sha256=sha(log), reason='assertion_failed',
        failed_identifier=failed, line=first['line'], result_sha256=digest(tree))


def paired_receipt(folder, z, plan, partition, source, run, raw_digest, simulator, *, history):
    """Anchor each phase to the same GitHub job, but a distinct encrypted upload."""
    from workflow_single_mac import APP, JOB, check_created, device, read
    parent = folder.parent
    run_meta = read(parent/'run.json')
    jobs = read(parent/'jobs.json')
    matches = [j for j in jobs['jobs'] if j['name'] == JOB]
    require(len(matches) == 1 and jobs['total_count'] == len(jobs['jobs'])
            and [j['conclusion'] for j in jobs['jobs'] if j['name'] == 'admission'] == ['success'],
            'Missing or duplicate single Mac job or admission')
    job = matches[0]
    require(str(run_meta['id']) == str(job['run_id']) == run
            and run_meta['workflow_id'] == 398234793 and run_meta['event'] == 'workflow_dispatch'
            and run_meta['path'] == '.github/workflows/task3-validate.yml'
            and run_meta['head_branch'] == job['head_branch'] == plan['branch']
            and run_meta['head_sha'] == job['head_sha'] == source
            and run_meta['run_attempt'] == job['run_attempt'] == 1
            and run_meta['status'] == job['status'] == 'completed' and job['runner_id']
            and run_meta['conclusion'] == job['conclusion']
            and (job['conclusion'] == 'success' or (history and job['conclusion'] == 'failure'))
            and all(j['conclusion'] == 'skipped' for j in jobs['jobs'] if j['name'] not in ('admission', JOB)),
            'Job provenance, route or outcome mismatch')
    steps = [f'Run {partition} on the shared Mac', f'Seal {partition} evidence separately',
             f'Upload {partition} encrypted evidence']
    if not history:
        steps.append('Verify both isolated uploads and development results')
    for step in steps:
        outcomes = [s['conclusion'] for s in job['steps'] if s['name'] == step]
        require(outcomes == ['success'] or (history and outcomes == ['failure'] and step.startswith('Run ')),
                'Missing or failed phase step: ' + step)
    receipt = json.loads(z.read('development/single-mac.json'))
    start = receipt['job']
    require(start['job'] == JOB and start['source'] == source and start['plan'] == raw_digest
            and start['run'] == run and start['attempt'] == '1' and start['budget'] == plan['total_timeout_seconds']
            and start['start'] <= receipt['started'] < receipt['finished'] <= start['start'] + start['budget']
            and receipt['partition'] == partition and receipt['stage'] == 'execute' and not receipt['stop'],
            'Phase was not executed within the approved session')
    times = json.loads(z.read('development/runtime/timing.json'))
    for event in ('inventory', 'selection', 'simulator-ready') + (('create','after-create') if partition == APP else ()):
        require(times[event]['exit_code'] == 0 and not times[event]['timed_out']
                and z.read('development/runtime/'+event+'.log').strip(), 'Incomplete simulator provenance')
    old = json.loads(z.read('development/runtime/inventory.log'))
    current = json.loads(z.read('task3/devices.json'))['devices']
    template = json.loads(z.read('development/runtime/selection.log'))
    require(simulator['udid'].encode() in z.read('development/runtime/simulator-ready.log'),
            'Boot receipt for another device')
    if partition == APP:
        refreshed = json.loads(z.read('development/runtime/after-create.log'))
        created = z.read('development/runtime/create.log').decode().strip()
        check_created(old['devices'], current, template, created)
        require(template == json.loads(z.read('task3/simulator-selection-before-create.json'))
                and old['devices'] == json.loads(z.read('task3/devices-before-create.json'))['devices']
                and refreshed['devices'] == current and dict(template, udid=created) == simulator,
                'Missing or stale second device inventory')
    else:
        require(old['devices'] == current and template == simulator, 'First device inventory drifted')
    runtime, row = device(current, simulator['udid'])
    record, = (folder/'github').glob('*.json')
    with zipfile.ZipFile(record.with_suffix('.zip')) as outer:
        upload = dict(id=record.stem, cms_sha256=sha(outer.read('development-evidence.cms')))
    return dict(job_id=job['id'], receipt=receipt, simulator=simulator,
                model=(runtime, row['deviceTypeIdentifier']), upload=upload)


def verify_pair(results):
    from workflow_single_mac import check_pair
    first, second = (result['paired'] for result in results)
    check_pair(first['receipt'], second['receipt'], [first['upload'], second['upload']])
    a, b = first['simulator'], second['simulator']
    require(first['job_id'] == second['job_id'] and first['model'] == second['model']
            and a['udid'] != b['udid'] and dict(a, udid=b['udid']) == b, 'Mixed job, device or runtime')
    left, right = (r['environment'] for r in results)
    require(all(left[k] == right[k] for k in left if k not in ('scheme','build','generated_scheme_sha256')),
            'Different single Mac toolchain or execution environments')


def audited_partition(base, revision, run, partition, *, history=False):
    """Replay every invocation from the verified archive, never a summary copied from a different run."""
    require(re.fullmatch('[0-9a-f]{40}', revision) and re.fullmatch('[1-9][0-9]*', run),
            'Invalid provenance')
    target = scheme(partition)
    folder = base / run / partition
    raw_plan = git('show', f'{revision}:{dev.PLAN}')
    plan = json.loads(raw_plan)
    specs = historical_specs(plan, revision, partition)
    receipt = archive_receipt(folder, revision, run, partition, plan['branch'])
    with zipfile.ZipFile(folder/'development-evidence.zip') as z:
        names = z.namelist()
        require(len(names) == len(set(names)) and all(n.startswith(('development/', 'task3/'))
                and '..' not in PurePosixPath(n).parts for n in names) and not z.testzip(), 'Corrupt native ZIP')

        def raw(name):
            return z.read('development/execution/' + name)

        def doc(name):
            return json.loads(raw(name))

        summary = doc('development-summary.json')
        # A failed *current* job can never pass. In an old host job only independent,
        # intact invocations can be considered after accounting for every excluded group.
        review = history and target == 'YueJingUI' and summary['status'] == 'failed'
        excluded = {}
        require(summary['provenance'] == dict(run_attempt='1', source_commit=revision, run_id=run)
                and summary['partition'] == partition and (summary['status'] == 'passed' or review)
                and not summary.get('stopped_reason') and summary['simulator_setup'] == {'status':'passed'}
                and summary['approved_plan_sha256'] == sha(raw_plan)
                and summary['plan_canonical_sha256'] == sha(json.dumps(plan, sort_keys=True).encode())
                and summary['timing']['execution_total_seconds'] <= plan['total_timeout_seconds'],
                'Incomplete partition or foreign plan')
        build, = summary['builds']
        prefix = 'build-' + target + '/'
        require(build == doc(prefix+'receipt.json') and build['scheme'] == target and build['exit_code'] == 0
                and build['status'] == 'passed' and build['invocation_started'] and not build['timed_out']
                and build['timeout_seconds_used'] <= plan['build_timeout_seconds']
                and raw(prefix+'build.xcresult/Info.plist')
                and raw(prefix+'native.log').count(b'** TEST BUILD SUCCEEDED **') == 1, 'Missing build proof')
        identity = build['identity']
        tools = doc('tools/toolchain.json')
        prep = json.loads(z.read('development/preparation/preparation.json'))
        generator = json.loads(z.read('development/preparation/xcodegen-version-validation.json'))
        require(doc('frozen-inputs.json') == {target:identity}
                and identity['source_commit'] == tools['source_commit'] == prep['source_commit'] == revision
                and tools['status'] == prep['status'] == generator['status'] == 'passed'
                and identity['source'] == source_at(revision) and identity['plan'] == plan
                and identity['scheme'] == target and identity['architecture'] == 'arm64'
                and identity['configuration'] == 'Debug' and identity['destination'] == dev.GENERIC_SIM
                and identity['tools'] == tools['identity'] and build['products']
                and identity['resolved_sha256'] == sha(z.read('task3/Package.resolved')), 'Build inputs drifted')
        if target == 'YueJingUI' and not history:
            dev.check_canvas_product(build['products'])
        root = PurePosixPath(tools['root'])
        work = root / 'build/development' / target
        out = root / 'artifacts/development/execution'
        require(root.is_absolute() and str(root) == prep['root']
                and build['command'][:-1] == dev.build_command(target, dev.GENERIC_SIM, work,
                                                             out/prefix/'build.xcresult')
                and re.fullmatch(r'OTHER_SWIFT_FLAGS=\$\(inherited\) -driver-batch-count [1-9]\d*',
                                 build['command'][-1]), 'Build command drifted')
        simulator = json.loads(z.read('task3/simulator-selection.json'))
        require(summary['test_destination'] == 'platform=iOS Simulator,id='+simulator['udid']
                and simulator['sdk'] == identity['tools']['sdk']['version'], 'Wrong test destination')
        cases = summary['cases']
        index, executions, platform = 0, 0, None
        for i, (spec, invocation) in enumerate(zip(specs, summary['invocations'], strict=True)):
            label = f'group-{i+1:02d}'
            segment = cases[index:index+len(spec['pairs'])]
            for case in segment:
                require(case['index'] == index and case['evidence'] == label and
                        case == doc(f'case-{index+1:04d}/execution.json'), 'Misplaced case receipt')
                index += 1
            receipt_row = doc(label+'/execution.json')
            isolate = review and invocation['status'] == 'failed'
            if isolate:
                details = invocation['failure_details']
                require(details['mode'] == 'DISPLAY_ONLY' and details['provenance'] == summary['provenance']
                        and details['group'] == invocation['name']
                        and 'development/execution/'+label+'/counts.json' not in names,
                        'Inconsistent excluded evidence')
                receipt_row = dict(receipt_row, failure_details=details)
            require(invocation['index'] == i and invocation == receipt_row
                    and invocation['timeout_seconds_used'] <= plan['test_timeout_seconds']
                    and invocation['command'] == dev.test_command(spec, summary['test_destination'], work,
                           out/label/'test.xcresult', plan['case_timeout_seconds'])
                    and raw(label+'/test.xcresult/Info.plist'), 'Invocation or selector drift')
            log = raw(label+'/native.log')
            tree, totals = doc(label+'/xcresult-tests.json'), doc(label+'/xcresult-summary.json')
            if isolate:
                exclude = exclude_host_assertion if invocation['exit_code'] == 65 else isolate_console_error
                result, excluded[str(i+1)] = exclude(spec, invocation, log, tree, totals, simulator, segment)
            else:
                result = check_group(spec, invocation, log, doc(label+'/counts.json'), tree,
                                     totals, simulator, segment)
                executions += invocation['executions']
            require(platform is None or result == platform, 'Mixed simulator environments')
            platform = result
        require(index == len(cases) == summary['selected_declarations'] and
                summary['planned_executions'] == execution_totals(specs)['executions']
                and executions == summary['observed_passed_executions']
                and len(specs) == summary['planned_invocations']
                and (bool(excluded) == review)
                and (summary['native_executions'] is None if review else
                     executions == summary['native_executions'] == summary['planned_executions']),
                'Partition totals drifted')
        environment = {k: digest(identity[k]) for k in ('tools', 'dependencies', 'resolved_sha256',
                       'generated_scheme_sha256', 'architecture', 'destination', 'configuration', 'scheme')}
        environment.update(platform=digest(platform), generator=digest(generator['result']),
                           build=digest(build['command']), packages=sha(z.read('task3/dependency-resolution.json')))
        result = dict(origin=receipt, specs=specs, environment=environment, summary=summary, excluded=excluded)
        if dev.schedule.single_mac(plan):
            result['paired'] = paired_receipt(folder, z, plan, partition, revision, run, sha(raw_plan),
                                               simulator, history=history)
            require(result['paired']['receipt']['status'] == summary['status'], 'Conflicting phase outcomes')
        return result

# An audited exception for removing two self-contained book narration types. Their only
# declarations are TXTSpeechCursor, NarrationPhrase and a file-private Character extension.
# No other source edit in the shared module qualifies under this exception.
_REMOVED = {
    'Sources/ReaderDomain/NarrationPhrase.swift':
        'c6c176727a712b151d401dab9814ebc39f3ad08635478c9dcbd74a1a6c701bd4',
    'Sources/ReaderDomain/TXTSpeechCursor.swift':
        'cf870d71f47a80de59aadabe24a99e1d9b564dde3e602b062f9beac98ad9d7f1',
    'Tests/ReaderDomainTests/TXTSpeechCursorTests.swift':
        'edcca9f257a06486094b9068acb1649741848c653292692b76f34ddfa2c7704e',
}
_NEW_TEST = 'Tests/ReaderDomainTests/DerivedTextWindowTests.swift'
_NEW_HASH = 'f9cf14cc5a9d638459c14f1e25c20e749377623eb0674ed916ed9b191b02acf0'
_PLIST = b'        INFOPLIST_FILE: Config/ReaderAudioInfo.plist\n'
_HOST_PARSER = 'scripts/development_host_log.py'
_HOST_PARSER_HASH = '0c12dd569ec20355a2110ec0d41d6f00e59ab4d75bab4454ad7839d1eb8cc889'
_IDLE_EXIT_PARSER_HASH = '04a5fd5ede3f5830929ce85a3deb29a52162ec4dd3c4eea2434262e49b6df2f2'

# Reviewed Git blobs at 625a4cd. Only targets.YueJing.settings.base contains this
# version pair. ReaderDomainTests has no app host. Pin everything outside the pair
# too, including target structure, dependencies, build settings and scheme wiring.
_PROJECT_HASH = '26452d7d85c94405dffd29c71918ee57b8a565f5661b4f54805b2c5e78954856'
# Module visibility, metadata settings and the canvas build action were
# reviewed together. No result can cross that boundary during a version bump.
_MODULE_PROJECT_HASH = '237c50a53e342ef0be23600bcbdac773b192937b3647de5b9f7ec20ab81eb31a'
_APP_SETTINGS = b'        MARKETING_VERSION: "0.5.1"\n        CURRENT_PROJECT_VERSION: "63"\n'
_VERSION = rb'((?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2})'
_APP_PAIR = re.compile(rb'^        MARKETING_VERSION: "' + _VERSION +
                       rb'"\n        CURRENT_PROJECT_VERSION: "([1-9][0-9]*)"\n', re.M)
_POLICY = 'scripts/private_kokoro_delivery.py'
_POLICY_HASH = 'a0b77a9fd05cb7d11094a5e1c11dff27e9e2fd8f67ade577d61e38071a76b042'
_PRIVATE_PAIR = re.compile(rb", \('" + _VERSION + rb"', '([1-9][0-9]*)'\)")
_POLICY_INPUTS = {
    'scripts/device_registry.py': 'a89307aa7aae920fcc5359e213406d584bbc2b58535069a77d61c683ff683926',
    'scripts/package_ipa.py': '21288c36c543aadf6ee496d6bdc9d9b37000ec5b20c492f4c012e5e2d0ec139b',
    'Config/kokoro-test-recipient.pem': '76a17d0bc5ba98d3ae2c877a7187d517f31a6958570f8ec48a3b844a2ea2479a',
}


def app_identity(project):
    match = _APP_PAIR.search(project)
    require(match and sha(project[:match.start()] + _APP_SETTINGS + project[match.end():]) in (_PROJECT_HASH, _MODULE_PROJECT_HASH),
            'Expected only the reviewed YueJing application version settings')
    return match.groups()


def check_private_append(old, new, previous, current):
    """Compare literal bytes only. Never import or evaluate the archived policy."""
    prefix, anchor, rest = old.partition(b", ('0.5.1', '63')")
    additions, scopes, tail = rest.partition(b") and scope in ('development-targeted', 'device-active'):\n"
                                             b"        return 'cms40'\n")
    require(anchor and scopes and sha(prefix + anchor + scopes + tail) == _POLICY_HASH,
            'Unreviewed private delivery policy')
    # Preserve every original pair, both CMS scopes, the device registry check,
    # the legacy cutoff, all refusals and the actual encryption path byte for byte.
    pairs = list(_PRIVATE_PAIR.finditer(anchor + additions))
    require(b''.join(m[0] for m in pairs) == anchor + additions and pairs[-1].groups() == previous,
            'Previous app identity is not the latest private version')
    identities = [m.groups() for m in pairs] + [current]
    require(all(int(a[1]) < int(b[1]) and tuple(map(int, a[0].split(b'.'))) < tuple(map(int, b[0].split(b'.')))
                for a, b in zip(identities, identities[1:])), 'Expected increasing app version and build')
    require(new == prefix + anchor + additions + (b", ('%s', '%s')" % current) + scopes + tail,
            'Expected exactly one matching private version append')


def check_app_bump(old, new, inputs, project, updated):
    previous, current = app_identity(project), app_identity(updated)
    require(_APP_PAIR.sub(_APP_SETTINGS, project) == _APP_PAIR.sub(_APP_SETTINGS, updated),
            'Shared project settings cannot change during a version-only update')
    require(all(table.get(path) == value for table in inputs for path, value in _POLICY_INPUTS.items()),
            'Private delivery dependencies changed')
    check_private_append(git('show', old+':'+_POLICY), git('show', new+':'+_POLICY), previous, current)
    # Device batches are registered separately. Only read their data with the
    # current parser. New ordinary batches cannot introduce another dispatch scope.
    registries = [json.loads(git('show', rev+':'+REGISTRY_PATH)) for rev in (old, new)]
    (prior, active), (latest, updated_active) = map(load_registry, registries)
    additions = latest.keys() - prior.keys()
    require(active is not None and (updated_active == active or updated_active in additions) and
            registries[0]['defaults'] == registries[1]['defaults'] and
            all(latest.get(key) == batch for key, batch in prior.items()) and
            all(not latest[key].legacy_source for key in additions) and
            'development-targeted' not in latest, 'Device policy changed beyond ordinary batch additions')


def relevant(path, target):
    if (path.startswith(('Sources/', '.github/workflows/')) or path in ('project.yml', _HOST_PARSER, 'scripts/development_schedule.py')
            or path in _POLICY_INPUTS):
        return True
    if path.startswith(('App/', 'Config/')):
        return target == 'YueJingUI'
    if path.startswith('Tests/'):
        return (path.startswith(('Tests/ReaderDomainTests/', 'Tests/ProcessingReuseMeasurementTests/'))
                if target == 'ReaderDomain'
                else path.startswith(('Tests/YueJingHostTests/', 'Tests/YueJingUITests/',
                                      'Tests/YueJingEPUBUITests/', 'Tests/YueJingCanvasTests/')))
    # The execution contract and all parsers remain inputs. Inventory and selection are
    # checked per declaration, group, parameter expansion and command in the archive.
    if path.startswith('scripts/'):
        return path.startswith(('scripts/workflow_', 'scripts/audit_native_', 'scripts/run_epub_freeze_',
                                'scripts/private_kokoro_', 'scripts/validate_task3', 'scripts/check_webkit_linkage'))
    return not path.startswith(('docs/', '.gitignore', 'README.md', 'AGENTS.md'))


def same_execution_functions(old, new, path):
    """The scheduler may change. Preserve the compiler, simulator, parser and invocation path."""
    def contract(revision):
        text = git('show', f'{revision}:{path}').decode()
        if path.endswith('workflow_development.py'):
            text = text.replace("grouped = plan['schema'] == 2", "grouped = plan['schema'] in (2, 3)")
            # Only the reviewed console adapter may replace the old parser call.
            # Every reusable receipt must still replay identically under the new parser.
            if source_at(revision).get(_HOST_PARSER) == _HOST_PARSER_HASH:
                text = text.replace("import development_host_log\n", "")
                text = text.replace("else development_host_log.parse(*args, action=command[1])",
                                    "else freeze.parse_log_for_spec(*args, action=command[1])")
            skip = {'select', 'partition_specs', 'plan_partitions', 'verify_partition_reports'}
        else:
            skip = {'expand'}
        return [ast.dump(node) for node in ast.parse(text).body
                if not (isinstance(node, ast.FunctionDef) and node.name in skip)
                and not (isinstance(node, ast.Import) and [a.name for a in node.names] == ['development_schedule'])]
    return contract(old) == contract(new)


# The only edit in this reviewed file is inside the private withReader helper.
# The five test bodies, their registration and all production inputs are unchanged.
# This rule only covers other groups executed by separate xcodebuild invocations.
_MOTION_TEST = 'Tests/YueJingHostTests/EPUBAutoReadHostTests.swift'
_MOTION_SETUP = ('1e5f85405ae46f386eac46c38726837d95723d5b6102d6ddf6903f389db50986',
                 'bdb58ddfc66e5938d61b05dc42e7c246d355fc5f223225ed0921eaf77d62a200')


def check_motion_setup(old, new, before, after, specs, fresh):
    require((before.get(_MOTION_TEST), after.get(_MOTION_TEST)) == _MOTION_SETUP,
            'Unreviewed motion fixture change')
    for revision in (old, new):
        hits = git('grep', '-l', '-F', 'EPUBAutoReadHostTests', revision,
                   '--', 'App', 'Sources', 'Tests').decode().splitlines()
        require(hits == [revision + ':' + _MOTION_TEST], 'Additional motion fixture references')
    # Retain cold opening and the production readiness deadline in their own
    # unprimed suite. Neither control nor the changed group can use old evidence.
    for suite in ('EPUBAutoReadHostTests', 'EPUBReaderHostTests'):
        path = 'YueJingHostTests/' + suite + '.swift'
        expected = [(path, name) for name in dev.inventory.FILES[path].split()]
        require(all(f != path for s in specs for f, _ in s['pairs']),
                'Cannot reuse motion or cold opening controls')
        live = [s for s in fresh if any(f == path for f, _ in s['pairs'])]
        require(len(live) == 1 and live[0]['target'] == 'YueJingHostTests'
                and list(map(tuple, live[0]['pairs'])) == expected,
                'Full motion and independent cold opening groups must run live')


def source_proof(old, new, target, specs, fresh):
    require(old != new and scheme(target) == target, 'Expected older source and canonical scheme')
    git('merge-base', '--is-ancestor', old, new)
    inputs = source_at(old), source_at(new)
    before, after = ({k: v for k, v in table.items() if relevant(k, target)} for table in inputs)
    changed = {k for k in set(before) | set(after) if before.get(k) != after.get(k)}
    exceptions = set()
    if target == 'YueJingUI' and changed == {_MOTION_TEST}:
        check_motion_setup(old, new, before, after, specs, fresh)
        exceptions.add(_MOTION_TEST)
    # Only the exact reviewed transitions are compatible. The latter adds
    # one literal WebKit idle-exit diagnostic to the host decoder. Every old
    # passing receipt must still replay identically from the raw archive.
    if (before.get(_HOST_PARSER), after.get(_HOST_PARSER)) in {
            (None, _HOST_PARSER_HASH), (_HOST_PARSER_HASH, _IDLE_EXIT_PARSER_HASH)}:
        exceptions.add(_HOST_PARSER)
    if target == 'ReaderDomain':
        if 'project.yml' in changed:
            require('project.yml' in before and 'project.yml' in after, 'Missing project configuration')
            project = git('show', old+':project.yml')
            updated = git('show', new+':project.yml')
            if _PLIST in project:
                require(project.count(_PLIST) == 1 and
                        _PLIST in project.partition(b'  YueJing:\n')[2].partition(b'\n  TXTCore:')[0],
                        'Shared project configuration changed')
                project = project.replace(_PLIST, b'        INFOPLIST_FILE: Config/AppInfo.plist\n')
            if project != updated:
                require(_POLICY in changed and _POLICY in before and _POLICY in after,
                        'Shared project configuration changed without a matching private policy')
                check_app_bump(old, new, inputs, project, updated)
                exceptions.add(_POLICY)
            exceptions.add('project.yml')
        if changed.intersection(_REMOVED):
            require(all(before.get(k) == v and k not in after for k, v in _REMOVED.items()) and
                    _NEW_TEST not in before and after.get(_NEW_TEST) == _NEW_HASH,
                    'Unexpected shared input in book audio removal')
            new_suite = _NEW_TEST.removeprefix('Tests/')
            require(any(f == new_suite for s in fresh for f, _ in s['pairs']),
                    'Changed text window suite needs a live run')
            hits = git('grep', '-l', '-E', 'TXTSpeechCursor|NarrationPhrase', old, '--',
                       'Sources', 'Tests/ReaderDomainTests', 'Tests/ProcessingReuseMeasurementTests').decode().splitlines()
            require({s.split(':', 1)[1] for s in hits} == set(_REMOVED), 'Additional narration callers')
            exceptions.update(_REMOVED)
            exceptions.add(_NEW_TEST)
    for path in ('scripts/workflow_development.py', 'scripts/workflow_native_groups.py'):
        if path in changed and same_execution_functions(old, new, path):
            exceptions.add(path)
    require(changed == exceptions, 'Unproven input changes: ' + ', '.join(sorted(changed - exceptions)))
    require(all(after['Tests/'+rel] == before['Tests/'+rel] for s in specs for rel, _ in s['pairs']),
            'Historical suite changed')
    return dict(common_inputs_sha256=digest({p:h for p,h in before.items() if p not in changed}),
                compared_count=len(before.keys() - changed), reviewed_changes=sorted(changed))


def execution_totals(specs):
    return dict(groups=len(specs), declarations=sum(len(s['pairs']) for s in specs),
                executions=sum(dev.groups.executions(name) for s in specs for name in s['cases']))


def prove_union(full, fresh, prior):
    def counts(specs):
        return Counter((f, n, dev.groups.signature(n), dev.groups.executions(n))
                       for s in specs for f, n in s['pairs'])
    require(not (counts(fresh) & counts(prior)) and counts(full) == counts(fresh + prior)
            and Counter(map(group_id, full)) == Counter(map(group_id, fresh + prior)),
            'Combined group coverage differs')
    return dict(fresh=execution_totals(fresh), historical=execution_totals(prior),
                combined=execution_totals(full))


def require_fresh_exclusions(record, selected, fresh):
    excluded = record.get('excluded', {})
    require(not (set(selected) & set(excluded)), 'Cannot reuse an excluded group')
    live = {group_id(spec) for spec in fresh}
    require(all(row['group'] in live for row in excluded.values()),
            'Every excluded group requires a complete live rerun')


def verify(base, revision, run=None):
    """With no current run, check eligibility only. A plan alone never gets native credit."""
    source_at(revision)
    data = git('show', revision+':'+dev.PLAN)
    plan = json.loads(data)
    require(plan['schema'] == 3, 'Expected an audited schedule')
    dev.schedule.impact.check_source(plan, dev.ROOT, revision, check_base=True)
    full = dev.schedule.scoped(plan, dev.select(baseline(plan)))
    fresh = dev.select(plan)
    results = []
    environments = {}
    if run is not None:
        for job in dev.plan_partitions(plan):
            result = audited_partition(base, revision, run, job)
            results.append(result)
            target = scheme(job)
            require(environments.setdefault(target, result['environment']) == result['environment'],
                    'Current shards have different build or runtime environments')
        if dev.schedule.single_mac(plan):
            verify_pair(results)
        dev.verify_partition_reports(plan, [r['summary'] for r in results], source=revision,
                                     run_id=run, digest=sha(data))
    prior, sources = [], []
    for item in plan['schedule']['history']:
        old, partition = item['source'], item['partition']
        target = scheme(partition)
        require(item['run_id'] != run, 'Old and current run ids collide')
        record = audited_partition(base, old, item['run_id'], partition, history=True)
        require(record['origin'] == {k:v for k,v in item.items() if k != 'groups'},
                'Historical evidence differs from its pre-dispatch receipt')
        native = record['specs']
        require_fresh_exclusions(record, item['groups'], fresh)
        retained = []
        for index, identity in item['groups'].items():
            require(0 < int(index) <= len(native) and group_id(native[int(index)-1]) == identity,
                    'Wrong historical group or source index')
            retained.append(native[int(index)-1])
        old_plan = record['summary']['builds'][0]['identity']['plan']
        require(all(old_plan[key] == plan[key] for key in (
                'branch', 'scope', 'case_timeout_seconds', 'test_timeout_seconds',
                'build_timeout_seconds', 'total_timeout_seconds')), 'Test settings changed')
        proof = source_proof(old, revision, target, retained, fresh)
        if run is not None:
            require(record['environment'] == environments[target],
                    'Environment mismatch, rerun affected groups: ' +
                    ', '.join(k for k, v in record['environment'].items() if environments[target].get(k) != v))
        sources.append(dict(**item, equivalence=proof, environment=record['environment'],
                            excluded_groups=record.get('excluded', {}),
                            totals=execution_totals(retained)))
        prior.extend(retained)
    totals = prove_union(full, fresh, prior)
    return dict(qualification='DEVELOPMENT_ONLY', release_qualified=False,
                impact_review=plan['schedule'].get('impact'),
                status='planned' if run is None else 'verified', source_commit=revision,
                plan_sha256=sha(data), run_id=run, native_executions=None if run is None else totals['fresh']['executions'],
                coverage=totals, historical_sources=sources, current_sources=[r['origin'] for r in results],
                current_environment=environments,
                unselected_declarations=dev.inventory.TOTAL-totals['combined']['declarations'])


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--evidence', type=Path, required=True, help='Local verified archive root, with run-id/job folders')
    parser.add_argument('--source', required=True, help='Full git revision of the current planned native build')
    parser.add_argument('--run-id', help='Omit only for a pre-dispatch eligibility check')
    opts = parser.parse_args()
    print(json.dumps(verify(opts.evidence, opts.source, opts.run_id), indent=2))
