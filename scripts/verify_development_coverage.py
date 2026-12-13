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
from development_schedule import assignment, baseline, group_id, require, scheme
import run_epub_freeze_validation as freeze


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
        return assignment(plan, specs)[partition]  # History of history is never imported.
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


def check_group(spec, invocation, log, counts, tree, summary, simulator, cases):
    require(invocation['status'] == 'passed' and invocation['invocation_started'] is True
            and invocation['target'] == spec['target'] and invocation['exit_code'] == 0
            and not invocation['timed_out'] and not invocation['case_timed_out'], 'Failed native group')
    parsed = freeze.parse_log_for_spec(str(invocation['index']), spec, log, 0, False, action='test-without-building')
    require(parsed == counts and parsed['executions'] == invocation['executions'], 'Native log drift')
    dev.groups.check_result(spec, counts, tree, summary)
    config, = summary['devicesAndConfigurations']
    device = config['device']
    require(device['platform'] == 'iOS Simulator' and device['deviceId'] == simulator['udid']
            and device['osVersion'] == simulator['runtime_version'] and device['osBuildNumber']
            and device['architecture'] == simulator['architecture'] == 'arm64'
            and device['modelName'] == simulator['device_name'] and simulator['physical_device'] is False
            and config['passedTests'] == invocation['executions'] and
            config['expectedFailures'] == config['failedTests'] == config['skippedTests'] == 0,
            'Wrong simulator or result totals')
    events = {event['name']: event for event in parsed['events']['cases']}
    for (file, name), case in zip(spec['pairs'], cases, strict=True):
        require(case['file'] == file and case['name'] == name and case['target'] == spec['target']
                and case['status'] == case['invocation_status'] == 'passed'
                and case['executions'] == dev.groups.executions(name) and case['log_sha256'] == sha(log)
                and case['start_line'] == events[name]['starts'][0]['line']
                and case['finish_line'] == events[name]['finishes'][0]['line'], 'Case attribution drift')
    return {k: device[k] for k in ('platform', 'architecture', 'modelName', 'osVersion', 'osBuildNumber')}


def audited_partition(base, revision, run, partition):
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
        require(summary['provenance'] == dict(run_attempt='1', source_commit=revision, run_id=run)
                and summary['partition'] == partition and summary['status'] == 'passed'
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
            require(invocation['index'] == i and invocation == doc(label+'/execution.json')
                    and invocation['timeout_seconds_used'] <= plan['test_timeout_seconds']
                    and invocation['command'] == dev.test_command(spec, summary['test_destination'], work,
                           out/label/'test.xcresult', plan['case_timeout_seconds'])
                    and raw(label+'/test.xcresult/Info.plist'), 'Invocation or selector drift')
            result = check_group(spec, invocation, raw(label+'/native.log'), doc(label+'/counts.json'),
                                 doc(label+'/xcresult-tests.json'), doc(label+'/xcresult-summary.json'),
                                 simulator, segment)
            require(platform is None or result == platform, 'Mixed simulator environments')
            platform = result
            executions += invocation['executions']
        require(index == len(cases) == summary['selected_declarations'] and
                executions == summary['native_executions'] == summary['observed_passed_executions']
                == summary['planned_executions'] and len(specs) == summary['planned_invocations'],
                'Partition totals drifted')
        environment = {k: digest(identity[k]) for k in ('tools', 'dependencies', 'resolved_sha256',
                       'generated_scheme_sha256', 'architecture', 'destination', 'configuration', 'scheme')}
        environment.update(platform=digest(platform), generator=digest(generator['result']),
                           build=digest(build['command']), packages=sha(z.read('task3/dependency-resolution.json')))
        return dict(origin=receipt, specs=specs, environment=environment, summary=summary)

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


def relevant(path, target):
    if path.startswith(('Sources/', '.github/workflows/')) or path == 'project.yml':
        return True
    if path.startswith(('App/', 'Config/')):
        return target == 'YueJingUI'
    if path.startswith('Tests/'):
        return (path.startswith('Tests/ReaderDomainTests/') if target == 'ReaderDomain'
                else path.startswith(('Tests/YueJingHostTests/', 'Tests/YueJingUITests/', 'Tests/YueJingEPUBUITests/')))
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
            skip = {'select', 'partition_specs', 'plan_partitions', 'verify_partition_reports'}
        else:
            skip = {'expand'}
        return [ast.dump(node) for node in ast.parse(text).body
                if not (isinstance(node, ast.FunctionDef) and node.name in skip)
                and not (isinstance(node, ast.Import) and [a.name for a in node.names] == ['development_schedule'])]
    return contract(old) == contract(new)


def source_proof(old, new, target, specs, fresh):
    require(old != new and scheme(target) == target, 'Expected older source and canonical scheme')
    git('merge-base', '--is-ancestor', old, new)
    inputs = source_at(old), source_at(new)
    before, after = ({k: v for k, v in table.items() if relevant(k, target)} for table in inputs)
    changed = {k for k in set(before) | set(after) if before.get(k) != after.get(k)}
    exceptions = set()
    if target == 'ReaderDomain':
        if 'project.yml' in changed:
            project = git('show', old+':project.yml')
            require(project.count(_PLIST) == 1 and _PLIST in project.split(b'  YueJing:\n', 1)[1].split(b'\n  TXTCore:', 1)[0]
                    and project.replace(_PLIST, b'        INFOPLIST_FILE: Config/AppInfo.plist\n')
                    == git('show', new+':project.yml'), 'Shared project configuration changed')
            exceptions.add('project.yml')
        if changed.intersection(_REMOVED):
            require(all(before.get(k) == v and k not in after for k, v in _REMOVED.items()) and
                    _NEW_TEST not in before and after.get(_NEW_TEST) == _NEW_HASH,
                    'Unexpected shared input in book audio removal')
            new_suite = _NEW_TEST.removeprefix('Tests/')
            require(any(f == new_suite for s in fresh for f, _ in s['pairs']),
                    'Changed text window suite needs a live run')
            hits = git('grep', '-l', '-E', 'TXTSpeechCursor|NarrationPhrase', old, '--',
                       'Sources', 'Tests/ReaderDomainTests').decode().splitlines()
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

def verify(base, revision, run=None):
    """With no current run, check eligibility only. A plan alone never gets native credit."""
    source_at(revision)
    data = git('show', revision+':'+dev.PLAN)
    plan = json.loads(data)
    require(plan['schema'] == 3, 'Expected an audited schedule')
    full = dev.select(baseline(plan))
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
        dev.verify_partition_reports(plan, [r['summary'] for r in results], source=revision,
                                     run_id=run, digest=sha(data))
    prior, sources = [], []
    for item in plan['schedule']['history']:
        old, partition = item['source'], item['partition']
        target = scheme(partition)
        require(item['run_id'] != run, 'Old and current run ids collide')
        record = audited_partition(base, old, item['run_id'], partition)
        require(record['origin'] == {k:v for k,v in item.items() if k != 'groups'},
                'Historical evidence differs from its pre-dispatch receipt')
        native = record['specs']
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
                            totals=execution_totals(retained)))
        prior.extend(retained)
    totals = prove_union(full, fresh, prior)
    return dict(qualification='DEVELOPMENT_ONLY', release_qualified=False,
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
