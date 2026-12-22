"""Offline iOS 16 entry regression. No launch, performance measurement or device credit.

Use the pre-signing Release IPA produced by the pinned toolchain. Its retained
Swift symbols let us recognize the specific combination from Build 63. Symbol
lengths help prioritize other bodies for review. They are not stack sizes.
"""
import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import re
import struct
import zipfile

from check_webkit_linkage import arm64_slice, inspect_macho, require
import task3_test_inventory as inventory


CASES = (
    'testStoryColdLaunchFromExploreAndReentry',
    'testStoryHandDeckDoubleTapOpensPortraitWithoutChangingTheaterTheme',
    'testStoryLegacyHandShowsUnclassifiedCardsAndRemembersCommonChoice',
    'testStorySettingsDirectoryPinsALegacyPersonToTheHand',
    'testStoryPluginSettingsSaveOnlyTheFieldPersistedByThePluginAcrossRelaunch',
    'testStoryPluginDraftSurvivesVetoAndAsyncFailureUntilExplicitRetry',
    'testStorySettingsDirectorTasksAndPortraitsAreReachable',
    'testStoryNewOpeningExplainsMissingDirectorAndLinksToItsProfile',
    'testStoryCinemaArtAndTasteCanBeExploredWithoutSaving',
    'testStoryHTMLChoiceFillsAndReplacesDraftWithoutSending',
    'testStoryOrbDragAcrossLeadingEdgeDoesNotNavigate',
    'testStoryRegenerationFollowsManualTailDuringSilenceAndRespectsReading',
    'testStoryRegenerationRestoresCancellationAndFailureThenAcceptsOneBurst',
    'testStoryDeletingOneActKeepsLaterActionsAndRenumbersThem',
    'testStoryContinueKeepsFifthAndDeletingThroughLatestReturnsToFourth',
    'testStoryCachedIllustrationOpensFromProseAndGallery',
    'testStoryDirectCinemaEvidenceAndCorrectionStayWithTheSelectedShot',
    'testV1TheaterStyleEntryIsolatesTwoSessionsAndRestoresExplicitFollow',
    'testFrameReportTracksShelfAndClearsWithDeveloperMode',
)


def swift_symbols(data):
    """Use the same arm64 slice and load-command bounds as the linkage gate."""
    data = arm64_slice(data)
    inspect_macho(data)
    count = struct.unpack_from('<I', data, 16)[0]
    offset = 32
    for _ in range(count):
        command, size = struct.unpack_from('<II', data, offset)
        if command == 2:  # LC_SYMTAB
            start, entries, strings, length = struct.unpack_from('<4I', data, offset + 8)
            for i in range(entries):
                index, kind = struct.unpack_from('<IB', data, start + 16 * i)
                if kind & 0xe0 or kind & 0x0e != 0x0e:  # Keep section-defined names only.
                    continue
                require(index < length, 'Invalid Swift symbol reference')
                end = data.find(b'\x00', strings + index, strings + length)
                require(end >= 0, 'Unterminated Swift symbol')
                name = data[strings + index:end]
                if name.startswith(b'_$s'):
                    yield name
            return
        offset += size
    raise ValueError('No inspectable symbol table')


def review(names):
    bodies, matched, records = {}, set(), 0
    for name in names:
        if name.endswith(b'MD'):
            records += 1
            if all(token in name for token in (b'ScrollView', b'StorySetupWizard', b'StorySessionTheater')):
                matched.add(hashlib.sha256(name).hexdigest())
        # Body and closure symbols with concrete module-qualified view types.
        match = re.match(rb'_\$s7YueJing(\d+)([A-Za-z_]\w*)', name)
        if match and b'V4bodyQrvg' in name:
            owner = match[2][:int(match[1])].decode('ascii')
            bodies[owner] = max(len(name), bodies.get(owner, 0))
    require(records and {'StoryLaunchView', 'StorySessionTheaterView'} <= bodies.keys(),
            'No comparable Swift metadata or missing entry bodies. Review this build manually.')
    return dict(concrete_records=records, known_combined_records=sorted(matched),
                largest_body_symbol_bytes=dict(sorted(bodies.items(), key=lambda row: -row[1])))


