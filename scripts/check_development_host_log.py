"""Local tests of development log attribution. No Xcode, network or model calls."""
from copy import deepcopy
from hashlib import sha256
import unittest

from check_workflow_native_groups import fixture
import development_host_log as host
import verify_development_coverage as audit
import workflow_native_groups as groups


HEADER = '2026-12-01 12:15:45.123456+0000 YueJing[223:445] '
UIKIT = HEADER + ('Unbalanced calls to begin/end appearance transitions for '
                  '<YueJing.ReaderViewController: 0x12abcde00>.')
WEBKIT = HEADER + (
    '[general] Failed to terminate process: Error Domain=com.apple.extensionKit.errorDomain '
    'Code=18 "(null)" UserInfo={NSUnderlyingError=0x123abc {Error Domain=RBSServiceErrorDomain '
    'Code=1 "Client not entitled" UserInfo={RBSEntitlement=com.apple.runningboard.terminateprocess, '
    'NSLocalizedFailureReason=Client not entitled, RBSPermanent=true}}}')
SPEC = groups._spec([('YueJingHostTests/FixtureTests.swift', name) for name in ('first', 'second')])
RAW, TREE, SUMMARY = fixture(SPEC)
SPLIT = (RAW.decode().replace('first() passed after', 'first() passed'+UIKIT+'\n after')
         .replace('second() started.', 'second() st'+WEBKIT+'\narted.'))


def parse(text=SPLIT, spec=SPEC, exit_code=0, timed_out=False):
    return host.parse('0', spec, text.encode(), exit_code, timed_out, action='test-without-building')


