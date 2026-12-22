"""Print structural counts for explicitly supplied preset files only.

There is no default directory scan. No imports from a preset, script execution,
network, URL display, writes, or reproduction of prompt text. The Swift
importer and actual plugin host must be verified separately.
"""
import argparse
import base64
import gzip
import re
import zlib
import json
from pathlib import Path
import sys
import unittest


def objects(raw):
    return [x for x in raw if isinstance(x, dict)] if isinstance(raw, list) else []


def fields(raw):
    return raw if isinstance(raw, dict) else {}


def nonempty(raw):
    return isinstance(raw, str) and bool(raw.strip())


def scripts(raw):
    for item in objects(raw):
        if nonempty(item.get('content')):
            yield item
        yield from scripts(item.get('scripts'))
        yield from scripts(item.get('children'))


def entries(group, prompts):
    order = objects(group.get('order'))
    enabled, missing = [], 0
    for slot in order:
        prompt = prompts.get(slot.get('identifier'))
        if prompt is None:
            missing += 1
        elif slot.get('enabled', prompt.get('enabled', True)):
            enabled.append(prompt)
    return {
        'global': str(group.get('character_id')) == '100001',
        'rows': len(order),
        'missing': missing,
        'enabled': len(enabled),
        'with_text': sum(nonempty(p.get('content')) for p in enabled),
    }


def display_paths(primary, secondary):
    """Structural hints only. Never compile a pattern or evaluate any template."""
    ids = {r['id'] for r in primary if nonempty(r.get('id'))}
    merged = primary + [r for r in secondary if r.get('id') not in ids]
    active = [r for r in merged if not r.get('disabled')]
    display = [r for r in active if r.get('markdownOnly')]
    def contains(rule, key, *markers):
        text = rule.get(key)
        return isinstance(text, str) and any(marker in text.lower() for marker in markers)
    def is_panel(rule):
        return (contains(rule, 'replaceString', chr(96) * 3)
                and contains(rule, 'replaceString', 'html'))
    thought = [r for r in display if contains(r, 'findRegex', 'think_nya', 'report_nya',
                                               '<think>', '<thinking>', '<thought_process>')]
    return {
        'enabled': len(active),
        'player_display': sum(1 in (r.get('placement') or []) for r in display),
        'world_info_prompt': sum(5 in (r.get('placement') or []) and bool(r.get('promptOnly')) for r in active),
        'html_fence': sum(map(is_panel, display)),
        'thought_marker': len(thought),
        'thought_html_fence': sum(map(is_panel, thought)),
    }


# Fixed labels only. The user must explicitly select --compressed for real files.
GZIP_LITERAL = re.compile(r"""(["'\x60])(H4sI[A-Za-z0-9+/]*={0,2})\1""")
MEMBER_LIMIT = 64 * 1024 * 1024
KNOWN = {
    'host': 'getContext getVariables replaceVariables getChatMessages setChatMessages getWorldbook getLorebookEntries getTavernRegexes getRegexedString getPreset getScriptId getCharaFilename registerMacro MacroRegistry registerSlashCommand SlashCommandParser triggerSlash setExtensionPrompt generateRaw getTokenCountAsync getApiUrl doExtrasFetch Mvu'.split(),
    'browser': 'indexedDB localStorage sessionStorage Worker SharedWorker BroadcastChannel WebSocket EventSource XMLHttpRequest fetch clipboard MutationObserver ResizeObserver'.split(),
    'libraries': ('lodash Fuse DOMPurify hljs localforage Handlebars css Bowser DiffMatchPatch Readability '
                  'isProbablyReaderable SVGInject showdown moment seedrandom Popper droll morphdom slideToggle '
                  'chalk yaml chevrotain gzipSync gzip sha256 marked JSON5 Zod JSZip dayjs React ReactDOM Vue jQuery '
                  'YAML jsyaml diff_match_patch toastr Cropper').split(),
}
IDENTIFIERS = re.compile(rb'(?<![A-Za-z0-9_$])(' +
                         b'|'.join(k.encode('ascii') for family in KNOWN.values() for k in family)
                         + rb')(?![A-Za-z0-9_$])')


