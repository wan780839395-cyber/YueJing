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