class ConsoleTests(unittest.TestCase):
    def test_preserve_original_event_receipts(self):
        original = host.freeze.parse_log_for_spec('0', SPEC, RAW, 0, False, action='test-without-building')
        self.assertEqual(parse(RAW.decode()), original)
        with self.assertRaisesRegex(ValueError, 'Impure/incomplete'):
            host.freeze.parse_log_for_spec('0', SPEC, SPLIT.encode(), 0, False, action='test-without-building')

    def test_both_split_points_preserve_original_warning_and_bytes(self):
        for data in (SPLIT, SPLIT.replace('\n', '\r\n')):
            checked = parse(data)
            groups.check_result(SPEC, checked, TREE, SUMMARY)
            digest = sha256(data.encode()).hexdigest()
            self.assertEqual(checked['log_sha256'], digest)
            self.assertEqual(checked['events']['raw_sha256'], digest)
            a, b = checked['events']['host_interleaves']
            self.assertEqual((a['name'], a['line'], a['end_line'], a['diagnostic']), ('first', 2, 3, UIKIT))
            self.assertEqual((b['name'], b['line'], b['end_line'], b['diagnostic']), ('second', 4, 5, WEBKIT))
            self.assertEqual(checked['events']['cases'][1]['finishes'][0]['line'], 6)
            for item in (a, b):
                span = data.splitlines(keepends=True)[item['line']-1:item['end_line']]
                self.assertEqual(item['raw_lines'], span)
                self.assertEqual(item['raw_span_sha256'], sha256(''.join(span).encode()).hexdigest())
                row = next(c for c in checked['events']['cases'] if c['name'] == item['name'])[item['field']][0]
                self.assertEqual(row['kind'], 'derived-host-console-interleave')
                self.assertEqual(row['text'], item['derived_text'])

    def test_gpu_idle_exit_inside_a_name_is_recorded_but_other_exits_fail(self):
        idle = HEADER + '[Process] 0x123abcdef - GPUProcessProxy::gpuProcessExited: reason=IdleExit'
        text = RAW.decode().replace('second() started.', 'seco' + idle + '\nnd() started.')
        for data in (text, text.replace('\n', '\r\n')):
            checked = parse(data)
            groups.check_result(SPEC, checked, TREE, SUMMARY)
            span, = checked['events']['host_interleaves']
            self.assertEqual((span['name'], span['field'], span['diagnostic']), ('second', 'starts', idle))
            self.assertEqual(span['derived_text'], '◇ Test second() started.')
            raw = data.splitlines(keepends=True)[span['line']-1:span['end_line']]
            self.assertEqual(span['raw_lines'], raw)
            self.assertEqual(span['raw_span_sha256'], sha256(''.join(raw).encode()).hexdigest())
            self.assertEqual(checked['log_sha256'], sha256(data.encode()).hexdigest())
        for change in ('Crash', 'IdleExit extra', 'IdleExit: error', 'IdleExit ✘ Test second() failed'):
            with self.subTest(reason=change), self.assertRaises(ValueError):
                parse(text.replace('IdleExit', change))
        for invalid in (text.replace('0x123abcdef', 'unknown'), text.replace('GPUProcessProxy', 'WebProcessProxy'),
                        text.replace('nd() started.', 'nd() ended.'), text + '◇ Test second() started.\n',
                        text.replace('✔ Test second() passed', '✘ Test second() failed')):
            with self.assertRaises(ValueError):
                parse(invalid)

    def test_failures_have_precedence_over_interleaving(self):
        for data in (SPLIT.replace('0.125 seconds.', '181.0 seconds.', 1),
                     SPLIT.replace('after 0.125', 'after missing', 1),
                     SPLIT.replace('✔ Test first() passed', '✘ Test first() failed'),
                     SPLIT.replace('ReaderViewController:', 'OtherController:'),
                     SPLIT.replace('Code=18', 'Code=17'),
                     SPLIT.replace('arted.', 'opped.'),
                     SPLIT.replace('\narted.', '\n\narted.'),
                     SPLIT.replace('✔ Test second() passed after 0.125 seconds.', ''),
                     SPLIT + '◇ Test first() started.\n',
                     SPLIT + '✔ Test second() passed after 0.125 seconds.\n',
                     SPLIT + '✘ Test first() recorded an issue at Fixture.swift:5\n',
                     SPLIT + '◇ Test first() skipped.\n',
                     SPLIT + '✘ Test first() failed after 0.1 seconds.\n',
                     SPLIT + '◇ Test stranger() started.\n',
                     SPLIT + '** TEST EXECUTE FAILED **\n'):
            with self.subTest(text=data), self.assertRaises(ValueError):
                parse(data)
        for kwargs in ({'timed_out': True}, {'exit_code': 65}, {'spec': dict(SPEC, kind='domain')},
                       {'spec': dict(SPEC, scheme='YueJingHost')}):
            with self.subTest(kwargs=kwargs), self.assertRaises(ValueError):
                parse(**kwargs)

    def test_independent_tree_and_summary_are_still_required(self):
        checked = parse()
        for key, value in (('result', 'Failed'), ('failedTests', 1), ('skippedTests', 1)):
            with self.assertRaises(ValueError):
                groups.check_result(SPEC, checked, TREE, {**SUMMARY, key:value})
        tree = deepcopy(TREE)
        tree['testNodes'][0]['children'][0]['children'][0]['children'].pop()
        with self.assertRaises(ValueError):
            groups.check_result(SPEC, checked, tree, SUMMARY)

    def test_no_reuse_or_substitution_for_a_collector_failure(self):
        record = {'excluded': {'6': {'group': groups.selection_digest([SPEC])}}}
        audit.require_fresh_exclusions(record, {'5': 'other'}, [SPEC])
        for keys, live in (({'6': 'excluded'}, [SPEC]), ({'5': 'other'}, []),
                           ({'5': 'other'}, [groups._spec(SPEC['pairs'][:1])])):
            with self.assertRaises(ValueError):
                audit.require_fresh_exclusions(record, keys, live)

    def test_failed_native_or_unknown_error_cannot_be_isolated(self):
        cases = [dict(target=SPEC['target'], file=file, name=name, status='unverified',
                      invocation_status='failed') for file, name in SPEC['pairs']]
        invocation = dict(target=SPEC['target'], status='failed', invocation_started=True, index=0,
                          exit_code=0, timed_out=False, case_timed_out=False, error='Impure/incomplete events')
        sim = dict(udid='ID', runtime_version='18.5', architecture='arm64', device_name='phone', physical_device=False)
        device = dict(deviceId='ID', osVersion='18.5', architecture='arm64', modelName='phone',
                      platform='iOS Simulator', osBuildNumber='1')
        config = dict(device=device, passedTests=2, failedTests=0, skippedTests=0, expectedFailures=0)
        summary = dict(SUMMARY, devicesAndConfigurations=[config])
        def attempt(data=SPLIT.encode(), **overrides):
            return audit.isolate_console_error(SPEC, {**invocation, **overrides}, data, TREE, summary, sim, cases)
        _, blocked = attempt()
        self.assertEqual(len(blocked['spans']), 2)
        for kwargs in ({'exit_code':65}, {'status':'passed'}, {'error':'No result'}, {'export_error':'failed'},
                       {'executions':2}, {'timed_out':True}, {'case_timed_out':True}, {'data':RAW}):
            with self.assertRaises(ValueError):
                attempt(**kwargs)
        config['failedTests'] = 1
        with self.assertRaises(ValueError):
            attempt()


