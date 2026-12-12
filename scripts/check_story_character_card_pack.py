"""Offline PNG and inert builder payload checks. No executable page or JS host.

With --samples, read exactly the supplied PNG and HTML, reporting only counts.
Without it, run synthetic structure and wiring checks. Neither mode runs Swift.
"""
import argparse
import base64
from html.parser import HTMLParser
import json
from pathlib import Path
import re
import struct
import sys
import unittest
import zlib


ROOT = Path(__file__).resolve().parents[1]
DOMAIN = ROOT / "Sources" / "ReaderDomain"
APP = ROOT / "App" / "Story"
SIGNATURE = b"\x89PNG\r\n\x1a\n"


def chunks(png):
    if not png.startswith(SIGNATURE):
        raise ValueError
    i = len(SIGNATURE)
    first = True
    image = False
    while len(png) - i >= 12:
        n, kind = struct.unpack(">I4s", png[i:i + 8])
        end = i + 8 + n
        if n > 0x7fffffff or end + 4 > len(png):
            raise ValueError
        if zlib.crc32(png[i + 4:end]) != int.from_bytes(png[end:end + 4], "big"):
            raise ValueError
        if first != (kind == b"IHDR") or first and n != 13:
            raise ValueError
        if kind == b"IDAT" and n:
            image = True
        first = False
        yield kind, png[i + 8:end]
        i = end + 4
        if kind == b"IEND":
            if i != len(png) or n or not image:
                raise ValueError
            return
    raise ValueError


class PayloadReader(HTMLParser):
    def __init__(self):
        super().__init__(convert_charrefs=False)
        self.reading = False
        self.body = None

    def handle_starttag(self, tag, attrs):
        if tag != "script":
            return
        fields = dict(attrs)
        if fields.get("id") != "payload":
            return
        if self.body is not None or "src" in fields or len(fields) != len(attrs):
            raise ValueError
        if (fields.get("type") or "").strip().lower() != "application/json":
            raise ValueError
        self.reading = True
        self.body = ""

    def handle_data(self, data):
        if self.reading:
            self.body += data

    def handle_endtag(self, tag):
        if tag == "script":
            self.reading = False

    def extract(self, html):
        self.feed(html.decode("utf-8-sig"))
        self.close()
        if self.reading or not self.body:
            raise ValueError
        decoded = base64.b64decode("".join(self.body.split()), validate=True)
        value = json.loads(decoded.decode("utf-8-sig"))
        if not isinstance(value, dict) or not isinstance(value.get("meta"), dict):
            raise ValueError
        return value, len(decoded)


def nested_scripts(rows, active=True):
    for row in rows:
        if not isinstance(row, dict):
            continue
        enabled = active and row.get("enabled", row.get("enable", True)) is not False
        children = row.get("scripts", row.get("children"))
        if isinstance(children, list):
            yield from nested_scripts(children, enabled)
        elif isinstance(row.get("content"), str) and row["content"]:
            yield row, enabled


