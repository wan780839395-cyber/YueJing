"""One opt-in development job, two independent Xcode preparations and sealed receipts.

The plan digest selects this route. The first archive is uploaded before preparing
the second workspace. No device erasure, automatic dispatch or release authority.
"""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import time
import uuid

import private_kokoro_delivery as delivery
import workflow_development as dev
import workflow_tools
from development_schedule import require, single_mac

DOMAIN, APP = PARTS = ('ReaderDomain', 'YueJingUI')
JOB = 'development_single_mac'
OUTPUTS = ('artifacts/development', 'artifacts/task3', 'build', 'YueJing.xcodeproj', '_tooling')
KIND = 'development-evidence'


def read(path):
    return json.loads(path.read_bytes())


def device(devices, udid):
    rows = [(runtime, item) for runtime, group in devices.items() for item in group if item['udid'] == udid]
    require(len(rows) == 1 and rows[0][1]['isAvailable'], 'Missing, ambiguous or unavailable simulator')
    return rows[0]


def check_created(original, refreshed, model, created):
    require(re.fullmatch(r'[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}', created)
            and all(d['udid'].lower() != created.lower() for group in original.values() for d in group),
            'Expected a new simulator identifier')
    runtime, template = device(original, model['udid'])
    actual, candidate = device(refreshed, created)
    require(runtime == actual and candidate['deviceTypeIdentifier'] == template['deviceTypeIdentifier']
            and candidate['name'] == model['device_name'] == template['name']
            and candidate['state'] == 'Shutdown', 'Provisioned simulator differs from selected model or runtime')


def provision(root, model, devices, run):
    """Keep the original full selector and bind the new device to a second inventory."""
    runtime, template = device(devices, model['udid'])
    logs = root/'artifacts/development/runtime'
    task = root/'artifacts/task3'
    run('create', ['xcrun', 'simctl', 'create', model['device_name'], template['deviceTypeIdentifier'], runtime], 120)
    udid = (logs/'create.log').read_text().strip()
    run('after-create', ['xcrun', 'simctl', 'list', '-j'], 120)
    snapshot = read(logs/'after-create.log')
    check_created(devices, snapshot['devices'], model, udid)
    for stem in ('devices', 'runtimes', 'simulator-selection'):
        (task/(stem+'.json')).rename(task/(stem+'-before-create.json'))
    for name in ('devices', 'runtimes'):
        dev.write_json(task/(name+'.json'), {name: snapshot[name]})
    dev.write_json(task/'simulator-selection.json', dict(model, udid=udid))
    return udid, snapshot['devices']


def state_dir():
    return Path(os.environ['RUNNER_TEMP'])/'yuejing-development'


def binding():
    return dict(job=os.environ['GITHUB_JOB'], source=os.environ['GITHUB_SHA'], run=os.environ['GITHUB_RUN_ID'],
                attempt=os.environ['GITHUB_RUN_ATTEMPT'], plan=os.environ['DEVELOPMENT_PLAN_SHA256'])


def start(root, plan):
    require(os.environ['GITHUB_JOB'] == JOB and os.environ['DELIVERY_MODE'] == 'cms40'
            and single_mac(plan) and dev.plan_partitions(plan) == list(PARTS), 'Wrong single Mac job')
    require(not (root/'artifacts').is_symlink() and not (root/'artifacts/single-mac').exists()
            and not any(os.path.lexists(root/name) for name in OUTPUTS), 'Require fresh job output directories')
    state = state_dir()
    state.mkdir(mode=0o700)
    dev.write_json(state/'start.json', dict(**binding(), session=uuid.uuid4().hex, start=time.monotonic(),
                                          budget=plan['total_timeout_seconds']))


def session():
    record = read(state_dir()/'start.json')
    require(all(record[key] == value for key, value in binding().items()), 'Development job changed')
    return record


def park_domain(root):
    # Only the job's own generated directories. Keep the same absolute paths
    # for Xcode in each phase, including the pinned package checkout.
    require(not (root/'artifacts').is_symlink(), 'Unexpected evidence root')
    dest = root/'artifacts/single-mac'
    dest.mkdir()
    for relative in OUTPUTS:
        old = root/relative
        if os.path.lexists(old):
            require(old.is_dir() and not old.is_symlink(), 'Unexpected generated directory')
            (dest/relative).parent.mkdir(exist_ok=True)
            old.rename(dest/relative)


def envelope(part):
    return state_dir()/part/('kokoro-'+KIND)/(KIND+'.cms')


def prior_upload():
    artifact = os.environ.get('DOMAIN_ARTIFACT_ID')
    if not artifact:
        return None
    return dict(id=artifact, cms_sha256=dev.sha(envelope(DOMAIN)))


