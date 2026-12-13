"""Offline tests for selection and prioritization. No Xcode, network or native passes."""
from collections import Counter
from copy import deepcopy
import json
import unittest

import plan_development_checks as planner
import workflow_development as dev


def checked_plan():
    config = dev.schedule.baseline(json.loads((dev.ROOT/dev.PLAN).read_bytes()))
    if config['schema'] == 2:
        return config
    # Exercises also work while the repository is temporarily on a focused plan.
    files = dev.inventory.FILES
    swift = [[f] for f in files if f.split('/')[0] in dev.groups.SWIFT_TARGETS]
    ui = [dict(file=f, name=name) for f, names in files.items()
          if f.split('/')[0] in dev.groups.UI_TARGETS for name in names.split()]
    config.update(schema=2, swift_groups=swift, cases=ui, scheme_partitions=['ReaderDomain', 'YueJingUI'])
    config['expanded_sha256'] = dev.groups.selection_digest(dev.groups.expand(config))
    return config


class ImpactChecks(unittest.TestCase):
    def setUp(self):
        self.full = checked_plan()
        self.specs = dev.select(self.full)

    def test_focus_runs_only_requested_names_and_preserves_arguments(self):
        items = [pair for s in self.specs for pair in s['pairs'] if pair[1] in dev.inventory.PARAMETERIZED]
        self.assertTrue(items)
        names = ['::'.join(pair) for pair in items]
        plan = planner.schedule(self.full, names, focused=True)
        self.assertEqual(plan['schema'], 1)
        self.assertEqual([s['pairs'][0] for s in dev.select(plan)], items)
        report = dev.selection_summary(plan)
        self.assertEqual(report['planned_executions'], sum(dev.groups.executions(n) for _, n in items))
        self.assertIsNone(report['native_executions'])
        self.assertFalse(report['release_qualified'])
        for name in names:
            with self.assertRaises(ValueError):
                planner.schedule(self.full, [name, name.split('::')[1]], focused=True)

    def test_priorities_move_whole_groups_without_losing_isolation(self):
        old = deepcopy(self.full)
        priority = [next(s for s in reversed(self.specs) if s['kind'] == kind) for kind in ('host', 'ui')]
        names = ['::'.join(s['pairs'][-1]) for s in priority]
        result = planner.schedule(old, names, focused=False)
        ordered = dev.select(result)
        for spec in priority:
            self.assertEqual(next(s for s in ordered if s['kind'] == spec['kind']), spec)
        self.assertEqual([s for s in ordered if s['kind'] == 'domain'],
                         [s for s in self.specs if s['kind'] == 'domain'])
        self.assertEqual(Counter(tuple(s['pairs']) for s in ordered), Counter(tuple(s['pairs']) for s in self.specs))
        self.assertTrue(all(len(s['cases']) == 1 for s in ordered if s['kind'] == 'ui'))
        self.assertEqual(old, self.full)
        self.assertEqual(planner.schedule(result, names, focused=False), result)
        for key in old.keys() - {'expanded_sha256', 'swift_groups', 'cases'}:
            self.assertEqual(result[key], old[key])

    def test_never_substitute_a_new_plan_for_missing_cases(self):
        for names in ([], ['unregisteredTestName']):
            with self.assertRaises(ValueError):
                planner.schedule(self.full, names, focused=True)
        with self.assertRaises(ValueError):
            planner.schedule(dict(self.full, schema=1), [], focused=False)
        with self.assertRaises(ValueError):
            planner.schedule(dict(self.full, expanded_sha256='0'*64), [], focused=False)
        case = self.full['cases'].pop()
        self.full['expanded_sha256'] = dev.groups.selection_digest(dev.groups.expand(self.full))
        with self.assertRaisesRegex(ValueError, 'missing from the regression'):
            planner.schedule(self.full, [case['file']+'::'+case['name']], focused=False)

    def test_each_changed_input_stays_visible_for_review(self):
        paths = ['App/Story/Page.swift', 'Config/Info.plist', 'Sources/ReaderDomain/Store.swift',
                 'Tests/YueJingHostTests/Page.swift', 'Sources/TXTCore/Index.swift', dev.PLAN,
                 'project.yml', 'docs/Notes.md', 'unclassified']
        review = planner.review_inputs(paths)
        self.assertCountEqual([path for group in review.values() for path in group], paths)
        self.assertIn('unclassified', next(group for group in review.values() if 'project.yml' in group))
        self.assertFalse(any(paths[0] in group and paths[2] in group for group in review.values()))


if __name__ == '__main__':
    unittest.main()
