"""Fault injection for historical selection, live shards and the final two-source audit."""
from copy import deepcopy
import json
from pathlib import Path
import unittest
from unittest.mock import patch

import check_workflow_native_groups as native
import plan_development_checks as planner
import verify_development_coverage as proof
import workflow_development as dev


class AppVersionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # Build both sides in memory so these checks also work in shallow checkouts.
        def read(path):
            return (dev.ROOT / path).read_bytes().replace(b'\r\n', b'\n')

        cls.policy = 'scripts/private_kokoro_delivery.py'
        cls.registry = 'scripts/device_batches.json'
        cls.old_pair = b", ('0.5.1', '63')"
        cls.new_pair = b", ('0.5.2', '64')"
        cls.old_settings = b'        MARKETING_VERSION: "0.5.1"\n        CURRENT_PROJECT_VERSION: "63"\n'
        cls.new_settings = b'        MARKETING_VERSION: "0.5.2"\n        CURRENT_PROJECT_VERSION: "64"\n'
        project = read('project.yml')
        prefix = project.split(b'        MARKETING_VERSION:', 1)[0]
        suffix = project.split(b'        CURRENT_PROJECT_VERSION:', 1)[1].split(b'\n', 1)[1]
        prefix_code, suffix_code = read(cls.policy).split(cls.old_pair, 1)
        tail = b') and scope in ' + suffix_code.split(b') and scope in ', 1)[1]
        cls.base = {key:read(key) for key in (*proof._POLICY_INPUTS, cls.registry)}
        cls.base.update({'project.yml':prefix + cls.old_settings + suffix,
                         cls.policy:prefix_code + cls.old_pair + tail})
        cls.bump = {**cls.base, 'project.yml':prefix + cls.new_settings + suffix,
                    cls.policy:prefix_code + cls.old_pair + cls.new_pair + tail}

    def prove(self, before, after, target='ReaderDomain'):
        def git(cmd, *args):
            if cmd == 'merge-base':
                self.assertEqual(args, ('--is-ancestor', 'a', 'b'))
                return b''
            self.assertEqual(cmd, 'show')
            revision, name = args[0].split(':', 1)
            return {'a':before, 'b':after}[revision][name]

        inputs = [{path:proof.sha(data) for path, data in files.items()} for files in (before, after)]
        with patch.object(proof, 'source_at', side_effect=inputs), patch.object(proof, 'git', side_effect=git):
            return proof.source_proof('a', 'b', target, [], [])['reviewed_changes']

    def test_only_reviewed_idle_exit_change_preserves_replay_eligibility(self):
        path = proof._HOST_PARSER
        new = (dev.ROOT / path).read_bytes().replace(b'\r\n', b'\n')
        added, = [line for line in new.splitlines(keepends=True) if b'GPUProcessProxy::gpuProcessExited' in line]
        old = new.replace(added, b'')
        self.assertEqual(proof.sha(old), proof._HOST_PARSER_HASH)
        self.assertEqual(proof.sha(new), proof._IDLE_EXIT_PARSER_HASH)
        for target in ('ReaderDomain', 'YueJingUI'):
            self.assertEqual(self.prove({path:old}, {path:new}, target), [path])
            for left, right in ((old, new.replace(b'IdleExit', b'.*')), (old + b'\n', new),
                                (new, old), (old, new + b'\n')):
                with self.assertRaises(ValueError):
                    self.prove({path:left}, {path:right}, target)
            with self.assertRaises(ValueError):
                self.prove({path:old}, {path:new, 'Sources/ReaderDomain/Shared.swift':b'changed'}, target)

    def test_app_only_bump_can_follow_the_reviewed_plist_move(self):
        original = {**self.base, 'project.yml':self.base['project.yml'].replace(
            b'Config/AppInfo.plist', b'Config/ReaderAudioInfo.plist')}
        self.assertEqual(self.prove(original, self.base), ['project.yml'])
        for previous in (original, self.base):
            self.assertEqual(self.prove(previous, self.bump), ['project.yml', self.policy])
            with self.assertRaises(ValueError):
                self.prove(previous, self.bump, 'YueJingUI')
        following = {**self.bump, 'project.yml':self.bump['project.yml'].replace(
            b'0.5.2', b'0.5.3').replace(b'"64"', b'"65"'), self.policy:self.bump[self.policy].replace(
            self.new_pair, self.new_pair + b", ('0.5.3', '65')")}
        self.assertEqual(self.prove(self.bump, following), ['project.yml', self.policy])
        with self.assertRaises(ValueError):
            self.prove(self.base, following)

    def test_canvas_is_built_but_only_run_by_its_own_scheme(self):
        schemes = self.base['project.yml'].split(b'\nschemes:\n', 1)[1]
        grouped = schemes.split(b'\n  YueJingUI:\n', 1)[1].split(b'\n  YueJingHost:\n', 1)[0]
        build, run = grouped.split(b'\n    test:\n', 1)
        self.assertIn(b'        YueJingCanvasTests: [test]', build.splitlines())
        self.assertNotIn(b'YueJingCanvasTests', run)
        self.assertIn(b'- name: YueJingCanvasTests', schemes.split(b'\n  YueJingCanvas:\n', 1)[1])
        self.assertIn('YueJingCanvasTests', dev.DEPENDENCIES['YueJingUI'])
        self.assertTrue(proof.relevant('Tests/YueJingCanvasTests/ReadingCanvasRenderingTests.swift', 'YueJingUI'))

    def test_module_search_and_metadata_cannot_cross_a_version_bump(self):
        def prior(project):
            result = []
            in_domain = False
            # Before this batch the canvas was only built by its standalone scheme.
            project = project.replace(b'        YueJingCanvasTests: [test]\n', b'', 1)
            for line in project.splitlines(keepends=True):
                if line.startswith(b'  ') and not line.startswith(b'   '):
                    in_domain = line == b'  ReaderDomain:\n'
                if line.startswith((b'        # These three Swift targets', b'        # ReaderDomain imports',
                                    b'        LM_SKIP_METADATA_EXTRACTION:')):
                    continue
                if line.startswith(b'        SWIFT_INCLUDE_PATHS:') and not in_domain:
                    continue
                result.append(line)
            return b''.join(result)
        old = {**self.base, 'project.yml':prior(self.base['project.yml'])}
        old_bump = {**self.bump, 'project.yml':prior(self.bump['project.yml'])}
        self.assertEqual(self.prove(old, old_bump), ['project.yml', self.policy])
        for before, after in ((old, self.bump), (self.base, old_bump), (old, self.base)):
            with self.assertRaises(ValueError):
                self.prove(before, after)

    def test_no_one_sided_or_shared_changes(self):
        for path in ('project.yml', self.policy):
            with self.subTest(path=path), self.assertRaises(ValueError):
                self.prove(self.base, {**self.bump, path:self.base[path]})
        for path in (*proof._POLICY_INPUTS, 'Sources/ReaderDomain/Shared.swift',
                     'Tests/ProcessingReuseMeasurementTests/Shared.swift', '.github/workflows/task3-validate.yml'):
            with self.subTest(path=path), self.assertRaises(ValueError):
                self.prove(self.base, {**self.bump, path:b'changed'})
        for old, new in ((b'  YueJing:\n', b'  Other:\n'), (b'    type: application', b'    type: framework'),
                         (b'  ReaderDomain:\n', b'  ReaderDomain:\n' + self.new_settings),
                         (b'    SWIFT_VERSION: "6.0"', b'    SWIFT_VERSION: "5.0"')):
            # Even the same misplaced version lines in both snapshots are ineligible.
            def edited(files):
                return {**files, 'project.yml':files['project.yml'].replace(old, new)}
            with self.subTest(setting=old), self.assertRaises(ValueError):
                self.prove(edited(self.base), edited(self.bump))

    def test_private_append_preserves_both_scopes_and_all_refusals(self):
        for old, new in ((self.old_pair, b''), (self.new_pair, self.new_pair * 2),
                         (self.new_pair, b", ('0.5.2', '65')"), (self.new_pair, b", ('0.5.3', '64')"),
                         (b"'device-active'", b"'full'"), (b"'development-targeted'", b"'full'"),
                         (b"return 'cms40'", b"return 'legacy'"), (b'int(build) < 40', b'int(build) < 64'),
                         (b'raise ValueError', b'print'), (b'-aes-256-cbc', b'-aes-128-cbc')):
            with self.subTest(change=new), self.assertRaises(ValueError):
                self.prove(self.base, {**self.bump, self.policy:self.bump[self.policy].replace(old, new)})
        for code in (b"raise AssertionError('never execute historical scripts')\n",
                     b"def policy(*args): return 'legacy'\n"):
            with self.subTest(code=code), self.assertRaises(ValueError):
                self.prove({**self.base, self.policy:self.base[self.policy]+code},
                           {**self.bump, self.policy:self.bump[self.policy]+code})
        for version, build in ((b'0.5.1', b'64'), (b'0.5.2', b'63'), (b'0.4.9', b'65')):
            with self.subTest(pair=(version, build)), self.assertRaises(ValueError):
                self.prove(self.base, {**self.bump, 'project.yml':self.bump['project.yml'].replace(
                    b'0.5.2', version).replace(b'"64"', b'"'+build+b'"'), self.policy:self.bump[self.policy].replace(
                        self.new_pair, b", ('%s', '%s')" % (version, build))})

    def test_registry_additions_cannot_introduce_scopes_or_rewrite_old_pairs(self):
        data = json.loads(self.base[self.registry])
        active = data['active']
        original = data['batches'][active]
        data['batches']['ordinary-addition'] = dict(original)
        data['active'] = 'ordinary-addition'

        def verify():
            return self.prove(self.base, {**self.bump, self.registry:json.dumps(data).encode()})

        self.assertEqual(verify(), ['project.yml', self.policy])
        data['active'] = active
        for row, edit in ((original, {'build':'999'}), (data, {'active':None}),
                          (data['batches']['ordinary-addition'], {'legacy_source':'a'*40})):
            with patch.dict(row, edit), self.assertRaises(ValueError):
                verify()


class CoverageTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.full = native.PLAN
        cls.groups = native.SPECS
        cls.old = next(s for s in cls.groups if any(n in dev.inventory.PARAMETERIZED for n in s['cases']))
        digest = dev.schedule.group_id(cls.old)
        origin = dict(source='b'*40, run_id='221', partition='ReaderDomain',
                      artifact_sha256='c'*64, evidence_sha256='d'*64, groups={'1':digest})
        cls.plan = dev.schedule.distribute(cls.full, [origin], {}, {'YueJingUI':2})
        cls.fresh = dev.select(cls.plan)
        cls.payload = json.dumps(cls.plan).encode()
        cls.reports = []
        with patch.dict(dev.os.environ, GITHUB_SHA='a'*40, GITHUB_RUN_ID='222',
                        GITHUB_RUN_ATTEMPT='1', DEVELOPMENT_PLAN_SHA256=proof.sha(cls.payload)):
            for job in dev.plan_partitions(cls.plan):
                result = native.GroupedChecks().exercises(False, partition=job, plan=cls.plan)
                cls.reports.append(result)

    def test_fresh_shards_exclude_history_and_preserve_parameter_coverage(self):
        self.assertEqual(dev.schedule.baseline(self.plan), self.full)
        self.assertNotIn(self.old, self.fresh)
        self.assertEqual(dev.plan_partitions(self.plan), ['ReaderDomain','YueJingUI','YueJingUI-2'])
        totals = proof.prove_union(self.groups, self.fresh, [self.old])
        self.assertGreater(totals['historical']['executions'], totals['historical']['declarations'])
        self.assertEqual(totals['combined']['executions'], dev.selection_summary(self.full)['planned_executions'])
        self.assertEqual(totals['fresh']['executions'], sum(d['native_executions'] for d in self.reports))
        self.assertTrue(all(not t['release_qualified'] for t in self.reports))
        self.assertEqual(planner.schedule(self.plan, [], focused=False), self.full)
        self.assertEqual(planner.schedule(self.plan, [self.old['cases'][0]], focused=True)['schema'], 1)

    def test_no_missing_or_overlapping_groups(self):
        for mutate in (lambda s: s['jobs']['ReaderDomain'].pop(),
                       lambda s: s['jobs']['ReaderDomain'].append(self.groups.index(self.old)+1),
                       lambda s: s['jobs']['YueJingUI'].append(s['jobs']['ReaderDomain'][0]),
                       lambda s: s['jobs'].pop('YueJingUI-2'),
                       lambda s: s['history'][0].update(groups={'2':'a'*64}),
                       lambda s: s['history'][0].update(artifact_sha256=''),
                       lambda s: s['history'].append(s['history'][0])):
            bad = deepcopy(self.plan)
            mutate(bad['schedule'])
            with self.assertRaises(ValueError):
                dev.select(bad)
        for prior in ([], [self.old]*2, [self.fresh[0]]):
            with self.assertRaises(ValueError):
                proof.prove_union(self.groups, self.fresh, prior)

    def test_source_changes_do_not_grant_implicit_reuse(self):
        for changed in ('Sources/TXTCore/Decoder.swift', 'Sources/ReaderDomain/Story.swift',
                        'Tests/ReaderDomainTests/Fixture.swift', '.github/workflows/task3-validate.yml'):
            with patch.object(proof, 'git'), patch.object(proof, 'source_at', side_effect=[{}, {changed:'drift'}]):
                with self.assertRaisesRegex(ValueError, 'Unproven'):
                    proof.source_proof('a','b','ReaderDomain',[],[])
        with patch.object(proof, 'git'), patch.object(proof, 'source_at', side_effect=[{}, {'App/Info.swift':'a'}]):
            with self.assertRaisesRegex(ValueError, 'Unproven'):
                proof.source_proof('a','b','YueJingUI',[],[])

    def test_private_motion_fixture_requires_separate_live_motion_and_cold_opening(self):
        path = proof._MOTION_TEST
        old, new = proof._MOTION_SETUP
        host = [s for s in self.groups if s['kind'] == 'host']
        motion, = [s for s in host if s['pairs'][0][0] == path.removeprefix('Tests/')]
        cold, = [s for s in host if s['pairs'][0][0].endswith('/EPUBReaderHostTests.swift')]
        other = next(s for s in host if s not in (motion, cold))
        shared = {'Tests/'+f:'same' for s in (other, cold) for f, _ in s['pairs']}

        def check(live=(motion, cold), prior=(other,), change=None, caller=False):
            inputs = [{**shared, path:old}, {**shared, path:new, **(change or {})}]

            def git(*args):
                if args[0] == 'merge-base':
                    return b''
                self.assertEqual(args[:4], ('grep', '-l', '-F', 'EPUBAutoReadHostTests'))
                hits = [args[4]+':'+path]
                if caller and args[4] == 'b':
                    hits.append('b:Tests/YueJingHostTests/Other.swift')
                return '\n'.join(hits).encode()

            with patch.object(proof, 'git', side_effect=git), patch.object(proof, 'source_at', side_effect=inputs):
                return proof.source_proof('a', 'b', 'YueJingUI', prior, live)['reviewed_changes']

        self.assertEqual(check(), [path])
        for suite in (motion, cold):
            with self.assertRaises(ValueError):
                check(live=(suite,))
            with self.assertRaises(ValueError):
                check(prior=(suite,))
            with self.assertRaises(ValueError):
                check(live=[dict(s, pairs=s['pairs'][:-1]) if s == suite else s for s in (motion, cold)])
        for changed in (path, 'App/EPUB/EPUBWebView.swift', 'Tests/'+other['pairs'][0][0]):
            with self.assertRaises(ValueError):
                check(change={changed:'other'})
        with self.assertRaises(ValueError):
            check(caller=True)

    def test_failed_group_cannot_supply_a_single_case(self):
        for result in ({'status':'failed'}, {'status':'passed','invocation_started':True,
                      'target':self.old['target'], 'exit_code':0, 'timed_out':True}):
            with self.assertRaisesRegex(ValueError, 'Failed native group'):
                proof.check_group(self.old, result, b'', {}, {}, {}, {}, [])

    def test_live_jobs_still_require_the_same_run_and_commit(self):
        def verify(rows):
            return dev.verify_partition_reports(self.plan, rows, source='a'*40,
                                                run_id='222', digest=proof.sha(self.payload))
        self.assertEqual(verify(self.reports)['executions'], proof.execution_totals(self.fresh)['executions'])
        for mutate in (lambda t: t['provenance'].update(run_id='221'), lambda t: t['provenance'].update(source_commit='b'*40),
                       lambda t: t['provenance'].update(run_attempt='2'), lambda t: t.update(status='failed'),
                       lambda t: t['invocations'][0].update(status='unverified'),
                       lambda t: t['builds'][0].update(scheme='YueJingUI-2')):
            bad = deepcopy(self.reports)
            mutate(bad[-1])
            with self.assertRaises(ValueError):
                verify(bad)

    def test_plan_pins_archives_but_environment_requires_live_evidence(self):
        original = self.plan['schedule']['history'][0]
        old = dict(origin={k:v for k,v in original.items() if k != 'groups'}, specs=[self.old],
                   summary={'builds':[{'identity':{'plan':self.full}}]}, environment={'sdk':'stable'})
        current = {s['partition']:dict(summary=s, environment={'sdk':'stable'}, origin={}) for s in self.reports}

        def replay(base, revision, run, job, *, history=False):
            self.assertEqual(history, run == '221')
            return old if run == '221' else current[job]

        with patch.object(proof, 'source_at'), patch.object(proof, 'source_proof', return_value={}), \
                patch.object(proof, 'audited_partition', side_effect=replay), patch.object(proof, 'git', return_value=self.payload):
            pending = proof.verify(Path(), 'a'*40)
            self.assertEqual(pending['status'], 'planned')
            self.assertIsNone(pending['native_executions'])
            done = proof.verify(Path(), 'a'*40, '222')
            self.assertFalse(done['release_qualified'])
            self.assertEqual(done['native_executions'], done['coverage']['fresh']['executions'])
            for field, value in (('environment', {'sdk':'changed'}),
                                 ('origin', dict(old['origin'], evidence_sha256='9'*64)),
                                 ('specs', [self.fresh[0]])):
                with patch.dict(old, {field:value}), self.assertRaises(ValueError):
                    proof.verify(Path(), 'a'*40, '222')


if __name__ == '__main__':
    unittest.main()
