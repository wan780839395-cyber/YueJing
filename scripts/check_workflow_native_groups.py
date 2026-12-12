"""Simulate grouped scheduling without building an app, starting a simulator or dispatching a job."""
from collections import Counter
from copy import deepcopy
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import workflow_development as dev
import workflow_native_groups as groups
import run_epub_freeze_validation as freeze
import workflow_case_layers

PLAN = json.loads((dev.ROOT / dev.PLAN).read_bytes())
SPECS = dev.select(PLAN)


def fixture(spec):
    lines, suites = [], {}
    ui = spec['kind'] == 'ui'
    for file, name in spec['pairs']:
        suite = Path(file).stem
        signature = groups.signature(name)
        case = dict(name=signature, nodeType='Test Case', result='Passed', nodeIdentifier=suite + '/' + signature)
        suites.setdefault(suite, []).append(case)
        if ui:
            leaf = f"Test Case '-[{spec['target']}.{suite} {name}]'"
            lines.extend([leaf + ' started.', leaf + ' passed (0.125 seconds).',
                          'Executed 1 test, with 0 failures (0 unexpected) in 0.125 seconds'])
        else:
            lines.append('◇ Test ' + signature + ' started.')
            if name in dev.inventory.PARAMETERIZED:
                case['children'] = []
                for value in ('false', 'true'):
                    lines.append(f'◇ Passing 1 argument symlink → {value} to {signature}.')
                    case['children'].append(dict(name=value, nodeType='Arguments', result='Passed'))
            lines.append('✔ Test ' + signature + ' passed after 0.125 seconds.')
    n = len(spec['pairs'])
    if not ui:
        lines.append(f'Test run with {n} tests passed after 1.0 seconds.')
    lines.append('** TEST EXECUTE SUCCEEDED **')
    bundle = dict(name=spec['target'], nodeType='UI test bundle' if ui else 'Unit test bundle', result='Passed',
                  children=[dict(name=k, nodeType='Test Suite', result='Passed', children=v) for k, v in suites.items()])
    tree = dict(testNodes=[dict(name=spec['scheme'], nodeType='Test Plan', result='Passed', children=[bundle])])
    summary = dict(result='Passed', totalTestCount=n, passedTests=n, skippedTests=0, failedTests=0, expectedFailures=0)
    return ('\n'.join(lines) + '\n').encode(), tree, summary


def parsed(spec, raw):
    return freeze.parse_log_for_spec('group', spec, raw, 0, False, action='test-without-building')