def counts(png, html):
    parts = list(chunks(png))
    metadata = {}
    for kind, block in parts:
        if kind != b"tEXt":
            continue
        key, _, encoded = block.partition(b"\0")
        if key in (b"ccv3", b"chara"):
            if key in metadata:
                raise ValueError
            metadata[key] = json.loads(base64.b64decode(encoded, validate=True).decode("utf-8-sig"))
    if not metadata:
        raise ValueError
    root = metadata.get(b"ccv3") or metadata[b"chara"]
    body = root.get("data", root)
    ext = body.get("extensions", {})
    scripts = list(nested_scripts(ext.get("tavern_helper", {}).get("scripts", [])))
    regexes = [s for s in ext.get("regex_scripts", [])
               if isinstance(s.get("findRegex"), str) and s["findRegex"] and isinstance(s.get("replaceString"), str)]
    entries = [r for r in body.get("character_book", {}).get("entries", [])
               if isinstance(r.get("content"), str) and r["content"].strip()]
    pack, length = PayloadReader().extract(html)
    selected = [item for key, item in pack.items() if re.fullmatch(r"script[0-9]+", key)
                and isinstance(item, dict) and item.get("type") == "script"
                and all(isinstance(item.get(field), str) and item[field].strip() for field in ("content", "id", "name"))]
    return {
        "png_bytes": len(png), "valid_chunks": len(parts), "card_blocks": len(metadata),
        "both_v3": int(len(metadata) == 2 and all(v.get("spec") == "chara_card_v3" for v in metadata.values())),
        "identical": int(len(metadata) == 2 and metadata[b"chara"] == metadata[b"ccv3"]),
        "scripts": len(scripts), "active_scripts": sum(enabled for _, enabled in scripts),
        "book": len(entries), "active_book": sum(e.get("enabled") is not False and e.get("disable") is not True for e in entries),
        "regex": len(regexes), "active_regex": sum(r.get("disabled") is not True for r in regexes),
        "nonempty_alternates": sum(bool(a.strip()) for a in body.get("alternate_greetings", []) if isinstance(a, str)),
        "html_bytes": len(html), "payload_bytes": length, "candidate_scripts": len(selected),
        "name_matches": sum(a["name"].strip() == b.get("name", "").strip() for a in selected for b, _ in scripts),
        "id_matches": sum(a["id"].strip() == b.get("id", "").strip() for a in selected for b, _ in scripts),
        "body_matches": sum(a["content"] == b.get("content") for a in selected for b, _ in scripts),
        "prose_present": int(isinstance(pack.get("proseSpec"), str) and bool(pack["proseSpec"].strip())),
    }


def make_chunk(kind, payload=b""):
    return struct.pack(">I", len(payload)) + kind + payload + struct.pack(">I", zlib.crc32(kind + payload))


def fixture():
    helpers = [{"id": str(i), "name": f"S{i}", "enabled": True, "content": "示例😀"} for i in range(12)]
    rules = [{"findRegex": "/a/", "replaceString": ""} for _ in range(13)]
    rows = [{"content": "内文", "enabled": i < 85} for i in range(121)]
    data = {"name": "synthetic", "alternate_greetings": ["另一个开场"], "character_book": {"entries": rows},
            "extensions": {"regex_scripts": rules, "tavern_helper": {"scripts": helpers}}}
    encoded = base64.b64encode(json.dumps({"spec": "chara_card_v3", "data": data}, ensure_ascii=False).encode())
    png = SIGNATURE + make_chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 0, 0, 0, 0))
    png += make_chunk(b"IDAT", zlib.compress(b"\0\0"))
    png += make_chunk(b"tEXt", b"chara\0" + encoded) + make_chunk(b"tEXt", b"ccv3\0" + encoded) + make_chunk(b"IEND")
    pack = {"meta": {}, "proseSpec": "说明", "script01": {"type": "script", "id": "new", "name": "a", "content": "void 1;"},
            "script02": {"type": "script", "id": "other", "name": "S9", "content": "void 2;"}}
    html = b"<script type='application/json' id='payload'>" + base64.b64encode(json.dumps(pack).encode()) + b"</script>"
    return png, html