class FailedHostSuiteTests(unittest.TestCase):
    def setUp(self):
        self.sim = dict(udid='ID', runtime_version='18.5', architecture='arm64', device_name='phone', physical_device=False)
        device = dict(deviceId='ID', osVersion='18.5', architecture='arm64', modelName='phone',
                      platform='iOS Simulator', osBuildNumber='1')
        config = dict(device=device, passedTests=1, failedTests=1, skippedTests=0, expectedFailures=0)
        failure = dict(testName='second()', targetName=SPEC['target'], testIdentifierString='FixtureTests/second()',
                       failureText='Expectation failed: value')
        self.summary = dict(SUMMARY, result='Failed', passedTests=1, failedTests=1, devicesAndConfigurations=[config],
                            testFailures=[failure])
        self.tree = dict(deepcopy(TREE), devices=[device])
        case = self.tree['testNodes'][0]
        for _ in range(3):
            case['result'] = 'Failed'
            case = case['children'][-1]
        case.update(result='Failed', children=[dict(name='FixtureTests.swift:42: Expectation failed: value',
                                                   nodeType='Failure Message', result='Failed')])
        issue = '✘ Test second() recorded an issue at FixtureTests.swift:42:2: Expectation failed: value'
        self.log = ('\n'.join(RAW.decode().splitlines()[:3] + [
            issue, '✘ Test second() failed after 0.1 seconds with 1 issue.',
            '✘ Suite FixtureTests failed after 1.2 seconds with 1 issue.',
            '✘ Test run with 2 tests failed after 1.3 seconds with 1 issue.', '** TEST EXECUTE FAILED **'])+'\n').encode()
        self.cases = [dict(target=SPEC['target'], file=file, name=name, status='unverified',
                           invocation_status='failed') for file, name in SPEC['pairs']]
        self.invocation = dict(target=SPEC['target'], status='failed', invocation_started=True,
                               exit_code=65, timed_out=False, case_timed_out=False,
                               layers=dict(native_status='failed',
                                           business=dict(outcome='assertion_failed', first_assertion=dict(line=4, message=issue)),
                                           export=dict(error=None, sections=dict(summary='readable', tests='readable'))))

    def exclude(self, **edits):
        args = dict(spec=SPEC, invocation=self.invocation, log=self.log, tree=self.tree,
                    summary=self.summary, simulator=self.sim, cases=self.cases)
        return audit.exclude_host_assertion(**{**args, **edits})[1]

    def test_every_case_including_the_passing_sibling_must_run_again(self):
        blocked = self.exclude()
        self.assertEqual(blocked['failed_identifier'], 'FixtureTests/second()')
        self.assertEqual(blocked['log_sha256'], sha256(self.log).hexdigest())
        self.assertNotIn('executions', blocked)
        record = {'excluded': {'3': blocked}}
        audit.require_fresh_exclusions(record, {}, [SPEC])
        for selected, live in (({'3': blocked['group']}, [SPEC]), ({}, []),
                               ({}, [groups._spec(SPEC['pairs'][1:])]), ({}, [groups._spec(SPEC['pairs'][:1])])):
            with self.assertRaises(ValueError):
                audit.require_fresh_exclusions(record, selected, live)

    def test_exclusion_cannot_cover_an_unexplained_outcome(self):
        for changes in (dict(exit_code=0), dict(invocation_started=False), dict(case_timed_out=True),
                        dict(timed_out=True), dict(status='passed'), dict(error='missing'), dict(executions=1)):
            with self.assertRaises(ValueError):
                self.exclude(invocation={**self.invocation, **changes})
        for mutations in (dict(log=RAW), dict(log=self.log + self.log), dict(log=self.log.replace(b'42:2:', b'43:2:')),
                          dict(log=self.log.replace(b'first() started', b'first() skipped')),
                          dict(log=self.log.replace(b'first() passed', b'first() failed')),
                          dict(tree=TREE | {'devices': self.tree['devices']}), dict(simulator={**self.sim, 'udid':'other'}),
                          dict(summary=dict(self.summary, skippedTests=1)), dict(summary=dict(self.summary, failedTests=2)),
                          dict(cases=[dict(self.cases[0], status='passed'), self.cases[1]]),
                          dict(spec=dict(SPEC, kind='ui')), dict(cases=self.cases[:1])):
            with self.assertRaises(ValueError):
                self.exclude(**mutations)


if __name__ == '__main__':
    unittest.main()
