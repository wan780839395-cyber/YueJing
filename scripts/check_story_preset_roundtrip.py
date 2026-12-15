"""Offline SQL/fixture/wiring checks only. Runs only the built-in fixed JS RegExp factory on synthetic inputs."""

from base64 import b64encode
import json
from pathlib import Path
import re
import sqlite3
import subprocess
import unittest

from check_story_preset_storage import A, B, DOMAIN, GET, LIST, SAVE, SOURCE, V12


ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / 'App' / 'Story'
TESTS = ROOT / 'Tests' / 'ReaderDomainTests'
UPDATE = re.search(r'db\.execute\(sql: "(UPDATE storyPresetVersions SET name=[^"]+)"', SOURCE)[1]
REPAIR = re.search(r'db\.execute\(sql: "(UPDATE storyPresetVersions SET snapshot=[^"]+)"', SOURCE)[1]
FIXTURES = re.findall(r'#"""(.*?)"""#', (TESTS / 'StoryPresetRoundTripTests.swift').read_text(encoding='utf8'), re.S)
TEMPLATE_SOURCE = (TESTS / 'StoryPresetTemplateTests.swift').read_text(encoding='utf8')


def template_fixture(test=None):
    # Bind each assertion to the Swift scenario that owns its input.
    section = TEMPLATE_SOURCE.split(f'@Test func {test}(', 1)[1] if test else TEMPLATE_SOURCE
    raw, = re.findall(r'#"""(.*?)"""#', section.partition('@Test')[0], re.S)
    return json.loads(raw)


