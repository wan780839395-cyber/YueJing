"""Exercise the checked-in single Mac route offline, without invoking Xcode or GitHub."""
from contextlib import ExitStack
from copy import deepcopy
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

import check_webkit_linkage
from check_task3_validation import workflow_job
from check_workflow_native_groups import fixture
import validate_task3
import workflow_admission
import workflow_development as dev
import workflow_process
import workflow_single_mac as pair
from workflow_single_mac import APP, DOMAIN
import workflow_tools
import verify_development_coverage as audit


def short_plan():
    full = dev.schedule.baseline(pair.read(dev.ROOT/dev.PLAN))
    groups = dev.select(full)
    history = []
    for scheme in pair.PARTS:
        same = [s for s in groups if s['scheme'] == scheme]
        live = min((s for s in same if s['kind'] != 'ui'), key=lambda s: len(s['cases']))
        history.append(dict(source='a'*40, run_id='111', partition=scheme, artifact_sha256='b'*64,
                            evidence_sha256='c'*64, groups={str(i):dev.schedule.group_id(s)
                            for i, s in enumerate(same, 1) if s != live}))
    plan = dev.schedule.distribute(full, history, {}, {})
    plan['schedule']['single_mac'] = True
    return plan


class SingleMacTests(unittest.TestCase):
    def setUp(self):
        stack = ExitStack()
        self.addCleanup(stack.close)
        self.root = Path(stack.enter_context(tempfile.TemporaryDirectory()))
        self.plan = short_plan()
        self.plan['schedule']['jobs'] = dict(reversed(list(self.plan['schedule']['jobs'].items())))
        self.assertEqual(dev.plan_partitions(self.plan), [DOMAIN, APP])
        self.events = []
        self.fault = ''
        self.now = 20.0
        self.template = '12345678-0000-4000-A000-000000000001'
        self.created = '12345678-0000-4000-A000-000000000002'
        self.model = dict(device_name='iPhone test', udid=self.template, sdk='18.5', runtime='iOS 18.5',
                          runtime_version='18.5', architecture='arm64', physical_device=False)
        self.env = dict(GITHUB_SHA='a'*40, GITHUB_EVENT_NAME='workflow_dispatch', GITHUB_RUN_ID='321',
                        GITHUB_REF='refs/heads/'+self.plan['branch'], GITHUB_JOB=pair.JOB, GITHUB_RUN_ATTEMPT='1',
                        DELIVERY_MODE='cms40', VALIDATION_SCOPE=dev.SCOPE, DEVELOPMENT_SOURCE_SHA='a'*40,
                        DEVELOPMENT_PLAN_SHA256='b'*64, RUNNER_TEMP=str(self.root/'temp'),
                        GITHUB_OUTPUT=str(self.root/'github-output'), BUILD_IPA='false',
                        ALLOW_UNQUALIFIED_IPA='false', PRIOR_VALIDATION_RUN='')
        (self.root/'temp').mkdir()
        stack.enter_context(patch.dict(os.environ, self.env, clear=True))
        for obj, method, action in [
            (pair.time, 'monotonic', lambda: self.now),
            (dev, 'preflight', lambda *_: self.plan),
            (dev, 'tracked_fingerprints', lambda *_: {}),
            (dev, 'build_identity', lambda *a: dict(source={}, scheme=a[3])),
            (workflow_tools, 'prepare', self.prepare),
            (workflow_tools, 'inspect_toolchain', lambda *a, **k: {}),
            (validate_task3, 'resolved', lambda: self.events.append('pins')),
            (workflow_process, 'run_logged', self.native),
            (pair.delivery, 'seal', self.encrypt)
        ]:
            stack.enter_context(patch.object(obj, method, action))

    def prepare(self, root, directory, *, deadline):
        self.events.append('prepare')
        self.assertLess(self.now, deadline)
        self.now += 2
        self.assertFalse((root/'build').exists())
        self.assertFalse((root/'artifacts/task3').exists())
        for path in [root/'_tooling', root/'YueJing.xcodeproj', directory]:
            path.mkdir()
        if self.events.count('prepare') == 1 and self.fault.startswith('tool-'):
            evidence = workflow_tools._Evidence(root, directory, 'preparation.json', deadline)
            if self.fault == 'tool-expired':
                self.now = deadline
            try:
                with patch.object(workflow_tools, 'run_logged', return_value=(28, self.fault == 'tool-timeout')):
                    evidence.command('xcodegen-download', ['offline'], 150)
            except workflow_tools.ToolPreparationError as error:
                evidence.finish(error=error)
                raise
        if self.fault == 'unsafe':
            raise workflow_process.ProcessCleanupError('unsafe')
        if self.fault == 'checksum':
            raise workflow_tools.ToolPreparationError('unverified archive')
        if self.fault == 'cancel':
            raise KeyboardInterrupt

    def native(self, args, log, timeout, *, cwd):
        self.assertEqual(cwd, self.root)
        self.assertGreater(timeout, 0)
        self.assertLessEqual(timeout, 20 + self.plan['total_timeout_seconds'] - self.now)
        self.now += 1
        blob = b'offline'
        out = self.root/'artifacts/task3'
        part = DOMAIN if self.events.count('prepare') == 1 else APP
        fault = self.fault if part == DOMAIN else self.fault.removeprefix('app-') if self.fault.startswith('app-') else ''
        code = 0
        if args[:2] == ['xcodebuild', '-resolvePackageDependencies']:
            self.events.append('resolve')
        elif args[1] == 'build-for-testing':
            self.assertIn(part, args)
            self.events.append('build-'+part)
            if fault == 'build':
                code = 65
            products = Path(args[args.index('-derivedDataPath')+1])/'Build/Products/Debug-iphonesimulator'
            products.mkdir(parents=True)
            (products/'synthetic').write_text(part)
            if part == APP:
                for path in ('YueJing.app/YueJing', 'YueJingCanvasTests.xctest/YueJingCanvasTests'):
                    (products/path).parent.mkdir()
                    (products/path).write_bytes(check_webkit_linkage.synthetic())
        elif args[:3] == ['xcrun', 'simctl', 'list']:
            device = dict(udid=self.template, name=self.model['device_name'], deviceTypeIdentifier='type',
                          isAvailable=True, state='Shutdown')
            devices = [device]
            if log.stem == 'after-create' and fault != 'stale':
                devices.append(dict(device, udid=self.created, deviceTypeIdentifier='other' if fault == 'type' else 'type'))
            blob = json.dumps(dict(devices=dict(iOS=devices), runtimes=[dict(identifier='iOS')])).encode()
        elif args[-1] == 'select-simulator':
            dev.write_json(out/'simulator-selection.json', self.model)
            blob = json.dumps(self.model).encode()
        elif args[:3] == ['xcrun', 'simctl', 'create']:
            self.assertEqual(part, APP)
            self.assertEqual(args[3:], ['iPhone test', 'type', 'iOS'])
            blob = (self.template if fault == 'same' else self.created).encode()
        elif args[:3] == ['xcrun', 'simctl', 'bootstatus']:
            self.assertEqual(args[3], self.created if part == APP else self.template)
            self.assertLessEqual(timeout, 120)
            self.events.append('boot-'+part)
            blob = args[3].encode()
        elif args[1] == 'test-without-building':
            self.events.append('test-'+part)
            spec, = dev.partition_specs(self.plan, part)
            self.assertIn('platform=iOS Simulator,id='+(self.model['udid'] if part == DOMAIN else self.created), args)
            self.assertEqual(len(spec['cases']), sum(x.startswith('-only-testing:') for x in args))
            self.assertLessEqual(timeout, self.plan['test_timeout_seconds'])
            blob, self.tree, self.totals = fixture(spec)
            Path(args[args.index('-resultBundlePath')+1]).mkdir()
            if fault in ('assertion', 'timeout'):
                code = 65
            if fault == 'lost-log':
                blob = b'no test evidence'
        elif args[1] == 'xcresulttool':
            blob = json.dumps(self.tree if args[4] == 'tests' else self.totals).encode()
        else:
            self.fail(args)
        log.write_bytes(blob)
        return code, fault == 'timeout' and args[1] == 'test-without-building'

    def encrypt(self, kind):
        self.assertEqual(kind, pair.KIND)
        slot = Path(os.environ['RUNNER_TEMP'])
        receipt = pair.read(self.root/'artifacts/development/single-mac.json')
        self.assertEqual(receipt['partition'], slot.name)
        target = slot/('kokoro-'+kind)
        target.mkdir()
        (target/(kind+'.cms')).write_bytes(('synthetic-'+slot.name).encode())
        self.events.append('seal-'+slot.name)

    def stage(self, part, artifact):
        # Each step receives its own environment, as in Actions.
        with patch.dict(os.environ):
            result = pair.phase(self.root, part)
        with patch.dict(os.environ):
            pair.seal(self.root, part)
        os.environ['DOMAIN_ARTIFACT_ID' if part == DOMAIN else 'APP_ARTIFACT_ID'] = artifact
        return result

    def test_routes_are_exclusive_and_only_sealed_evidence_is_uploaded(self):
        with patch.object(workflow_admission, 'preflight', return_value=self.plan):
            workflow_admission.main()
        self.assertIn('development_single_mac=true', Path(self.env['GITHUB_OUTPUT']).read_text())
        workflow = (dev.ROOT/'.github/workflows/task3-validate.yml').read_text(encoding='utf8')
        block = workflow_job(workflow, pair.JOB)
        self.assertNotIn('matrix:', block)
        self.assertNotIn('continue-on-error', block)
        self.assertIn("development_single_mac == 'true'", block)
        self.assertIn("development_single_mac == 'false'", workflow_job(workflow, 'development'))
        self.assertIn("delivery_mode == 'cms40'", block)
        self.assertEqual(block.count('actions/upload-artifact@'), 2)
        self.assertEqual(block.count('if-no-files-found: error'), 2)
        self.assertEqual(block.count('!cancelled()'), 7)
        self.assertLess(block.index('id: upload_domain'), block.index('id: run_app'))
        for part in pair.PARTS:
            self.assertIn('/'+part+'/kokoro-development-evidence/development-evidence.cms', block)

    def test_plan_rejects_shards_and_non_boolean_opt_ins(self):
        for value in (False, 1, 'true', None):
            plan = deepcopy(self.plan)
            plan['schedule']['single_mac'] = value
            with self.assertRaises(ValueError):
                dev.select(plan)
        self.plan['schedule']['jobs']['YueJingUI-2'] = self.plan['schedule']['jobs'].pop(APP)
        with self.assertRaises(ValueError):
            dev.select(self.plan)

    def test_stale_workspace_cannot_be_parked(self):
        (self.root/'build').mkdir()
        with self.assertRaises(ValueError):
            pair.start(self.root, self.plan)
        self.assertTrue((self.root/'build').is_dir())

    def test_both_phases_are_required_and_have_different_devices(self):
        pair.start(self.root, self.plan)
        self.assertTrue(self.stage(DOMAIN, '41'))
        self.assertTrue(self.stage(APP, '42'))
        pair.finish(self.root, self.plan)
        self.assertEqual(self.events, [k for part in pair.PARTS for k in (
            'prepare', 'resolve', 'pins', 'build-'+part, 'boot-'+part, 'test-'+part, 'seal-'+part)])
        for key, value in [('DOMAIN_ARTIFACT_ID', ''), ('APP_ARTIFACT_ID', '41'), ('DOMAIN_ARTIFACT_ID', '77')]:
            with patch.dict(os.environ, {key:value}), self.assertRaises(ValueError):
                pair.finish(self.root, self.plan)
        self.now += self.plan['total_timeout_seconds']
        with self.assertRaises(ValueError):
            pair.finish(self.root, self.plan)

    def test_missing_first_upload_does_not_suppress_app(self):
        pair.start(self.root, self.plan)
        self.assertTrue(self.stage(DOMAIN, ''))
        self.assertTrue(self.stage(APP, '99'))
        with self.assertRaises(ValueError):
            pair.finish(self.root, self.plan)

    def test_shared_deadline_blocks_before_next_preparation(self):
        pair.start(self.root, self.plan)
        self.assertTrue(self.stage(DOMAIN, '41'))
        self.now += self.plan['total_timeout_seconds']
        self.assertFalse(self.stage(APP, '42'))
        self.assertEqual(self.events.count('prepare'), 1)
        data = pair.read(self.root/'artifacts/development/execution/development-summary.json')
        self.assertTrue(data['cases'] and all(r['status'] == 'blocked' for r in data['cases']))

    def test_exhausted_preparation_is_not_classified_as_cancellation(self):
        self.fault = 'tool-expired'
        pair.start(self.root, self.plan)
        self.assertFalse(self.stage(DOMAIN, '41'))
        self.assertFalse(self.stage(APP, '42'))
        self.assertEqual(self.events.count('prepare'), 1)
        self.assertEqual(pair.read(self.root/'artifacts/development/single-mac.json')['stop'], 'budget_exhausted')

    def test_unverified_shared_tools_block_both_phases(self):
        self.fault = 'checksum'
        pair.start(self.root, self.plan)
        self.assertFalse(self.stage(DOMAIN, '41'))
        self.assertFalse(self.stage(APP, '42'))
        self.assertEqual(self.events.count('prepare'), 1)
        self.assertEqual(pair.read(self.root/'artifacts/development/single-mac.json')['stop'], 'invalid_shared_tools')

    def test_isolation_evidence_cannot_travel_across_jobs(self):
        pair.start(self.root, self.plan)
        self.assertTrue(self.stage(DOMAIN, '41'))
        self.assertTrue(self.stage(APP, '42'))
        rows = []
        for part, path, tag in [(DOMAIN,'artifacts/single-mac/artifacts','41'), (APP,'artifacts','42')]:
            art = self.root/path
            sim = pair.read(art/'task3/simulator-selection.json')
            receipt = pair.read(art/'development/single-mac.json')
            upload = dict(id=tag, cms_sha256=dev.sha(pair.envelope(part)))
            rows.append(dict(paired=dict(job_id=33, receipt=receipt, simulator=sim, upload=upload,
                                         model=('iOS','type')), environment=dict(platform='same')))
        audit.verify_pair(rows)
        for broken in (lambda r:r['paired'].update(job_id=35),
                       lambda r:r['paired']['receipt']['job'].update(session='d'*32),
                       lambda r:r['paired']['receipt'].update(started=21),
                       lambda r:r['paired']['simulator'].update(udid=self.template),
                       lambda r:r['environment'].update(platform='another')):
            bad = deepcopy(rows)
            broken(bad[1])
            with self.assertRaises(ValueError):
                audit.verify_pair(bad)