class GroupedChecks(unittest.TestCase):
    def test_exact_coverage_and_two_builds(self):
        pairs = Counter(pair for spec in SPECS for pair in spec['pairs'])
        for rel, names in dev.inventory.FILES.items():
            if rel.split('/')[0] in groups.SWIFT_TARGETS:
                self.assertTrue(all(pairs[(rel, c)] == 1 for c in names.split()))
        self.assertEqual({s['scheme'] for s in SPECS}, {'ReaderDomain', 'YueJingUI'})
        self.assertTrue(all(len(s['cases']) == 1 for s in SPECS if s['kind'] == 'ui'))
        self.assertTrue(all(n == 1 for n in pairs.values()))
        self.assertLess(len(SPECS), len(pairs))
        self.assertEqual(dev.selection_summary(PLAN)['selected_declarations'], len(pairs))

    def test_partitioning_only_changes_grouped_simulator_compiler_schedule(self):
        for scheme in ('ReaderDomain', 'YueJingUI'):
            args = (scheme, dev.GENERIC_SIM, 'derived', 'build.xcresult')
            original = dev.build_command(*args)
            self.assertFalse(any('OTHER_SWIFT_FLAGS=' in value for value in original))
            with patch.object(dev.os, 'cpu_count', return_value=3):
                self.assertEqual(dev.build_command(*args, grouped=True),
                                 original + ['OTHER_SWIFT_FLAGS=$(inherited) -driver-batch-count 3'])
            with patch.object(dev.os, 'cpu_count', return_value=None):
                self.assertEqual(dev.build_command(*args, grouped=True), original)
        for spec in SPECS:
            command = dev.test_command(spec, 'sim', 'derived', 'test.xcresult', PLAN['case_timeout_seconds'])
            self.assertFalse(any('OTHER_SWIFT_FLAGS=' in value for value in command))

    def test_legacy_cap_not_changed_by_grouped_selector(self):
        plan = deepcopy(PLAN)
        plan.pop('swift_groups')
        plan.pop('expanded_sha256')
        plan['schema'] = 1
        plan['cases'] = dev.selection_summary(PLAN)['selected'][:25]
        with self.assertRaisesRegex(ValueError, '1..24'):
            dev.select(plan)
        plan['cases'].pop()
        self.assertEqual(len(dev.select(plan)), 24)

    def test_plan_drift_rejected(self):
        for mutate in (lambda p: p['swift_groups'].pop(),
                       lambda p: p['swift_groups'].reverse(),
                       lambda p: p['swift_groups'][0].append(p['swift_groups'][0][0]),
                       lambda p: p['cases'].append(p['cases'][0]),
                       lambda p: p['cases'].pop(), lambda p: p.update(total_timeout_seconds=3001),
                       lambda p: p.update(expanded_sha256='f'*64)):
            plan = deepcopy(PLAN)
            mutate(plan)
            with self.assertRaises(ValueError):
                dev.select(plan)

    def test_every_selector_round_trips(self):
        for spec in SPECS:
            cmd = dev.test_command(spec, 'simulator-fixture', 'derived', 'result', 180)
            selected = [item for item in cmd if item.startswith('-only-testing:')]
            self.assertEqual(selected, ['-only-testing:' + rel[:-6] + '/' +
                (name if spec['kind'] == 'ui' else groups.signature(name)) for rel, name in spec['pairs']])
            self.assertIn('-parallel-testing-enabled', cmd)
            self.assertEqual(cmd[cmd.index('-parallel-testing-enabled') + 1], 'NO')
            raw, tree, summary = fixture(spec)
            groups.check_result(spec, parsed(spec, raw), tree, summary)

    def test_summary_or_tree_cannot_override_log(self):
        spec = next(s for s in SPECS if len(s['pairs']) > 1)
        raw, tree, summary = fixture(spec)
        first = raw.splitlines(keepends=True)[0]
        for bad in (raw.replace(first, b''), first+raw, raw.replace(b'passed', b'skipped', 1),
                    raw.replace(b'passed', b'failed', 1), raw.replace(b'0.125', b'181.000', 1),
                    raw + b'Test unselected() started.\n', raw + b'** TEST EXECUTE FAILED **\n'):
            with self.assertRaises(ValueError):
                parsed(spec, bad)

    def test_log_cannot_override_forged_tree(self):
        spec = next(s for s in SPECS if len(s['pairs']) > 1)
        raw, tree, summary = fixture(spec)
        counts = parsed(spec, raw)
        for mutate in (lambda c: c.clear(), lambda c: c.append(c[0]), lambda c: c[0].update(result='Skipped'),
                       lambda c: c[0].update(nodeIdentifier='OtherSuite/almost()'),
                       lambda c: c[0].update(children=[dict(nodeType='Arguments', result='Passed')])):
            doc = deepcopy(tree)
            mutate(doc['testNodes'][0]['children'][0]['children'][0]['children'])
            with self.assertRaises(ValueError):
                groups.check_result(spec, counts, doc, summary)
        for change in ({'skippedTests': 1}, {'totalTestCount': 0}, {'failedTests': 1},
                       {'expectedFailures': 1}, {'result': 'Failed'}):
            with self.assertRaises(ValueError):
                groups.check_result(spec, counts, tree, {**summary, **change})

    def test_parameter_leaf_omission_is_not_a_pass(self):
        spec = next(s for s in SPECS if set(s['cases']).intersection(dev.inventory.PARAMETERIZED))
        raw, tree, summary = fixture(spec)
        cases = [c for suite in tree['testNodes'][0]['children'][0]['children'] for c in suite['children']]
        case = next(c for c in cases if 'children' in c)
        case['children'].pop()
        with self.assertRaises(ValueError):
            groups.check_result(spec, parsed(spec, raw), tree, summary)

    def exercises(self, corrupt):
        builds, tests = [], []

        def run(cmd, path, budget, *, cwd):
            self.assertGreater(budget, 0)
            scheme = cmd[cmd.index('-scheme') + 1]
            if cmd[1] == 'build-for-testing':
                builds.append(scheme)
                product = Path(cmd[cmd.index('-derivedDataPath') + 1])/'Build/Products'
                product.mkdir(parents=True)
                (product/'fixture.txt').write_bytes(b'synthetic')
                path.write_bytes(b'fixture')
            else:
                self.assertEqual(cmd[1], 'test-without-building')
                spec = SPECS[len(tests)]
                tests.append(scheme)
                raw, tree, summary = fixture(spec)
                if corrupt and len(tests) == 1:
                    summary['failedTests'] = 1
                Path(cmd[cmd.index('-resultBundlePath') + 1]).mkdir()
                path.write_bytes(raw)
                dev.write_json(path.parent/'xcresult-tests.json', tree)
                dev.write_json(path.parent/'xcresult-summary.json', summary)
            return 0, False

        with TemporaryDirectory() as temp, patch.object(dev, 'preflight', return_value=PLAN), \
                patch.object(dev, 'prepare_runtime', return_value='simulator-fixture'):
            output = Path(temp)/'evidence'
            data = dev.execute(PLAN, output, root=Path(temp), runner=run, identity_factory=lambda s: {'scheme': s},
                               exporter=lambda *a, **kw: None)
            self.assertEqual(builds, ['ReaderDomain', 'YueJingUI'])
            self.assertEqual(len(tests), len(SPECS))
            self.assertEqual(data['selected_declarations'], len(data['cases']))
            self.assertFalse(data['release_qualified'])
            self.assertEqual(len(workflow_case_layers.replay(output)), data['selected_declarations'])
            for i, case in enumerate(data['cases'], 1):
                receipt = json.loads((output/f'case-{i:04d}/execution.json').read_bytes())
                self.assertEqual(case, receipt)
                if corrupt and case['evidence'] == 'group-01':
                    self.assertEqual(case['status'], 'unverified')
                    self.assertNotIn('executions', case)
                else:
                    self.assertEqual(case['status'], 'passed')
                    self.assertEqual(case['test_body_seconds'], 0.125)
                    self.assertLess(case['start_line'], case['finish_line'])
                    self.assertTrue((output/case['evidence']/'counts.json').is_file())
            self.assertEqual(data['status'], 'failed' if corrupt else 'passed')
            self.assertEqual(data['native_executions'], None if corrupt else data['planned_executions'])

    def test_complete_simulated_schedule(self):
        self.exercises(False)

    def test_unverified_group_is_never_credited(self):
        self.exercises(True)


if __name__ == '__main__':
    unittest.main()