def phase(root, part):
    job = session()
    deadline = job['start'] + job['budget']
    plan = dev.preflight(root)
    slot = state_dir()/part
    slot.mkdir(mode=0o700)
    previous = None
    stop = None
    if part == APP:
        first = read(root/'artifacts/development/single-mac.json')
        require(first['job'] == job and first['partition'] == DOMAIN, 'Missing first phase')
        stop = first['stop']
        previous = prior_upload()
        park_domain(root)
    # validate_task3 writes its original selection to GITHUB_ENV. The second
    # phase provisions a different UDID, so never export that template to later steps.
    os.environ['GITHUB_ENV'] = str(slot/'selector-env')
    evidence = root/'artifacts/development'
    evidence.mkdir(parents=True)
    summary = evidence/'execution/development-summary.json'
    record = dict(job=job, partition=part, started=time.monotonic(), previous=previous)
    stage = 'prepare'
    try:
        if stop or time.monotonic() >= deadline:
            stop = stop or 'budget_exhausted'
            return False
        workflow_tools.prepare(root, evidence/'preparation', deadline=deadline)
        stage = 'resolve'
        dev.prepare_runtime(root, phase='resolve', deadline=deadline)
        stage = 'identity'
        require(dev.preflight(root) == plan, 'Inputs changed during preparation')
        stage = 'execute'
        result = dev.execute(plan, evidence/'execution', root=root, partition=part, deadline=deadline)
        stop = result.get('stopped_reason') if result.get('stopped_reason') in (
            'fatal_environment_or_cleanup', 'cancelled', 'budget_exhausted') else None
        return result['status'] == 'passed' and time.monotonic() <= deadline
    except dev.BudgetExhausted:
        stop = 'budget_exhausted'
        return False
    except workflow_tools.ToolPreparationError as error:
        record['error'] = str(error)
        if time.monotonic() >= deadline:
            stop = 'budget_exhausted'
        elif stage != 'prepare' or not isinstance(error, workflow_tools.ToolCommandError):
            # An invalid toolchain, pin or checksum is shared. An independent
            # command failure can still leave the next clean preparation viable.
            stop = 'invalid_shared_tools'
        return False
    except (ValueError, OSError, subprocess.SubprocessError) as error:
        record['error'] = str(error)
        if stage == 'identity':
            stop = 'source_changed'
        return False
    except (KeyboardInterrupt, SystemExit):
        stop = 'cancelled'
        raise
    except BaseException:
        stop = 'unsafe_environment'
        raise
    finally:
        if not summary.exists():
            summary.parent.mkdir(exist_ok=True)
            data = dev.selection_summary(plan, part)
            data.update(status='blocked', reason=stop or stage,
                        cases=[dict(row, status='blocked', reason=stop or stage) for row in data['selected']])
            dev.write_json(summary, data)
        status = read(summary)['status']
        record.update(finished=time.monotonic(), stage=stage, stop=stop, status=status)
        dev.write_json(evidence/'single-mac.json', record)
        print(part, stage, status, stop or '', 'DEVELOPMENT_ONLY')


def seal(root, part):
    record = read(root/'artifacts/development/single-mac.json')
    require(record['partition'] == part and record['job'] == session(), 'Wrong evidence for sealing')
    os.environ['RUNNER_TEMP'] = str(state_dir()/part)
    delivery.seal(KIND)


def check_pair(first, second, uploads):
    job = first['job']
    require(job == second['job'] and job['job'] == JOB and job['attempt'] == '1'
            and re.fullmatch('[0-9a-f]{32}', job['session']), 'Different development sessions')
    require(first['partition'] == DOMAIN and second['partition'] == APP and
            all(r['stage'] == 'execute' and r['status'] == 'passed' and not r['stop'] for r in (first, second)),
            'Incomplete development phases')
    require(job['start'] <= first['started'] < first['finished'] <= second['started']
            < second['finished'] <= job['start'] + job['budget'], 'Phases overlap or exceed shared deadline')
    require(first['previous'] is None and second['previous'] == uploads[0] and
            all(re.fullmatch('[1-9][0-9]*', item['id']) and re.fullmatch('[0-9a-f]{64}', item['cms_sha256'])
                for item in uploads) and uploads[0]['id'] != uploads[1]['id']
            and uploads[0]['cms_sha256'] != uploads[1]['cms_sha256'], 'Missing, duplicate or foreign upload')


def finish(root, plan):
    paths = [root/'artifacts/single-mac/artifacts', root/'artifacts']
    records = [read(p/'development/single-mac.json') for p in paths]
    receipts = [read(p/'development/execution/development-summary.json') for p in paths]
    uploads = [dict(id=os.environ[key], cms_sha256=dev.sha(envelope(part)))
               for part, key in zip(PARTS, ('DOMAIN_ARTIFACT_ID', 'APP_ARTIFACT_ID'))]
    check_pair(*records, uploads)
    job = session()
    require(job == records[0]['job'] and time.monotonic() <= job['start'] + job['budget'],
            'Job identity or budget changed')
    simulators = [read(p/'task3/simulator-selection.json') for p in paths]
    require(simulators[0]['udid'] != simulators[1]['udid'] and
            dict(simulators[0], udid=simulators[1]['udid']) == simulators[1], 'Simulator isolation failed')
    total = dev.verify_partition_reports(plan, receipts, source=job['source'], run_id=job['run'], digest=job['plan'])
    print(json.dumps(dict(qualification='DEVELOPMENT_ONLY', release_qualified=False, **total)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('command', choices=('start', 'run', 'seal', 'finish'))
    parser.add_argument('part', nargs='?', choices=PARTS)
    args = parser.parse_args()
    require((args.command in ('run', 'seal')) == bool(args.part), 'Partition argument mismatch')
    root = dev.ROOT
    if args.command == 'start':
        start(root, dev.preflight(root))
    elif args.command == 'run':
        raise SystemExit(0 if phase(root, args.part) else 1)
    elif args.command == 'seal':
        seal(root, args.part)
    else:
        finish(root, dev.preflight(root))


if __name__ == '__main__':
    main()