def independent_failure(fault):
    def test(self):
        self.fault = fault
        pair.start(self.root, self.plan)
        self.assertEqual(self.stage(DOMAIN, '41'), fault.startswith('app-'))
        self.assertEqual(self.stage(APP, '42'), not fault.startswith('app-'))
        self.assertIn('test-'+APP if not fault.startswith('app-') else 'test-'+DOMAIN, self.events)
        if fault.startswith('tool-'):
            preparation = pair.read(self.root/'artifacts/single-mac/artifacts/development/preparation/preparation.json')
            self.assertEqual(preparation['steps'][-1]['name'], 'xcodegen-download')
            self.assertEqual(preparation['steps'][-1]['exit_code'], 28)
            self.assertEqual(preparation['steps'][-1]['timed_out'], fault == 'tool-timeout')
        with self.assertRaises(ValueError):
            pair.finish(self.root, self.plan)
    return test


for failure in ('build','assertion','timeout','lost-log','app-same','app-stale','app-type','app-assertion',
                'tool-timeout','tool-exit'):
    setattr(SingleMacTests, 'test_preserve_independent_result_on_'+failure.replace('-', '_'), independent_failure(failure))


def interruption(fault, error):
    def test(self):
        self.fault = fault
        pair.start(self.root, self.plan)
        with self.assertRaises(error), patch.dict(os.environ):
            pair.phase(self.root, DOMAIN)
        self.assertFalse(self.stage(APP, '42'))
        self.assertEqual(self.events.count('prepare'), 1)
    return test


for failure, exception in [('unsafe', workflow_process.ProcessCleanupError), ('cancel', KeyboardInterrupt)]:
    setattr(SingleMacTests, 'test_no_further_work_after_'+failure, interruption(failure, exception))


if __name__ == '__main__':
    unittest.main()