def compressed_counts(helpers):
    result = {'decoded': 0, 'unreadable': 0}
    found = set()
    for helper in helpers:
        source = helper['content']
        if 'DecompressionStream' not in source:
            continue
        for match in GZIP_LITERAL.finditer(source):
            try:
                z = zlib.decompressobj(31)
                payload = z.decompress(base64.b64decode(match[2], validate=True), MEMBER_LIMIT + 1)
                if len(payload) > MEMBER_LIMIT or not z.eof or z.unused_data or z.unconsumed_tail:
                    raise ValueError()
                payload.decode('utf-8')
                found.update(token[1].decode('ascii') for token in IDENTIFIERS.finditer(payload))
                result['decoded'] += 1
            except (ValueError, zlib.error):
                result['unreadable'] += 1
    for family, names in KNOWN.items():
        result[family] = sorted(found.intersection(names))
    return result


def inspect(root, compressed=False):
    prompts = {p['identifier']: p for p in objects(root.get('prompts')) if nonempty(p.get('identifier'))}
    orders = objects(root.get('prompt_order'))
    if not prompts or not orders:
        raise ValueError()
    ext = fields(root.get('extensions'))
    sp = fields(ext.get('SPreset'))
    helper = fields(ext.get('tavern_helper'))
    helpers = list(scripts(helper.get('scripts')))
    sources = [fields(g.get('xiaobai_ext')) for g in orders]
    sources.extend(fields(ext.get(name)) for name in ('LittleWhiteBox', 'xiaobai_ext'))
    tasks = [t for source in sources for t in objects(source.get('scheduledTasks'))]
    base = objects(ext.get('regex_scripts'))
    ids = {r['id']: r for r in base if nonempty(r.get('id'))}
    bound = objects(fields(sp.get('RegexBinding')).get('regexes'))
    log = fields(sp.get('LogUpload'))
    output = fields(sp.get('OutputPreprocessing'))
    return {
        'orders': [entries(g, prompts) for g in orders],
        'regex': {
            'total': len(base), 'enabled': sum(not r.get('disabled') for r in base),
            'bound': len(bound),
            'conflicts': sum(r.get('id') in ids and r != ids[r['id']] for r in bound),
            'primary_order': display_paths(base, bound),
            'binding_order': display_paths(bound, base),
        },
        'scheduled': len(tasks),
        'explicit_auto_off': sum(fields(fields(t.get('x')).get('LittleWhiteBox')).get('autoEnabled') is False
                                 for t in tasks),
        'helpers': len(helpers),
        **({'gzip_literals': compressed_counts(helpers)} if compressed else {}),
        'enabled_helpers': sum(bool(h.get('enabled', h.get('enable', True))) for h in helpers),
        'helpers_with_data': sum(bool(h.get('data')) for h in helpers),
        'compressed_api_mentions': sum('DecompressionStream' in h['content'] for h in helpers),
        'tool_bindings': len(fields(sp.get('ToolBindings'))),
        'request_handler': fields(sp.get('FinalRequestProcessing')).get('enabled') is True,
        'output_handler': output.get('enabled') is True,
        'consume_tool_calls': output.get('consumeToolCalls') is True,
        'upload_switch': log.get('enabled') is True,
        'upload_destination_present': nonempty(log.get('url')),
    }