class CheckPack(unittest.TestCase):
    def test_dual_metadata_and_only_one_name_collision(self):
        png, html = fixture()
        output = counts(png, html)
        self.assertEqual([output[key] for key in ("scripts", "book", "active_book", "regex", "nonempty_alternates")],
                         [12, 121, 85, 13, 1])
        self.assertEqual([output[key] for key in ("identical", "both_v3", "candidate_scripts", "id_matches", "name_matches")],
                         [1, 1, 2, 0, 1])
        self.assertTrue(all(type(n) is int for n in output.values()))

    def test_crc_boundary_and_tail_validation(self):
        png, html = fixture()
        for offset in (20, 40, -1):
            damaged = bytearray(png)
            damaged[offset] ^= 1
            with self.assertRaises(ValueError):
                counts(bytes(damaged), html)
        for invalid in (png[:-1], png + b"\0"):
            with self.assertRaises(ValueError):
                counts(invalid, html)

    def test_static_payload_only(self):
        _, html = fixture()
        normal, _ = PayloadReader().extract(b"<script>throw 0;</script><!--" + html + b"-->" + html)
        self.assertIn("meta", normal)
        for invalid in (html + html, html.replace(b"id=", b"src=x id="), html.replace(b"json", b"text")):
            with self.assertRaises(ValueError):
                PayloadReader().extract(invalid)

    def test_png_export_and_parser_share_the_checked_chunk_path(self):
        png = (DOMAIN / "StoryCharacterCardPNG.swift").read_text(encoding="utf-8")
        parser = (DOMAIN / "StoryTavernCardParser.swift").read_text(encoding="utf-8")
        self.assertIn("StoryCharacterCardPNG.inspect(data)", parser)
        self.assertIn("preferred + fallback", parser)
        self.assertIn("checksum(source, cursor + 4..<end) == expected", png)
        self.assertIn("try inspect(output)", png)
        self.assertIn("output.append(source[chunk.range])", png)
        self.assertIn("elementsEqual(encoded)", png)

    def test_no_execution_and_explicit_destinations(self):
        builder = (DOMAIN / "StoryCharacterCardPack.swift").read_text(encoding="utf-8")
        reader = (DOMAIN / "StoryCharacterCardPayload.swift").read_text(encoding="utf-8")
        ui = (APP / "StoryCharacterCardPackView.swift").read_text(encoding="utf-8")
        for raw in (builder, reader, ui):
            for forbidden in ("WKWebView", "evaluateJavaScript", "URLSession", "JSContext(", "JSValue("):
                self.assertNotIn(forbidden, raw)
        self.assertIn("guard item.conflicts.isEmpty, !item.hasReservedID", builder)
        self.assertIn("script.conflicts.isEmpty && !script.hasReservedID", ui)
        self.assertIn("guard first == second else { throw Failure.divergentCopies }", builder)
        self.assertEqual(builder.count("try Self.editableCopy("), 2)
        self.assertIn("item.conflicts.contains(where:", builder)
        self.assertIn("if let index = selection.proseTarget", builder)
        self.assertNotIn('["system_prompt"]', builder)
        self.assertIn("check.fields.enabledHelperScripts.isEmpty", builder)
        self.assertIn("!reviewed || !selection.hasChanges", ui)
        self.assertIn("saveNewVersion(output)", ui)

    def test_card_script_identity_and_authorization(self):
        parser = (DOMAIN / "StoryTavernCardParser.swift").read_text(encoding="utf-8")
        card = (DOMAIN / "StorySession.swift").read_text(encoding="utf-8")
        self.assertIn("let declared = helperIDs(in: values)", parser)
        self.assertIn("id != supplied && declared.contains(id)", parser)
        self.assertLess(parser.index('row["id"] = id'), parser.index("StoryTavernHostData.helperJSON(row)"))
        self.assertIn("a.content.utf8.elementsEqual(b.content.utf8)", parser)
        self.assertIn("if !Self.sameHelperScripts(oldValue, helperScripts) { helperScriptsAllowed = nil }", card)
        self.assertIn("if oldValue != sourceID { helperScriptsAllowed = nil }", card)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=Path, nargs=2, metavar=("PNG", "HTML"))
    options = parser.parse_args()
    if options.samples:
        try:
            if any(path.is_symlink() or not path.is_file() for path in options.samples):
                raise ValueError
            result = counts(*(path.read_bytes() for path in options.samples))
        except (OSError, TypeError, AttributeError, ValueError, KeyError, RecursionError):
            print('{"invalid":1}')
            return 1
        print(json.dumps(result, sort_keys=True))
        return 0
    checks = unittest.defaultTestLoader.loadTestsFromTestCase(CheckPack)
    return 0 if unittest.TextTestRunner(verbosity=2).run(checks).wasSuccessful() else 1


if __name__ == "__main__":
    sys.exit(main())
