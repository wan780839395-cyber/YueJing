"""Schedule whole native groups. History entries reserve work for a separate evidence audit.

Scheduling never proves a past pass. Version 3 retains an independently expandable
version 2 plan and an exact assignment for every group, including UI launches.
"""
from collections import Counter
import re

import workflow_native_groups as groups
import workflow_development_impact as impact


def require(ok, message):
    if not ok:
        raise ValueError(message)


def baseline(plan):
    """Do not carry historical proposals or shards into another selection."""
    if plan.get('schema') != 3:
        return plan
    require('schedule' in plan and plan.get('scheme_partitions') == ['ReaderDomain', 'YueJingUI'],
            'Missing grouped schedule or schemes')
    return dict({k: v for k, v in plan.items() if k != 'schedule'}, schema=2)


def scheme(partition):
    match = re.fullmatch(r'(ReaderDomain|YueJingUI)(?:-[1-9][0-9]*)?', partition)
    require(match, 'Unknown development job')
    return match[1]


def group_id(spec):
    # Includes ordered paths, names, scheme, target and parameter matrix.
    return groups.selection_digest([spec])


def single_mac(plan):
    return plan.get('schema') == 3 and plan['schedule'].get('single_mac') is True


def scoped(plan, specs, reviewed_files=None):
    if plan.get('schema') == 3 and 'impact' in plan['schedule']:
        return impact.assessed(specs, plan['schedule']['impact'], reviewed_files)
    return specs


def assignment(plan, specs, reviewed_files=None):
    schedule = plan['schedule']
    require(type(schedule) is dict and set(schedule) - {'single_mac', 'impact'} == {'history', 'jobs'}
            and type(schedule['history']) is list and type(schedule['jobs']) is dict,
            'Malformed development schedule')
    if 'single_mac' in schedule:
        require(single_mac(plan) and set(schedule['jobs']) == {'ReaderDomain', 'YueJingUI'},
                'A single Mac requires exactly the two unsharded schemes')
    selected = scoped(plan, specs, reviewed_files)
    ids = {group_id(spec): spec for spec in selected}
    require(len(ids) == len(selected), 'Ambiguous native groups')
    used = Counter()
    origins = set()
    for row in schedule['history']:
        require(type(row) is dict and set(row) == {
            'source', 'run_id', 'partition', 'artifact_sha256', 'evidence_sha256', 'groups'
        }, 'Unknown source receipt fields')
        require(re.fullmatch('[0-9a-f]{40}', row['source']) and re.fullmatch('[1-9][0-9]*', row['run_id'])
                and all(re.fullmatch('[0-9a-f]{64}', row[k]) for k in ('artifact_sha256', 'evidence_sha256')),
                'Unbound source receipt')
        origin = (row['source'], row['run_id'], row['partition'])
        require(origin not in origins and type(row['groups']) is dict and row['groups'],
                'Duplicate or empty history source')
        origins.add(origin)
        for index, digest in row['groups'].items():
            require(re.fullmatch('[1-9][0-9]*', index) and digest in ids
                    and ids[digest]['scheme'] == scheme(row['partition']), 'Unknown source group')
            used[digest] += 1

    jobs = {}
    for name, numbers in schedule['jobs'].items():
        target = scheme(name)
        require(type(numbers) is list and numbers and
                all(type(i) is int and 1 <= i <= len(specs) for i in numbers), 'Empty or invalid job')
        jobs[name] = [specs[i-1] for i in numbers]
        require(all(s['scheme'] == target for s in jobs[name]), 'Job mixes build schemes')
        used.update(group_id(s) for s in jobs[name])
    require({scheme(job) for job in jobs} == set(plan['scheme_partitions']),
            'Each scheme needs a fresh build and a live test for environment comparison')
    require(used == Counter(ids.keys()), 'Duplicate, omitted or overlapping native groups')
    if 'impact' in schedule:
        live = {pair for job in jobs.values() for spec in job for pair in spec['pairs']}
        require(all(tuple(p) in live for p in schedule['impact']['extra']), 'Required rerun cannot use history')
    return {k: jobs[k] for k in plan['scheme_partitions']} if single_mac(plan) else jobs


def distribute(plan, history, weights, lanes, *, review=None):
    """Balance independent groups by measured elapsed cost. Preserve order within a job."""
    plan = baseline(plan)
    require(plan.get('schema') == 2, 'Requires a grouped regression')
    specs = groups.select(plan)
    reserved = {digest for row in history for digest in row['groups'].values()}
    if review is not None:
        impact.assessed(specs, review)
        reserved.update(review['groups']['omitted'])
    jobs = {}
    for name in plan['scheme_partitions']:
        work = [(i, group_id(s)) for i, s in enumerate(specs, 1)
                if s['scheme'] == name and group_id(s) not in reserved]
        count = lanes.get(name, 1)
        require(type(count) is int and 1 <= count <= len(work), 'Invalid number of jobs')
        totals = [0.0] * count
        slots = [[] for _ in totals]
        for index, digest in sorted(work, key=lambda item: -weights.get(item[1], 1)):
            lane = min(range(count), key=lambda i: (totals[i], i))
            slots[lane].append(index)
            totals[lane] += weights.get(digest, 1)
        for i, slot in enumerate(slots, 1):
            jobs[name if i == 1 else f'{name}-{i}'] = sorted(slot)
    scheduled = dict(plan, schema=3, schedule=dict(history=history, jobs=jobs))
    if review is not None:
        scheduled['schedule']['impact'] = review
    assignment(scheduled, specs)
    return scheduled
