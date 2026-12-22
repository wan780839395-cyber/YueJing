"""Plan focused checks or reprioritize a complete regression. Never dispatch or credit a test."""
import argparse
from collections import Counter
from copy import deepcopy
import hashlib
import json
from pathlib import Path
from statistics import median

import workflow_development as dev
import workflow_development_impact as impact


def review_inputs(paths):
    """Show dependencies to review, without treating a path match as proof of isolation."""
    impact = {}
    for path in paths:
        if path.startswith(('App/', 'Config/')):
            area = 'App, hosted tests, UI, device build'
        elif path.startswith(('Sources/ReaderDomain/', 'Sources/CWOFF2/')):
            area = 'ReaderDomain and all App consumers'
        elif path.startswith('Sources/TXTCore/'):
            area = 'TXTCore, ReaderDomain and all App consumers'
        elif path.startswith('Tests/') and path.count('/') >= 2:
            area = 'Test inputs: ' + path.split('/')[1]
        elif path == dev.PLAN:
            area = 'Selection and plan digest'
        elif path.startswith('docs/') or path == 'README.md':
            area = 'Documentation'
        else:
            area = 'Review shared build, validation or unknown inputs'
        impact.setdefault(area, []).append(path)
    return impact


def resolve(names):
    pairs = [(file, name) for file, cases in dev.inventory.FILES.items() for name in cases.split()]
    selected = []
    for selector in names:
        matches = [p for p in pairs if selector in (p[1], '::'.join(p))]
        dev.require(len(matches) == 1, 'Use a registered name or exact file::name: ' + selector)
        dev.require(matches[0] not in selected, 'Duplicate selection: ' + selector)
        selected.append(matches[0])
    return selected


def schedule(full, names, *, focused):
    """Version 1 runs exact cases. Version 2 moves intact groups and individual UI launches."""
    full = dev.schedule.baseline(full)
    dev.require(full.get('schema') == 2, 'Supply the grouped plan with --regression-ref')
    selected = resolve(names)
    result = deepcopy(full)
    if focused:
        for field in ('scheme_partitions', 'swift_groups', 'expanded_sha256'):
            result.pop(field, None)
        result.update(schema=1, cases=[dict(file=f, name=n) for f, n in selected])
        dev.select(result)  # Keep the existing single-case limits and target rules.
        return result

    original = dev.select(full)
    rank = {pair: index for index, pair in enumerate(selected)}
    covered = {pair for spec in original for pair in spec['pairs']}
    dev.require(rank.keys() <= covered, 'Prioritized case missing from the regression plan')

    def priority(spec):
        return min((rank[p] for p in spec['pairs'] if p in rank), default=len(rank))

    for key, ui in [('swift_groups', False), ('cases', True)]:
        specs = [s for s in original if (s['kind'] == 'ui') == ui]
        # Keep the scheme schedule. Only change order within each scheme.
        for scheme in dict.fromkeys(s['scheme'] for s in specs):
            slots = [i for i, spec in enumerate(specs) if spec['scheme'] == scheme]
            order = sorted(slots, key=lambda i: priority(specs[i]))
            for dest, src in zip(slots, order, strict=True):
                result[key][dest] = deepcopy(full[key][src])
    result['expanded_sha256'] = dev.groups.selection_digest(dev.groups.expand(result))

    def group_ids(specs):
        return Counter((s['scheme'], s['target'], tuple(s['pairs'])) for s in specs)

    dev.require(group_ids(original) == group_ids(dev.select(result)), 'Regression group membership changed')
    return result


def propose_history(full, evidence, origins, timings, app_jobs, *, review=None):
    """Costs affect order only. Only a fully replayed source can reserve an old group."""
    import verify_development_coverage as audit
    history = []
    for origin in origins:
        revision, run_id, partition, indices = origin.split('/')
        row = audit.audited_partition(evidence, revision, run_id, partition, history=True)
        positions = indices.split(',')
        dev.require(len(set(positions)) == len(positions) and all(
            n.isdecimal() and 0 < int(n) <= len(row['specs']) for n in positions), 'Invalid source group numbers')
        selected = {n: dev.schedule.group_id(row['specs'][int(n)-1]) for n in positions}
        dev.require(not (set(selected) & set(row['excluded'])), 'Cannot reuse an excluded invocation')
        history.append(dict(**row['origin'], groups=selected))

    samples, costs = {}, {}
    for path in timings:
        doc = json.loads(path.read_bytes())
        for inv in doc['invocations']:
            seconds = inv.get('elapsed_seconds', 0)
            if seconds > 0:
                samples.setdefault(inv['target'], []).append(seconds)
                label = f"group-{inv['index']+1:02d}"
                for case in doc['cases']:
                    if case['evidence'] == label:
                        costs[case['file'], case['name']] = seconds
    weights = {}
    for spec in dev.select(full):
        default = median(samples.get(spec['target'], [1]))
        weights[dev.schedule.group_id(spec)] = max((costs[p] for p in spec['pairs'] if p in costs),
                                                   default=default)
    return dev.schedule.distribute(full, history, weights, {'YueJingUI': app_jobs}, review=review)


def impact_review(plan, base, head, paths, extra):
    specs = dev.select(plan)
    paths = sorted({p for p in paths if impact.source_path(p)})
    return dict(base=base, tree=impact.tree_digest(dev.ROOT, head), paths=paths, extra=extra,
                groups=impact.decisions(specs, paths, extra))


