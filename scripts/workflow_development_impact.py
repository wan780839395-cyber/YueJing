"""Review whole test groups against a concrete change set, without inventing historical passes."""
from collections import Counter
import hashlib
from pathlib import Path
import re
import subprocess

import task3_test_inventory as inventory
import workflow_native_groups as groups

# Only reviewed, isolated edits get a narrower selection. Unknown, shared storage,
# startup, workflow and project changes retain the version regression.
MENU = 'App/Story/StoryTheaterPluginMenu.swift'
THEATER = {
    'App/Story/StoryTheaterFloatingHub.swift',
    'App/Story/StorySessionTheaterView.swift', 'App/Story/StoryHTMLBlockWebView.swift',
    'App/Story/StoryInlineActionPanels.swift',
    'App/Story/StoryPersistentWebHost.swift', 'App/Story/StoryTavernBrowserRuntime.swift',
    'App/Story/StoryNativePluginSettings.swift', 'App/Story/StoryTheaterMessageTools.swift',
    'Sources/ReaderDomain/StoryFrontendBlocks.swift', 'Sources/ReaderDomain/StoryActionProjection.swift',
    'Sources/ReaderDomain/StoryImageGeneration.swift', 'Sources/ReaderDomain/StoryDirectCinema.swift',
    'Sources/ReaderDomain/StoryMessageState.swift',
    'Sources/ReaderDomain/StoryTextFormatting.swift',
}
READER = {
    'Tests/YueJingHostTests/EPUBReaderHostTests.swift',
    'Tests/YueJingHostTests/EPUBAutoReadHostTests.swift',
    'Tests/YueJingHostTests/EPUBFontLoadingHostTests.swift',
}
PLAYER_PATHS = {'testStoryOrbOpensAuthorMenuWithoutPressingItsButton',
                'testStoryFirstPresetSelectionShowsTheDefaultAndKeepsRevocation',
                'testStoryHTMLChoiceFillsAndReplacesDraftWithoutSending',
                'testStoryMixedPanelsRevealAndInspectSourceWithoutResettingThePage'}
MENU_SUITES = {'StoryPresetPresentationTests', 'StoryTavernHelperImportTests', 'StoryTimelineTests',
               'StoryTavernBrowserTests', 'StoryPluginOriginTests', 'StorySessionDraftTests',
               'StoryPluginContentImportTests', 'InteractionPerformanceTests'}
PLAN = 'scripts/development_scope.json'


def source_path(path):
    return path != PLAN and not path.startswith('docs/') and path not in ('README.md', 'AGENTS.md')


def git_bytes(root, *args):
    return subprocess.check_output(['git', '-C', root, *args])


def tree_digest(root, revision):
    # Exclude the plan itself to avoid a self-referential commit ID. Include file modes.
    entries = git_bytes(root, 'ls-tree', '-rz', '--full-tree', revision).split(b'\0')
    return hashlib.sha256(b''.join(e+b'\0' for e in entries if e and
                                   source_path(e.split(b'\t', 1)[1].decode()))).hexdigest()


def changes(root, base, revision):
    groups.require(re.fullmatch('[0-9a-f]{40}', base), 'Expected a full change baseline')
    git_bytes(root, 'merge-base', '--is-ancestor', base, revision)
    paths = git_bytes(root, 'diff', '--name-only', '--no-renames', '-z', base, revision, '--')
    return sorted(path for path in paths.decode().split('\0') if path and source_path(path))


def check_source(plan, root, revision, *, check_base):
    review = plan.get('schedule', {}).get('impact')
    if review is None:
        return
    groups.require(review['tree'] == tree_digest(root, revision), 'Selection no longer matches checkout')
    # Shallow Actions checkouts have no base. Full offline verification must compare
    # the actual Git diff, even when all the downloaded raw evidence is genuine.
    if check_base:
        groups.require(changes(root, review['base'], revision) == review['paths'],
                       'Recorded change set differs from Git')


def areas(paths, files):
    result = set()
    for path in paths:
        if path == MENU:
            result.add('menu')
        elif path in THEATER or (path.startswith(('Tests/YueJingHostTests/Story', 'Tests/ReaderDomainTests/Story'))
                               and path.removeprefix('Tests/') in files):
            result.add('theater')
        elif path in READER:
            result.add('epub-fixture')
        else:
            result.add('regression')
    return result


