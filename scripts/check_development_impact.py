"""Offline tests for selection and prioritization. No Xcode, network or native passes."""
from collections import Counter
from contextlib import redirect_stderr, redirect_stdout
from copy import deepcopy
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import plan_development_checks as planner
import workflow_development as dev
import workflow_failure_details as diagnostics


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

    def narrowed(self, paths, extra=()):
        review = planner.impact_review(self.full, 'a'*40, 'HEAD', paths, [list(p) for p in extra])
        return dev.schedule.distribute(self.full, [], {}, {}, review=review)

    def test_story_impact_preserves_real_interactions_and_explains_every_omission(self):
        menu = self.narrowed([planner.impact.MENU])
        story = self.narrowed(['Sources/ReaderDomain/StoryFrontendBlocks.swift'])
        for path in ('App/Story/StoryInlineActionPanels.swift', 'Sources/ReaderDomain/StoryImageGeneration.swift',
                     'Sources/ReaderDomain/StoryDirectCinema.swift',
                     'Sources/ReaderDomain/StoryMessageState.swift', 'Sources/ReaderDomain/StoryTextFormatting.swift'):
            self.assertEqual(dev.select(self.narrowed([path])), dev.select(story))
        self.assertIn('testStoryHTMLChoiceFillsAndReplacesDraftWithoutSending',
                      {name for s in dev.select(story) for name in s['cases']})
        for selected in (menu, story):
            specs = dev.select(selected)
            self.assertLess(len(specs), len(self.specs))
            self.assertTrue(planner.impact.PLAYER_PATHS <= {n for s in specs for n in s['cases']})
            self.assertFalse(any('EPUB' in path for s in specs for path,_ in s['pairs']))
            preview = planner.review_rows(selected)
            self.assertTrue(all(row['reasons'] for row in preview))
            self.assertCountEqual([key for row in preview for key in row['declarations']],
                                  [key for s in self.specs for key in s['pairs']])
            self.assertEqual(dev.schedule.baseline(selected), self.full)
            coverage = selected['schedule']['impact']['groups']
            registered = sorted((f,n) for f,v in dev.inventory.FILES.items() for n in v.split())
            outside = [(f,n) for f,names in coverage['outside_regression'].items() for n in names]
            self.assertEqual(sorted(outside+[p for row in preview for p in row['declarations']]), registered)
            self.assertIsNone(dev.selection_summary(selected)['native_executions'])
        self.assertLess(len(dev.select(menu)), len(dev.select(story)))

    def test_epub_fixtures_keep_the_continuous_path_and_both_arguments(self):
        candidate = self.narrowed(['Tests/YueJingHostTests/EPUBReaderHostTests.swift',
                                   'Tests/YueJingHostTests/EPUBAutoReadHostTests.swift'])
        candidate['schedule']['single_mac'] = True
        live = dev.select(candidate)
        names = {n for s in live for n in s['cases']}
        self.assertIn('epubRecentBooksReusePagesAcrossSwitchesAndEvictOnlyIdleLRU', names)
        self.assertIn('epubCompatibilityWebKitLoadsStaticImagePageAndRestoresAnchor', names)
        self.assertIn('epubAutoReadAdvancesAcrossResidentChaptersAndStopsAtBookEnd', names)
        self.assertIn('epubDamagedClosedWorkspaceFallsBackWithoutTrustingMtime', names)
        self.assertEqual(dev.selection_summary(candidate)['planned_executions'], len(names)+1)
        self.assertTrue(all(set(s['cases']) <= names for s in self.specs if names.intersection(s['cases'])))

    def test_unknown_or_shared_inputs_keep_regression(self):
        for other in ('project.yml', '.github/workflows/task3-validate.yml', 'Sources/ReaderDomain/Store.swift',
                      'App/Story/Unknown.swift', 'scripts/workflow_development.py'):
            planned = self.narrowed([planner.impact.MENU, other])
            self.assertCountEqual(map(dev.schedule.group_id, dev.select(planned)),
                                  map(dev.schedule.group_id, self.specs))

    def test_local_preview_and_real_selection_never_substitute_for_one_another(self):
        with tempfile.TemporaryDirectory() as temp:
            cfg = Path(temp) / dev.PLAN
            cfg.parent.mkdir(parents=True)
            cfg.write_text(json.dumps(self.full), encoding='utf-8')
            digest = hashlib.sha256(cfg.read_bytes()).hexdigest()
            def local_git(root, verb, *args):
                if verb == 'rev-parse':
                    return 'a'*40
                if verb == 'diff':
                    return ''
                if verb == 'show':
                    return json.dumps(dict(self.full, expanded_sha256='0'*64))
                raise AssertionError(verb)
            argv = ['plan', 'impact', '--base', 'HEAD', '--preview-path', planner.impact.MENU]
            with patch.object(dev, 'ROOT', Path(temp)), patch.object(dev, 'git', local_git), \
                 patch.object(planner.impact, 'tree_digest', return_value='b'*64), \
                 patch.object(sys, 'argv', argv), redirect_stdout(io.StringIO()) as out:
                planner.main()
                report = json.loads(out.getvalue())
                self.assertEqual(report['kind'], 'EXAMPLE_ONLY')
                self.assertEqual(report['regression_source'], 'local-plan-sha256:' + digest)
                self.assertIsNone(report['native_executions'])
                with patch.object(sys, 'argv', argv + ['--apply']), redirect_stderr(io.StringIO()), self.assertRaises(SystemExit):
                    planner.main()
                self.assertEqual(hashlib.sha256(cfg.read_bytes()).hexdigest(), digest)
                with patch.object(sys, 'argv', argv + ['--regression-ref', 'HEAD']), self.assertRaisesRegex(ValueError, 'drift'):
                    planner.main()
                cfg.write_text(json.dumps(dict(self.full, expanded_sha256='0'*64)), encoding='utf-8')
                with self.assertRaisesRegex(ValueError, 'drift'):
                    planner.main()

    def test_reject_forged_or_incomplete_review_and_selection(self):
        candidate = self.narrowed([planner.impact.MENU])
        for field in ('selected','omitted','outside_regression'):
            bad = deepcopy(candidate)
            bad['schedule']['impact']['groups'][field].popitem()
            with self.assertRaises(ValueError):
                dev.select(bad)
        bad = deepcopy(candidate)
        bad['schedule']['jobs']['YueJingUI'].pop()
        with self.assertRaises(ValueError):
            dev.select(bad)
        bad = deepcopy(candidate)
        bad['schedule']['impact']['paths'].append('project.yml')
        with self.assertRaises(ValueError):
            dev.select(bad)
        bad = deepcopy(candidate)
        bad['schedule']['impact']['tree'] = '1'*64
        with self.assertRaises(ValueError):
            planner.impact.check_source(bad, dev.ROOT, 'HEAD', check_base=False)

    def test_retry_report_adds_every_blocked_or_failed_group_and_grants_no_pass(self):
        paths = ['TXTAutoReadingTests', 'EPUBReaderHostTests']
        cases = [next(p for s in self.specs for p in s['pairs'] if stem+'.swift' in p[0]) for stem in paths]
        report = dict(qualification='DEVELOPMENT_ONLY', release_qualified=False, cases=[
            dict(file=file, name=name, status=status, evidence='group-01') for (file,name),status in
            zip(cases, ('blocked','unverified'))])
        requested = planner.resolve(planner.impact.retry_cases(report))
        candidate = self.narrowed([], requested)
        self.assertEqual(candidate['schedule']['history'], [])
        for path in paths:
            expected = next(s for s in self.specs if any(path+'.swift' in p for p,_ in s['pairs']))
            self.assertIn(expected, dev.select(candidate))
        for row in report['cases']:
            row['status'] = 'passed'
        with self.assertRaises(ValueError):
            planner.impact.retry_cases(report)

    def test_each_changed_input_stays_visible_for_review(self):
        paths = ['App/Story/Page.swift', 'Config/Info.plist', 'Sources/ReaderDomain/Store.swift',
                 'Tests/YueJingHostTests/Page.swift', 'Sources/TXTCore/Index.swift', dev.PLAN,
                 'project.yml', 'docs/Notes.md', 'unclassified']
        review = planner.review_inputs(paths)
        self.assertCountEqual([path for group in review.values() for path in group], paths)
        self.assertIn('unclassified', next(group for group in review.values() if 'project.yml' in group))
        self.assertFalse(any(paths[0] in group and paths[2] in group for group in review.values()))

    def test_epub_stages_keep_case_order_and_do_not_mark_later_actions_as_executed(self):
        with tempfile.TemporaryDirectory() as temporary:
            log = Path(temporary)/'native.log'
            log.write_text('\n'.join([
                'EPUB_HOST_STEP operation=recent-return-A-paged stage=close',
                'EPUB_HOST_STEP operation=close-budget stage=load',
                'EPUB_HOST_FAILURE operation=close-budget stage=wait-ready site=1177',
                '✘ Test first() recorded an issue at Test.swift:1177:13: Expectation failed: ready',
                '✘ Test second() recorded an issue at Test.swift:15:41: Expectation failed: condition()',
                'EPUB_HOST_FAILURE operation=motion-original-scroll stage=open site=15',
            ]), encoding='utf8')
            result = diagnostics.failure_details('reader', logs=[log])
        self.assertEqual(result['first_failure']['case'], 'first')
        self.assertEqual(result['first_failure']['source']['line'], 1177)
        self.assertEqual(result['first_failure']['root_cause'], 'unknown')
        self.assertEqual([(s['operation'],s['stage'],s['line']) for s in result['epub_steps']],
                         [('recent-return-A-paged','close',1), ('close-budget','load',2), ('close-budget','wait-ready',3),
                          ('motion-original-scroll','open',6)])
        rendered = diagnostics.failure_markdown([result])
        self.assertIn('close-budget / wait-ready', rendered)
        self.assertNotIn('close-budget / close', rendered)
        self.assertIn('motion-original-scroll / open', rendered)


if __name__ == '__main__':
    unittest.main()