def review_rows(plan):
    """Readable preview, including unselected declarations and their original invocation."""
    reasons = plan['schedule']['impact']['groups']
    result = []
    for i, spec in enumerate(dev.select(dev.schedule.baseline(plan)), 1):
        key = dev.schedule.group_id(spec)
        selected = key in reasons['selected']
        result.append(dict(index=i, id=key, scheme=spec['scheme'], target=spec['target'], selected=selected,
                           reasons=reasons['selected'][key] if selected else [reasons['omitted'][key]],
                           executions=sum(dev.groups.executions(name) for name in spec['cases']),
                           declarations=spec['pairs']))
    return result


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('mode', choices=['focus', 'regression', 'impact'])
    ap.add_argument('--base', required=True, help='Compare committed changes since this revision with HEAD')
    ap.add_argument('--regression-ref', help='Commit containing the complete plan before focused work')
    ap.add_argument('--first', action='append', default=[], help='Exact case or file::name, repeat in priority order')
    ap.add_argument('--preview-path', action='append',
                    help='Model changes against the local plan or an explicit --regression-ref. Cannot apply.')
    ap.add_argument('--retry-report', type=Path, action='append', default=[],
                    help='Add failed or blocked invocations from development-summary.json. Grants no historic credit.')
    ap.add_argument('--evidence', type=Path, help='Verified local archive root')
    ap.add_argument('--reuse-groups', action='append', default=[], metavar='SHA/RUN/JOB/1,2,3',
                    help='Propose complete historical invocations by one-based index within a job')
    ap.add_argument('--timings', type=Path, action='append', default=[], help='Prior development-summary.json for costs only')
    ap.add_argument('--app-jobs', type=int, default=1, help='Independent simulator jobs for the grouped App scheme')
    ap.add_argument('--single-mac', action='store_true',
                    help='Bind a short, two-scheme validation to one sequential macOS job')
    ap.add_argument('--apply', action='store_true', help='Replace the clean development plan after review')
    args = ap.parse_args()
    if args.preview_path and (args.apply or args.mode != 'impact' or args.reuse_groups):
        ap.error('Example paths are for local impact previews only')
    if args.retry_report and args.mode != 'impact':
        ap.error('Retry receipts require the grouped impact review')
    dev.inventory.validate_source()

    def revision(ref):
        return dev.git(dev.ROOT, 'rev-parse', '--verify', '--end-of-options', ref + '^{commit}')

    base, head = revision(args.base), revision('HEAD')
    # An uncommitted new test is already in the source inventory. For a
    # non-applicable example, pair it with its reviewed local plan. Still
    # check the expanded digest, and pin real selections to a commit.
    if args.preview_path and not args.regression_ref:
        raw = (dev.ROOT/dev.PLAN).read_bytes()
        ref = 'local-plan-sha256:' + hashlib.sha256(raw).hexdigest()
        full = json.loads(raw)
    else:
        ref = revision(args.regression_ref) if args.regression_ref else head
        full = json.loads(dev.git(dev.ROOT, 'show', ref + ':' + dev.PLAN))
    paths = [p for p in dev.git(dev.ROOT, 'diff', '-z', '--name-only', '--no-renames', base, head, '--').split('\0') if p]
    selectors = args.first.copy()
    if args.retry_report:
        retry = [name for p in args.retry_report for name in impact.retry_cases(json.loads(p.read_bytes()))]
        selectors = ['::'.join(p) for p in resolve(args.first)]
        selectors = list(dict.fromkeys(selectors + retry))
    plan = schedule(full, selectors, focused=args.mode == 'focus')
    review = None
    if args.mode == 'impact':
        changes = args.preview_path or impact.changes(dev.ROOT, base, head)
        review = impact_review(plan, base, head, changes, [list(p) for p in resolve(selectors)])
    if args.single_mac and args.app_jobs != 1:
        ap.error('Single Mac and independent app shards are mutually exclusive')
    if review or args.reuse_groups or args.app_jobs != 1 or args.single_mac:
        if args.mode == 'focus' or (args.reuse_groups and not args.evidence):
            ap.error('Only a regression can use history or shards. History requires --evidence.')
        plan = propose_history(plan, args.evidence, args.reuse_groups, args.timings, args.app_jobs, review=review)
        if args.single_mac:
            plan['schedule']['single_mac'] = True
    summary = dev.selection_summary(plan)
    if args.mode != 'focus':
        summary.pop('selected')
    payload = (json.dumps(plan, indent=2) + '\n').encode()
    report = dict(kind='PLAN_ONLY', base=base, head=head, regression_source=ref,
                  committed_changes=review_inputs(paths), priority=selectors,
                  build_schemes=list(dict.fromkeys(s['scheme'] for s in dev.select(plan))),
                  plan_sha256=hashlib.sha256(payload).hexdigest(), **summary)
    if plan['schema'] == 3:
        report.update(schedule=plan['schedule'], history_verified_for_delivery=False)
    if review:
        report.update(kind='EXAMPLE_ONLY' if args.preview_path else 'PLAN_ONLY', groups=review_rows(plan),
                      independent_targets=dev.inventory.EXCLUDED)
    print(json.dumps(report, indent=2, ensure_ascii=False))
    if args.apply:
        path = dev.ROOT/dev.PLAN
        dev.require(path.is_file() and not path.is_symlink() and
                    not dev.git(dev.ROOT, 'status', '--porcelain', '--', dev.PLAN), 'Plan has pending edits')
        path.write_bytes(payload)


if __name__ == '__main__':
    main()