def decisions(specs, paths, extra, files=None):
    """Select existing invocation units. A suite is never trimmed to a failed method."""
    files = inventory.FILES if files is None else files
    kinds = areas(paths, files)
    pairs = Counter(p for s in specs for p in s['pairs'])
    registered = Counter((f, name) for f, names in files.items() for name in names.split())
    groups.require(all(v == 1 for v in registered.values()) and all(v == 1 for v in pairs.values())
                   and pairs <= registered, 'Unknown or repeated declarations')
    requested = {tuple(pair) for pair in extra}
    groups.require(len(requested) == len(extra) and requested <= pairs.keys(), 'Missing or repeated additional case')
    groups.require(paths or extra, 'Nothing selected. Supply changed paths or the cases needing revalidation')
    if kinds.intersection(('theater', 'menu')):
        groups.require(PLAYER_PATHS <= {name for _, name in pairs}, 'Missing protected theater interactions')
    reasons = {}
    for s in specs:
        names = {Path(f).stem for f, _ in s['pairs']}
        because = []
        if 'regression' in kinds:
            because.append('Shared or unclassified input, retain the version regression')
        if 'menu' in kinds and (names & MENU_SUITES or any(c in PLAYER_PATHS or c.startswith(
                ('testStoryOrb', 'testStoryPlugin', 'testStoryPreset', 'testStoryHTMLChoice',
                 'testStoryColdLaunch', 'testStoryTwoLongActs')) for c in s['cases'])):
            because.append('Menu, plugin ownership, preset decisions, gestures and return to the same page')
        if 'theater' in kinds and (any(n.startswith('Story') for n in names)
                                   or 'InteractionPerformanceTests' in names or s['kind'] == 'ui'):
            because.append('Story rendering, presets, extension hosts, performance and player flows')
        if 'epub-fixture' in kinds:
            if any('Tests/'+f in paths for f, _ in s['pairs']):
                because.append('Changed EPUB fixture, including continuous recovery')
            if 'EPUBLibraryTests' in names:
                because.append('EPUB preparation and reopened library control')
            if 'Tests/YueJingHostTests/EPUBFontLoadingHostTests.swift' in paths and 'EPUBFontIdentityTests' in names:
                because.append('EPUB font identity and resources')
        if requested.intersection(s['pairs']):
            because.append('Requested or previously unsuccessful invocation')
        if because:
            reasons[groups.selection_digest([s])] = because
    live = {s['scheme'] for s in specs if groups.selection_digest([s]) in reasons}
    # An app-only/logic-only retry still needs one fresh build and a live
    # control from the other scheme for an environment comparison.
    if len(live) == 1:
        controls = set()
        for file, name in requested:
            if Path(file).stem.startswith('Story') or name.startswith(('testStory', 'testV1')):
                controls.update(('StoryTimelineTests', 'StoryTavernBrowserTests'))
            if Path(file).stem.startswith('EPUB'):
                controls.update(('EPUBLibraryTests', 'EPUBReaderHostTests'))
            if Path(file).stem.startswith(('TXT', 'DerivedReading')):
                controls.update(('DerivedReadingIntegrationTests', 'TXTAutoReadingTests'))
        other = next((s for s in specs if s['scheme'] not in live and s['kind'] != 'ui'
                      and any(Path(f).stem in controls for f, _ in s['pairs'])), None)
        groups.require(other, 'Choose an explicit comparison group on the other scheme')
        reasons[groups.selection_digest([other])] = ['Fresh cross-scheme control for this retry']
    groups.require(reasons, 'No matching group')
    omitted = {groups.selection_digest([s]): 'Outside reviewed changes and requested retries'
               for s in specs if groups.selection_digest([s]) not in reasons}
    outside = {file: [name for name in values.split() if (file, name) not in pairs]
               for file, values in files.items()}
    outside = {k:v for k,v in outside.items() if v}
    return dict(selected=reasons, omitted=omitted, outside_regression=outside,
                outside_reason='Not part of the grouped version plan. Review dedicated targets separately.')


def assessed(specs, review, files=None):
    groups.require(type(review) is dict and set(review) == {'base','tree','paths','extra','groups'}
                   and re.fullmatch('[0-9a-f]{40}', review['base'])
                   and re.fullmatch('[0-9a-f]{64}', review['tree'])
                   and isinstance(review['paths'], list) and review['paths'] == sorted(set(review['paths']))
                   and all(isinstance(p, str) and p and source_path(p) for p in review['paths'])
                   and isinstance(review['extra'], list)
                   and all(isinstance(row, list) and len(row) == 2 for row in review['extra']),
                   'Malformed impact review')
    expected = decisions(specs, review['paths'], review['extra'], files)
    groups.require(expected == review['groups'], 'Missing or altered selected and unselected groups')
    return [s for s in specs if groups.selection_digest([s]) in expected['selected']]


def retry_cases(summary):
    """A prior failure may add work only. It can never subtract a case or establish a pass."""
    groups.require(summary.get('qualification') == 'DEVELOPMENT_ONLY' and summary.get('release_qualified') is False,
                   'Expected a development receipt')
    invocations = summary.get('invocations', [])
    failed = {f"group-{row['index']+1:02d}" for row in invocations if row['status'] != 'passed'}
    cases = [r['file']+'::'+r['name'] for r in summary['cases']
             if r['status'] != 'passed' or r.get('evidence') in failed]
    groups.require(cases and all(any(r.get('evidence') == label for r in summary['cases']) for label in failed),
                   'No traceable unsuccessful invocation')
    return cases
