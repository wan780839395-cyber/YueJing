"""Version 2 of development-targeted. One build per scheme, one receipt per test.

A plan partitions every Domain and Host declaration into explicit invocations.
UI actions have their own fixtures, app launches, timeout and evidence folders.
The version 1 single-declaration plan remains a distinct contract.
"""
from collections import Counter
import hashlib
import json
from pathlib import Path
import re

import task3_test_inventory as inventory

SWIFT_TARGETS = ('ReaderDomainTests', 'YueJingHostTests')
UI_TARGETS = ('YueJingUITests', 'YueJingEPUBUITests')


def require(ok, message):
    if not ok:
        raise ValueError(message)


def _spec(pairs):
    targets = {rel.split('/')[0] for rel, _ in pairs}
    require(len(targets) == 1, 'An invocation must have one nonempty target')
    target, = targets
    names = [name for _, name in pairs]
    require(len(names) == len(set(names)), 'Ambiguous declaration names in an invocation')
    kind = 'domain' if target == SWIFT_TARGETS[0] else ('host' if target == SWIFT_TARGETS[1] else 'ui')
    scheme = 'ReaderDomain' if kind == 'domain' else 'YueJingUI'
    return dict(target=target, scheme=scheme, kind=kind, cases=names, pairs=pairs)


def expand(plan, *, reviewed_files=None):
    """Only include known suites. File order, parameter signatures and UI selectors are signed by the plan hash."""
    declarations = inventory.FILES if reviewed_files is None else reviewed_files
    groups = plan['swift_groups']
    require(isinstance(groups, list) and groups, 'Missing Swift groups')
    expected = {rel for rel in declarations if rel.split('/')[0] in SWIFT_TARGETS}
    remaining = set(expected)
    specs = []
    for files in groups:
        require(isinstance(files, list) and files, 'Missing native suite')
        pairs = []
        for rel in files:
            require(isinstance(rel, str) and rel in remaining, 'Unknown or duplicate Swift suite')
            remaining.remove(rel)
            pairs.extend((rel, name) for name in declarations[rel].split())
        specs.append(_spec(pairs))
    require(not remaining, 'Missing Domain or Host suite')
    require(isinstance(plan['cases'], list) and plan['cases'], 'Missing UI selection')
    seen = set()
    for row in plan['cases']:
        require(isinstance(row, dict) and set(row) == {'file', 'name'}, 'Malformed UI selection')
        rel, name = row['file'], row['name']
        require(isinstance(rel, str) and isinstance(name, str) and rel.split('/')[0] in UI_TARGETS
                and name in declarations.get(rel, '').split() and (rel, name) not in seen,
                'Unknown or duplicate UI declaration')
        seen.add((rel, name))
        specs.append(_spec([(rel, name)]))
    return specs


def selection_digest(specs):
    encoded = json.dumps(dict(groups=specs, parameters=inventory.PARAMETERIZED),
                         sort_keys=True, separators=(',', ':')).encode()
    return hashlib.sha256(encoded).hexdigest()


def select(plan):
    specs = expand(plan)
    require(selection_digest(specs) == plan['expanded_sha256'], 'Expanded test selection drift')
    return specs


def signature(name):
    return name + inventory.PARAMETERIZED.get(name, {}).get('signature', '()')


def executions(name):
    return len(inventory.PARAMETERIZED.get(name, {}).get('values', [None]))


def check_result(spec, counts, document, summary):
    """Match the raw log to the independent Xcode test tree, with exact suite identity.

    Xcode 16.4 reports one summary item for a parameterized declaration, and
    one Arguments child for each execution. Check both levels separately.
    """
    expected = Counter(Path(rel).stem + '/' + signature(name) for rel, name in spec['pairs'])
    names = spec['cases']
    require(counts.get('declarations_passed') == len(expected)
            and Counter(counts.get('passed', [])) == Counter(names)
            and counts.get('executions') == sum(map(executions, names)),
            'Log counts differ from the selected declarations')
    require(isinstance(summary, dict) and summary.get('result') == 'Passed'
            and summary.get('totalTestCount') == summary.get('passedTests') == len(expected)
            and all(summary.get(k) == 0 for k in ('skippedTests', 'failedTests', 'expectedFailures')),
            'Native summary is not a clean pass')
    require(isinstance(document, dict) and isinstance(document.get('testNodes'), list)
            and len(document['testNodes']) == 1, 'Expected one test plan in xcresult')
    root = document['testNodes'][0]

    def children(node, kind):
        require(isinstance(node, dict) and node.get('nodeType') == kind and node.get('result') == 'Passed',
                'Unexpected, failed or skipped xcresult node')
        content = node.get('children', [])
        require(isinstance(content, list), 'Malformed xcresult children')
        return content

    bundles = children(root, 'Test Plan')
    require(root.get('name') == spec['scheme'] and len(bundles) == 1, 'Wrong plan or extra test bundle')
    bundle = bundles[0]
    suites = children(bundle, 'UI test bundle' if spec['kind'] == 'ui' else 'Unit test bundle')
    require(bundle.get('name') == spec['target'], 'Wrong result bundle target')
    observed = Counter()
    for suite in suites:
        cases = children(suite, 'Test Suite')
        require(cases and isinstance(suite.get('name'), str), 'Missing result suite identity or cases')
        for case in cases:
            leaves = children(case, 'Test Case')
            identifier = case.get('nodeIdentifier')
            require(isinstance(identifier, str) and identifier in expected and
                    identifier == suite['name'] + '/' + case.get('name', ''), 'Unexpected native declaration')
            name = identifier.split('/')[-1].split('(')[0]
            if name in inventory.PARAMETERIZED:
                from run_epub_freeze_validation import parameter_result
                parameter_result(document, name)
                require(len(leaves) == executions(name) and
                        all(leaf.get('nodeType') == 'Arguments' and not leaf.get('children') for leaf in leaves),
                        'Unexpected parameter execution tree')
            else:
                require(not leaves, 'Unexpected non-parameterized test children')
            observed[identifier] += 1
    require(expected == observed, 'Missing, repeated or extra xcresult declarations')


def publish_declarations(result, specs, output, write_json):
    """Do not apportion a successful count to any member of an unverified group."""
    groups = result.pop('cases')
    result['invocations'] = groups
    rows = result['cases'] = []
    for i, (spec, group) in enumerate(zip(specs, groups, strict=True), 1):
        evidence = f'group-{i:02d}'
        status = group['status']
        if status == 'passed':
            counts = json.loads((output/evidence/'counts.json').read_bytes())
            events = {c['name']: c for c in counts['events']['cases']}
        for rel, name in spec['pairs']:
            row = dict(index=len(rows), target=spec['target'], file=rel, name=name,
                       evidence=evidence, invocation_status=status, status=status)
            if status == 'passed':
                case = events[name]
                finish = case['finishes'][0]
                duration = re.search(r'(?:after |\()([0-9.]+) seconds?', finish['text'])
                row.update(executions=executions(name), start_line=case['starts'][0]['line'],
                           finish_line=finish['line'], log_sha256=counts['log_sha256'],
                           test_body_seconds=float(duration[1]) if duration else None)
            elif len(spec['pairs']) > 1 and status not in ('blocked', 'not_run'):
                row['status'] = 'unverified'
            rows.append(row)
            folder = output/f'case-{len(rows):04d}'
            folder.mkdir()
            write_json(folder/'execution.json', row)