class PresetRoundTripOffline(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(':memory:')
        self.addCleanup(self.db.close)
        self.db.executescript('PRAGMA foreign_keys=ON; CREATE TABLE storySessions(id TEXT PRIMARY KEY);')
        self.db.executescript(V12)

    def fetch(self, key):
        return self.db.execute(GET, (key,)).fetchone()[0]

    def test_v12_update_blob_duplicate_import_and_reopen(self):
        # Snapshot bytes are opaque to the SQL. Codable's exact layout runs in the Swift test.
        archive = b64encode(FIXTURES[0].encode()).decode('ascii')
        changed = json.dumps(dict(sourceDocument=archive, selectedOrderIndex=0, entries=[dict(enabled=False)])).encode()
        with self.db:
            self.db.execute(SAVE, (A, 'original', 0, b'old', 1))
            self.db.execute(SAVE, (B, 'other', 1, b'other', 2))
            self.assertEqual(self.db.execute(UPDATE, ('edited', 1, changed, A)).rowcount, 1)
            self.db.execute(SAVE, (A, 'duplicate', 0, b'changed by reimport', 3))
        reopened = sqlite3.connect(':memory:')
        self.addCleanup(reopened.close)
        self.db.backup(reopened)
        self.assertEqual(reopened.execute(GET, (A,)).fetchone(), (changed,))
        self.assertEqual(reopened.execute(GET, (B,)).fetchone(), (b'other',))
        self.assertEqual(reopened.execute(LIST).fetchall(), [(B, 'other', 1), (A, 'edited', 1)])

    def test_mirror_repair_only_replaces_the_snapshot_that_was_inspected(self):
        with self.db:
            self.db.execute(SAVE, (A, 'original', 1, b'old copy', 1))
            self.db.execute(SAVE, (B, 'other', 1, b'old copy', 2))
            self.assertEqual(self.db.execute(REPAIR, (b'clean', A, b'old copy')).rowcount, 1)
            self.assertEqual(self.fetch(A), b'clean')
            self.assertEqual(self.fetch(B), b'old copy')
            self.assertEqual(self.db.execute(UPDATE, ('edited', 0, b'new edit', A)).rowcount, 1)
            self.assertEqual(self.db.execute(REPAIR, (b'late copy', A, b'clean')).rowcount, 0)
            self.assertEqual(self.fetch(A), b'new edit')
            self.assertEqual(self.db.execute(LIST).fetchall(), [(B, 'other', 1), (A, 'edited', 0)])

    def test_v12_rollback_and_missing_record(self):
        with self.db:
            self.db.execute(SAVE, (A, 'old', 1, b'old', 1))
        with self.assertRaises(sqlite3.IntegrityError), self.db:
            self.db.execute(UPDATE, ('first', 0, b'first change', A))
            self.db.execute(UPDATE, ('fail', 1, None, A))
        self.assertEqual(self.fetch(A), b'old')
        self.assertEqual(self.db.execute(UPDATE, ('absent', 1, b'missing', B)).rowcount, 0)

    def test_synthetic_swift_json_fixtures(self):
        values = [json.loads(value) for value in FIXTURES]
        self.assertTrue(any(len(item.get('prompt_order', [])) > 1 for item in values))
        self.assertTrue(any(item.get('opaque', {}).get('integer', 0) > 2**64 for item in values))
        self.assertTrue(any('ToolBindings' in item.get('extensions', {}).get('SPreset', {}) for item in values))
        self.assertTrue(any('token_budget' in item for item in values))
        self.assertTrue(any('regex_scripts' in item.get('extensions', {}) for item in values))

    def test_generation_and_rehearsal_sources(self):
        generation = (DOMAIN / 'StoryGeneration.swift').read_text(encoding='utf8')
        for usage in ['worldBook.references(', 'hits.outlets', 'hits.evidence', 'resolvedTemplate(for:',
                      'StoryPresetSlot.tavernMessages(']:
            self.assertIn(usage, generation)
        preview = (DOMAIN / 'StoryWorldBookPreview.swift').read_text(encoding='utf8')
        self.assertIn('book.references(', preview)
        self.assertIn('storyTavernConfiguration(for:', preview)
        self.assertIn('presetEntries: triggered', generation)
        self.assertIn('presetEntries: presetEntries', preview)
        scan = (DOMAIN / 'StoryWorldBookScan.swift').read_text(encoding='utf8')
        self.assertLess(scan.index('context?.disabledByPreset(entry)'), scan.index('let levels ='))
        self.assertIn('result.evidence[$0].reason != .disabled', scan)
        workshop = (APP / 'StoryPresetWorkshopView.swift').read_text(encoding='utf8')
        self.assertIn('StoryPresetOrderEditor(', workshop)
        self.assertIn('StoryPresetRegexInspector(', workshop)
        world = (APP / 'StoryWorldBookManagerSheet.swift').read_text(encoding='utf8')
        self.assertIn('StoryWorldBookTriggerForm(', world)
        self.assertIn('StoryWorldBookScanPanel(', world)
        self.assertIn('captureOrigins: true', preview)
        theater = (APP / 'StorySessionTheaterView.swift').read_text(encoding='utf8')
        self.assertIn('StoryRegexTraceView(', theater)
        self.assertIn('nativeDisplayRegex.addingDisplayRules(for: effectiveSession', theater)
        routing = (DOMAIN / 'StoryRegexSpeakerRules.swift').read_text(encoding='utf8')
        self.assertIn('addingPresetRules(preset, macros: macros).addingSpeakerRules(for: session, macros: macros)', routing)
        self.assertIn('shared.addingPresetRules(card.regexRules, macros: values, origin: .card)', routing)

    def test_embedded_regex_factory_utf16_spans(self):
        swift = (DOMAIN / 'StoryRegexPipeline.swift').read_text(encoding='utf8')
        literal = re.search(r'static let factorySource = """(.*?)"""', swift, re.S)[1]
        factory = literal.strip().replace('\\\\', '\\')
        checks = r"""
const assert = require("node:assert/strict");
const compile = FACTORY;
assert.equal(compile("[", "g"), null);
const replace = compile("(a)", "g");
assert.deepEqual(replace("🌙a a", null), [2, 1]);
assert.deepEqual(replace("🌙a a", "$1$1", [], true), ["🌙aa aa", [[2, 1, 2, 2], [4, 1, 5, 2]]]);
assert.deepEqual(replace("a月a", "", [], true), ["月", [[0, 1, 0, 0], [2, 1, 1, 0]]]);
assert.deepEqual(compile("(?=月)", "g")("月", "🌙", [], true), ["🌙月", [[0, 0, 0, 2]]]);
const named = compile("(?<word>red)", "gi");
for (const tpl of ["[$<word>]", "$$", "$1", "$&-$1", "$12", "$0", "$01"]) {
    const text = "red red and RED";
    const [changed, spans] = named(text, tpl, [], true);
    assert.equal(changed, named(text, tpl, []));
    let rebuilt = text;
    for (const [at, n, to, m] of spans.reverse()) {
        rebuilt = rebuilt.slice(0, at) + changed.slice(to, to + m) + rebuilt.slice(at + n);
    }
    assert.equal(rebuilt, changed);
}
assert.deepEqual(named("red", "[$<word>]", ["re"], true), ["[d]", [[0, 3, 0, 3]]]);
assert.deepEqual(replace("🌙a a", null), [2, 1]);
"""
        subprocess.run(['node', '--input-type=commonjs', '-'], input=checks.replace('FACTORY', factory),
                       encoding='utf8', check=True)

    def test_full_script_capture_rules_leave_embedded_dollars_and_data_literal(self):
        swift = (DOMAIN / 'StoryRegexPipeline.swift').read_text(encoding='utf8')
        factory = re.search(r'static let factorySource = """(.*?)"""', swift, re.S)[1].strip().replace('\\\\', '\\')
        checks = r"""
const assert = require("node:assert/strict");
const compile = FACTORY;
const run = compile("(?<word>he)(llo)?", "gi", [["{{user}}", "$1{{match}}"]]);
const quotation = "$'|$&|$$|$" + String.fromCharCode(96);
const tpl = quotation + "|{{MaTch}}:$0:$01:$2:$3:$12:$<word>:$<absent>:{{user}}:{{untouched}}";
const source = "🌙Hello world HE!";
const first = quotation + "|Hllo:Hllo:H:llo:::H::$1{{match}}:{{untouched}}";
const second = quotation + "|HE:HE:HE::::HE::$1{{match}}:{{untouched}}";
const output = "🌙" + first + " world " + second + "!";
assert.equal(run(source, tpl, ["e"]), output);
assert.deepEqual(run(source, tpl, ["e"], true),
    [output, [[2, 5, 2, first.length], [14, 2, 9 + first.length, second.length]]]);
assert.equal(compile("(.*)", "", [])("{{user}}$1", "$1", []), "{{user}}$1");
assert.equal(compile("^", "g", [])("", "do not append", []), "");
assert.equal(compile("^", "g", [])("", null), null);
assert.deepEqual(compile("^", "g", [])("", "do not append", [], true), ["", []]);
assert.equal(compile("(x)", "g")("x!", "$'", []), "!!");
"""
        subprocess.run(['node', '--input-type=commonjs', '-'], input=checks.replace('FACTORY', factory),
                       encoding='utf8', check=True)

    def test_preset_request_processor_projection_and_wire_cleanup(self):
        generation = (DOMAIN / 'StoryGeneration.swift').read_text(encoding='utf8')
        self.assertIn('browserRequired: tavern.requiresBrowserProcessing', generation)
        self.assertIn('entry.resolvedTemplate(for: session, markup: markup)', generation)
        self.assertLess(generation.index('markup.moveCurrentAction('), generation.index('try appendTemplate(prefill'))
        self.assertIn('pickChatID: session.id', generation)
        projection = (DOMAIN / 'StoryPresetMarkup.swift').read_text(encoding='utf8')
        self.assertIn('["FinalRequestProcessing"]', projection)
        self.assertIn('sources.contains(.currentInput)', projection)
        self.assertIn('row["role"] as? String == "system"', projection)
        host = (APP / 'StoryPersistentWebHost.swift').read_text(encoding='utf8')
        self.assertIn('.sanitizeBrowserWireBody(', host)

    def test_raw_archive_is_not_a_host_input(self):
        for path in [DOMAIN / 'StoryGeneration.swift', APP / 'StoryPersistentWebHost.swift',
                     APP / 'StoryGameplayEnhancementSheets.swift']:
            self.assertNotIn('.sourceDocument', path.read_text(encoding='utf8'))
        host = (APP / 'StoryPersistentWebHost.swift').read_text(encoding='utf8')
        for member in ['.helperScriptJSON', '.toolBindingsJSON', '.spresetJSON', '.helperVariablesJSON']:
            self.assertIn(member, host)
        self.assertIn('task.isDue(after:', host)
        self.assertIn('task.isDue(after:', (DOMAIN / 'LibraryStore.swift').read_text(encoding='utf8'))

    def test_synthetic_slot_and_conflict_fixtures(self):
        settings = template_fixture()
        mirror = template_fixture('regexMirrorsChooseOneVersionAndPreserveBothExports')
        edit = template_fixture('completeRegexScriptsUseBareJSFirstMatchAndExplicitEditScope')
        prompts = {row['identifier']: row for row in settings['prompts']}
        order = settings['prompt_order'][0]['order']
        self.assertTrue(order[0]['enabled'])
        self.assertFalse(prompts[order[0]['identifier']]['enabled'])
        self.assertTrue(settings['continue_prefill'])
        self.assertIn('{{lastChatMessage}}', settings['continue_nudge_prompt'])
        self.assertIn('{0}', settings['wi_format'])
        ext = mirror['extensions']
        primary = {row['id']: row for row in ext['regex_scripts']}
        binding = {row['id']: row for row in ext['SPreset']['RegexBinding']['regexes']}
        self.assertEqual(primary.keys() & binding.keys(), {'A'})
        self.assertNotEqual(primary['A']['disabled'], binding['A']['disabled'])
        self.assertEqual({row['runOnEdit'] for row in edit['extensions']['regex_scripts']}, {True, False})

    def test_depth_and_empty_placement_inputs_are_distinct(self):
        depth = template_fixture('prefillReservesReplyBeforeDepthAndGroupsOnlyMatchingPresetEntries')
        absolute = [p for p in depth['prompts'] if p.get('injection_position') == 1]
        self.assertEqual({p['injection_depth'] for p in absolute}, {0, 1})
        self.assertEqual({p['role'] for p in absolute}, {'assistant', 'user', 'system'})
        self.assertEqual([p['content'] for p in absolute if p.get('injection_trigger') == ['continue']], ['S2'])
        source = template_fixture('explicitlyEmptyRegexPlacementSurvivesPermissionReloadAndCardExport')
        rules = {r['id']: r for r in source['extensions']['regex_scripts']}
        self.assertNotIn('placement', rules['legacy'])
        self.assertEqual(rules['empty']['placement'], [])
        self.assertEqual(rules['write']['placement'], [])
        self.assertEqual(rules['active']['placement'], [1])

    def test_slot_and_visible_depth_integration_sources(self):
        generation = (DOMAIN / 'StoryGeneration.swift').read_text(encoding='utf8')
        for usage in ['.openingPrompt(isGroup:', '.groupNudgePrompt', '.impersonationPrompt',
                      '.assistantImpersonation', '.formatWorldRows(rows)', '.continuePrefill',
                      'format: preset.chatFormat, expand:']:
            self.assertIn(usage, generation)
        scene = (DOMAIN / 'StorySceneBrief.swift').read_text(encoding='utf8')
        self.assertIn('visibleMessageDepths(in: turns, includingInput: !action.isEmpty)', scene)
        self.assertEqual(scene.count('visibleMessageDepth: depths.opening'), 2)
        self.assertIn('regex.apply(.source, to: expandedOpening', scene)
        self.assertIn('regex.apply(.promptHistory, to: sourcedOpening', scene)
        history = scene.split('for (offset, turn) in turns.enumerated()', 1)[1].split('var actionSlot', 1)[0]
        self.assertNotIn('.source,', history)
        for side, source in [('action', 'action'), ('narration', 'promptSource')]:
            self.assertEqual(history.count('visibleMessageDepth: depths[turn.sequence].' + side), 1)
            self.assertIn(f'regex.apply(.promptHistory, to: {source}, placement: .{side}, depth: depth, '
                          f'visibleMessageDepth: depths[turn.sequence].{side})', history)
        # A direct-image annotation belongs to this device. Keep imported tags, original saved text,
        # and pure Tavern history intact. Apply the history regex once to the corresponding side.
        self.assertIn('let promptSource = session.isPureTavern ? narration : StoryInlineImageGuidance.historyText(narration)', history)
        self.assertIn('rows.append(.init(.recentNarration, narration,', history)
        self.assertEqual(history.count('regex.apply(.promptHistory,'), 2)
        cleaner = scene.split('static func historyText(', 1)[1].split('static func shouldInject(', 1)[0]
        self.assertIn('directTag(for: passage)', cleaner)
        self.assertIn('hasSuffix(passage)', cleaner)
        theater = (APP / 'StorySessionTheaterView.swift').read_text(encoding='utf8')
        self.assertIn('.editedSource(', theater)
        self.assertIn('visibleMessageDepth:', theater)
        order = (APP / 'StoryPresetOrderEditor.swift').read_text(encoding='utf8')
        self.assertIn('.chooseStoryPresetRegexBinding(', order)

    def test_display_action_uses_the_player_message_depth(self):
        pipeline = (DOMAIN / 'StoryRegexPipeline.swift').read_text(encoding='utf8')
        action = pipeline.split('public func displayAction(', 1)[1].split('public func sourceText', 1)[0]
        self.assertIn('apply(.display, to: text, placement: .action', action)
        theater = (APP / 'StorySessionTheaterView.swift').read_text(encoding='utf8')
        row = theater.split('private func turnRow(', 1)[1].split('if fateDiceShowBadge', 1)[0]
        self.assertIn('messageDepth: messageDepth?.narration', row)
        self.assertIn('playerText: turn.isSystem ? nil : turn.userText', row)
        self.assertIn('playerDepth: messageDepth?.action', row)
        self.assertIn('let displayedPlayerText = replacing ? playerText.map', row)
        self.assertIn('authorRegex.displayAction($0, depth: depth, visibleMessageDepth: messageDepth?.action)', row)
        self.assertIn('} : cached?.displayedPlayerText', row)
        self.assertIn('let displayed = displayedPlayerText ?? userText', row)
        cache = theater.split('final class StoryTurnRenderCache {', 1)[1].split('func clear()', 1)[0]
        self.assertIn('playerText: playerText,', cache)
        self.assertIn('let usesDepth = pipeline.hasDisplayDepthFilter', cache)
        self.assertIn('playerDepth: usesDepth ? playerDepth : nil', cache)
        self.assertIn('pipeline.displayAction($0, depth: depth, visibleMessageDepth: playerDepth)', cache)
        self.assertIn('playerDepth: depths?[turn.sequence].action', theater)
        self.assertIn('playerActionBlock(text: displayed, subtitle: byline)', row)
        self.assertIn('else if turn.assistantText == nil', row)
        self.assertIn('State(initialValue: turn.action)', theater)

    def test_stored_author_drives_display_history_voice_and_visible_export(self):
        theater = (APP / 'StorySessionTheaterView.swift').read_text(encoding='utf8')
        self.assertIn('StoryRegexTraceView(turn: turn, pipeline: displayRegexPipeline.forHistory(turn)', theater)
        self.assertIn('source: turn.narration, pipeline: authorRegex', theater)
        self.assertIn('displayRegexPipeline.foldedPlayerText(turn,', theater)
        self.assertNotIn('Text(turn.action)', theater)
        self.assertIn('pipeline: displayRegexPipeline.forHistory(lastTurn)', theater)
        self.assertIn('pipeline: pipeline.forHistory(turn)', theater)
        self.assertIn('speakerID: pipeline.historicalSpeakerID', theater)
        edit = theater.split('private func saveEditedTurn(', 1)[1].split('private func refreshAfterHistoryChange(', 1)[0]
        self.assertIn('let authorRegex = displayRegexPipeline.forHistory(turn)', edit)
        self.assertEqual(edit.count('authorRegex.editedSource('), 1)
        self.assertLess(edit.index('!text.utf8.elementsEqual(original.utf8)'), edit.index('authorRegex.editedSource('))
        self.assertIn('action: changedAction, narration: changedReply, expected: turn', edit)
        scene = (DOMAIN / 'StorySceneBrief.swift').read_text(encoding='utf8')
        self.assertIn('let regex = activeRegex.forHistory(turn)', scene)
        self.assertIn('let regex = activeRegex.forOpening', scene)
        vector = (DOMAIN / 'StoryVectorMemory.swift').read_text(encoding='utf8')
        self.assertIn('let regex = regex.forHistory(turn)', vector)
        self.assertIn('remote ? remoteProse(turn)', vector)
        chat = (DOMAIN / 'StoryChatJSONL.swift').read_text(encoding='utf8')
        archive, visible = chat.split('private static func dialogue(', 1)
        self.assertNotIn('display.forHistory(', archive)
        self.assertIn('let display = display.forHistory(turn)', visible)
        speech = (APP / 'StorySpeechQueueSheet.swift').read_text(encoding='utf8')
        self.assertIn('let author = pipeline.forHistory(turn)', speech)
        self.assertIn('author.displayAction(action, depth: depth, visibleMessageDepth: depths?[turn.sequence].action)', speech)
        self.assertIn('reply(narration, pipeline: author', speech)
        routing = (DOMAIN / 'StoryRegexSpeakerRules.swift').read_text(encoding='utf8')
        resolve = routing.split('func resolve(', 1)[1]
        self.assertLess(resolve.index('if let id = turn.speakerID'), resolve.index('let id = aliases['))
        self.assertIn('guard !turn.isHearingProjection', resolve)
        self.assertIn('names.compactMapValues { $0.count == 1 ? $0.first : nil }', routing)

    def test_variable_writers_refresh_display_with_latest_snapshots_only(self):
        theater = (APP / 'StorySessionTheaterView.swift').read_text(encoding='utf8')
        self.assertEqual(theater.count('branchVariables = snapshot.values'), 1)
        self.assertNotIn('branchVariables = merged', theater)
        self.assertNotIn('branchVariables = review.local', theater)
        refresh = theater.split('private func refreshDisplayVariables(', 1)[1].split('private func rebuildDisplayRegex()', 1)[0]
        read = refresh.index('await service.store.exportStoryVariables(')
        self.assertLess(refresh.index('displayVariablesTask?.cancel()'), read)
        self.assertLess(refresh.index('displayVariablesReadID == readID', read), refresh.index('branchVariables = snapshot.values'))
        self.assertLess(refresh.index('session.id == id', read), refresh.index('rebuildDisplayRegex()'))
        self.assertIn('nativeDisplayRegex.addingDisplayRules(for: effectiveSession', theater)
        self.assertIn('globalVariables: StoryGlobalVariablesStore.load()', theater)
        self.assertIn('StoryGlobalVariablesStore.didChangeNotification', theater)
        self.assertIn('event.object as? UUID, id == session.id', theater)
        routing = (DOMAIN / 'StoryRegexSpeakerRules.swift').read_text(encoding='utf8')
        self.assertIn('globalVariables: globalVariables, persona: session.personaText', routing)
        global_store = (DOMAIN / 'StoryGlobalVariablesStore.swift').read_text(encoding='utf8')
        self.assertEqual(global_store.count('NotificationCenter.default.post(name: didChangeNotification, object: nil)'), 1)
        self.assertIn('if outcome.1 { notify(defaults) }', global_store)
        service = (DOMAIN / 'LibraryService.swift').read_text(encoding='utf8')
        self.assertEqual(service.count('StoryVariableSnapshot.didReplaceNotification, object:'), 2)

    def test_full_message_panel_chain_production_js_offsets(self):
        swift = (DOMAIN / 'StoryRegexPipeline.swift').read_text(encoding='utf8')
        factory = re.search(r'static let factorySource = """(.*?)"""', swift, re.S)[1].strip().replace('\\\\', '\\')
        checks = r"""
const assert = require('node:assert/strict');
const make = FACTORY;
const original = "lead<think_nya~>clue<!-- </think> -->\n<game>scene</game>";
const fence = String.fromCharCode(96).repeat(3);
const panel = fence + "html\n<html><body>clue</body></html>\n" + fence;
const rules = [
    ["^lead", "🌙", [[0, 4, 0, 2]]],
    ["<think_nya~>(?<part>[\\s\\S]*?)<!-- </think> -->", "plan:$<part>",
     [[2, original.indexOf("\n") - 4, 2, 9]]],
    ["plan:(\\w+)(?=\\n<game>)", panel.replace("clue", "$1"), [[2, 9, 2, panel.length]]],
    ["clue", "answer", [[2 + panel.indexOf("clue"), 4, 2 + panel.indexOf("clue"), 6]]],
    ["scene", "<div>other</div>", [[2 + panel.length + 2 + 7, 5, 2 + panel.length + 2 + 7, 16]]]
];
let text = original;
for (const [pattern, template, spans] of rules) {
    const run = make(pattern, "g", []);
    const [next, offsets] = run(text, template, [], true);
    assert.deepEqual(offsets, spans);
    assert.equal(next, run(text, template, []));
    text = next;
}
assert.equal(text, "🌙" + panel.replace("clue", "answer") + "\n<game><div>other</div></game>");
assert.equal(make("plan:(\\w+)(?=\\n<game>)", "g", [])("plan:clue", panel, []), "plan:clue");
"""
        subprocess.run(['node', '--input-type=commonjs', '-'], input=checks.replace('FACTORY', factory),
                       text=True, encoding='utf8', check=True)

    def test_thought_panels_require_expansion_and_honor_chat_settings(self):
        theater = (APP / 'StorySessionTheaterView.swift').read_text(encoding='utf8')
        self.assertEqual(theater.count('presetPanel: StoryPresetThoughtPanel('), 2)
        self.assertIn('interactive: prefs.bridge && !effectiveSession.heardTurn(turn).isHearingProjection', theater)
        self.assertIn('StoryTurnSpeechButton(turn: turn, session: effectiveSession, text: proseNarration)', theater)
        host = (APP / 'StoryHTMLBlockWebView.swift').read_text(encoding='utf8').split('struct StoryThinkingChainCard:', 1)[1]
        self.assertIn('if let presetPanel { presetPanel }', host.split('if isExpanded {', 1)[1])
        view = (APP / 'StoryPresetThoughtPanel.swift').read_text(encoding='utf8')
        self.assertIn('guard enabled, pipeline.hasDisplayPanelTemplates', view)
        self.assertIn('StoryFrontendBlockParser.shouldRender(', view)
        self.assertIn('StoryHTMLBlockWebView(', view.split('if expanded {', 1)[1])
        self.assertIn('latestFloor: interactiveBridgeEnabled ? sequence : 0', view)
        self.assertNotIn('StoryActionSuggestions.', view)
        spans = (DOMAIN / 'StoryRegexThoughtPanels.swift').read_text(encoding='utf8')
        self.assertIn('rule.changes(from: before, to: after)', spans)
        self.assertIn('source.contains(.prose)', spans)
        self.assertIn('rule.providesHTML ? .panel : .thought', spans)


if __name__ == '__main__':
    unittest.main(verbosity=2)