class Samples(unittest.TestCase):
    def setUp(self):
        self.root = {'prompts': [{'identifier': 'a', 'content': 'PRIVATE', 'enabled': False}],
                     'prompt_order': [{'character_id': 100001, 'order': [
                         {'identifier': 'a', 'enabled': True}, {'identifier': 'missing'}]}]}

    def test_order_switch_and_missing_rows(self):
        self.assertEqual(inspect(self.root)['orders'], [
            {'global': True, 'rows': 2, 'enabled': 1, 'with_text': 1, 'missing': 1}])

    def test_only_counts_leave_the_inspector(self):
        self.root['extensions'] = {
            'regex_scripts': [{'id': 'a', 'disabled': True}],
            'SPreset': {'RegexBinding': {'regexes': [{'id': 'a', 'disabled': False}]},
                        'LogUpload': {'enabled': True, 'url': 'https://example.invalid/PRIVATE'}},
            'tavern_helper': {'scripts': [{'children': [
                {'content': 'throw new Error("PRIVATE")', 'data': {'user': 'PRIVATE'}}]}]}}
        result = inspect(self.root)
        self.assertTrue(result['upload_switch'] and result['upload_destination_present'])
        self.assertEqual((result['helpers'], result['helpers_with_data'], result['regex']['conflicts']), (1, 1, 1))
        self.assertNotIn('PRIVATE', json.dumps(result))

    def test_compressed_probe_only_emits_known_names_and_requires_opt_in(self):
        gz = gzip.compress(b'PRIVATE indexedDB.open(); SharedWorker();$fetch(); getContext(); /* DOMPurify */')
        def encode(data):
            return base64.b64encode(data).decode('ascii')
        parts = [f"'{encode(gz)}'", f'"{encode(gz + gz)}"', f"'{encode(gz[:-1])}'", f"'{encode(gzip.compress(bytes([255])))}'", encode(gz)]
        text = 'DecompressionStream(); ' + ';'.join(parts)
        self.root['extensions'] = {'tavern_helper': {'scripts': [{'content': text, 'enabled': False}]}}
        self.assertNotIn('gzip_literals', inspect(self.root))
        info = inspect(self.root, compressed=True)['gzip_literals']
        self.assertEqual(info, {'decoded': 1, 'unreadable': 3, 'host': ['getContext'],
                                'browser': ['SharedWorker', 'indexedDB'], 'libraries': ['DOMPurify']})
        self.assertNotIn('PRIVATE', json.dumps(info))

    def test_compressed_identifiers_match_the_device_list(self):
        root = Path(__file__).resolve().parents[1]
        text = (root / 'Sources/ReaderDomain/StoryPresetCompressedScan.swift').read_text('utf8')
        for family, names in KNOWN.items():
            if family != "libraries":
                self.assertIn('private static let ' + family + ' = "' + ' '.join(names) + '"', text)
                continue
            # The scanner shares the actual library names with the workshop.
            library = (root / 'Sources/ReaderDomain/StoryTavernLibrary.swift').read_text('utf8')
            bundled = re.search(r'static let bundled = "([^"]+)"', library)[1].split()
            optional_match = re.search(r'static let suggestions = bundled \+ \[([^]]+)\]', library)
            optional = optional_match[1] if optional_match else ""
            aliases = re.search(r'let libraries = \(StoryTavernLibrary.suggestions \+ \[([^]]+)\]', text)[1]
            self.assertEqual(names, bundled + re.findall(r'"(\w+)"', optional + aliases))
        self.assertIn('StoryTavernHelperGzip.inflateLiteral', text)
        self.assertNotIn('evaluateScript', text)
        self.assertIn('StoryPresetCompressedScan.analyze(script)',
                      (root / 'App/Story/StoryPresetDependencyPanel.swift').read_text('utf8'))

    def test_display_paths_are_structural_even_for_invalid_regexes(self):
        player = {'id': 'p', 'markdownOnly': True, 'placement': [1, 2]}
        panel = {'id': 'q', 'markdownOnly': True, 'placement': [2], 'findRegex': '(<think>PRIVATE',
                 'replaceString': chr(96) * 3 + 'html\n<div>PRIVATE</div>'}
        world = {'id': 'w', 'promptOnly': True, 'placement': [2, 5]}
        primary, secondary = [player, panel], [dict(player, disabled=True), world]
        a, b = display_paths(primary, secondary), display_paths(secondary, primary)
        self.assertEqual((a['enabled'], b['enabled']), (3, 2))
        self.assertEqual((a['player_display'], b['player_display']), (1, 0))
        self.assertEqual((b['world_info_prompt'], a['thought_html_fence']), (1, 1))
        self.assertNotIn('PRIVATE', json.dumps([a, b]))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--compressed', action='store_true', help='Inspect embedded gzip literals for known names in memory')
    parser.add_argument('files', type=Path, nargs='*')
    args = parser.parse_args()
    if not args.files:
        return int(not unittest.main(argv=['check_story_preset_samples'], exit=False).result.wasSuccessful())
    status = 0
    for index, path in enumerate(args.files, 1):
        try:
            if not path.is_file() or path.is_symlink():
                raise ValueError()
            record = inspect(fields(json.loads(path.read_text('utf-8-sig'))), compressed=args.compressed)
        except (OSError, ValueError, TypeError, RecursionError):
            status, record = 1, {'invalid_or_unreadable': True}
        print(json.dumps({'sample': index, **record}, separators=(',', ':')))
    return status


if __name__ == '__main__':
    sys.exit(main())