def named_world_calls(text):
    """Report direct Swift overloads for review. Mach-O checks cover the actual imports."""
    call = re.compile(r'\.(?:evaluateJavaScript|callAsyncJavaScript)\s*\([^();{}]*?,\s*in\s*:\s*[^,()]+,\s*in\s*:')
    return [text.count('\n', 0, match.start()) + 1 for match in call.finditer(text)]


def inspect_ipa(path):
    with zipfile.ZipFile(path) as archive:
        folder = 'Payload/YueJing.app/'
        require(archive.namelist().count(folder + 'Info.plist') == 1, 'Missing or duplicate product')
        info = plistlib.loads(archive.read(folder + 'Info.plist'))
        require(info['CFBundleExecutable'] == 'YueJing' and archive.namelist().count(folder + 'YueJing') == 1,
                'Missing or duplicate executable')
        binary = archive.read(folder + 'YueJing')
    return dict(version=info['CFBundleShortVersionString'], build=info['CFBundleVersion'],
                webkit_linkage=inspect_macho(binary),
                executable_sha256=hashlib.sha256(binary).hexdigest(), **review(swift_symbols(binary)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--ipa', type=Path)
    parser.add_argument('--baseline', type=Path)
    parser.add_argument('--output', type=Path, help='Local review report including all recognized body names')
    args = parser.parse_args()
    if args.baseline and not args.ipa:
        parser.error('--baseline requires --ipa')
    declared = inventory.validate_source()['cases']['YueJingUITests']
    require(all(declared.count(case) == 1 for case in CASES), 'Missing entry, theater interaction or frame-report UI test')
    report = dict(scope='STATIC_ONLY', declared_ui=CASES, native_executions=0, device_fps=None)
    app = Path(__file__).resolve().parents[1] / 'App'
    suspect = {file.relative_to(app).as_posix(): lines for file in sorted(app.rglob('*.swift'))
               if (lines := named_world_calls(file.read_text(encoding='utf-8')))}
    report['review_named_world_overloads'] = suspect
    if suspect:
        print('Review Swift WebKit overlay calls before building:', suspect)
    prose_file = app / 'Story' / 'StoryHTMLBlockWebView.swift'
    prose_text = prose_file.read_text(encoding='utf-8')
    prose_match = re.search(r'private func proseBlock\([^)]*\)\s*->\s*some View\s*\{.*?\n    \}', prose_text, re.S)
    require(prose_match is not None, 'Missing StoryFormattedProseView.proseBlock')
    require('LazyVStack' not in prose_match.group(0),
            'Nested LazyVStack in StoryFormattedProseView.proseBlock causes iOS 16.6 blank voids')
    theater_file = app / 'Story' / 'StorySessionTheaterView.swift'
    theater_text = theater_file.read_text(encoding='utf-8')
    section_match = re.search(r'struct StoryTheaterTurnsSectionView<.*?\n\}\n', theater_text, re.S)
    require(section_match is not None, 'Missing StoryTheaterTurnsSectionView')
    require('LazyVStack(' not in section_match.group(0),
            'LazyVStack inside StoryTheaterTurnsSectionView triggers iOS 16.6 HostingScrollView backward jumps')
    if args.ipa:
        current = inspect_ipa(args.ipa)
        require(current['webkit_linkage']['passed'], 'Device executable requires the Swift WebKit overlay')
        report['device_binary'] = current
        if args.baseline:
            before = inspect_ipa(args.baseline)
            report['baseline'] = before
            old = before['largest_body_symbol_bytes']
            new = current['largest_body_symbol_bytes']
            report['review_growth_or_new'] = sorted(
                (name for name in new if new[name] > old.get(name, 0)), key=new.get, reverse=True)
    if args.output:
        args.output.write_text(json.dumps(report, indent=2) + '\n', encoding='utf8')
    print('Static only. Declared:', ', '.join(CASES))
    if args.ipa:
        hits = current['known_combined_records']
        print('Build', current['build'], 'combined wizard and theater metadata:', len(hits))
        print('Review larger body symbols:', list(current['largest_body_symbol_bytes'].items())[:10])
        require(not hits, 'Build 63 combined layout signature present. Inspect the launch destinations.')


if __name__ == '__main__':
    main()
