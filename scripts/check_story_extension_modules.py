"""Check the module loader with inert source text. No plugin code is evaluated.

Default: synthetic fixtures, no network.
--public: read two public, immutable repositories in memory and report structure.
--helper-root DIR: check the six pinned Helper 4.13.0 files locally, without network access.
The JavaScript parser uses vm.SourceTextModule.dependencySpecifiers only. The
Swift pattern is read from source and mirrored in Python, not run in Foundation.
"""
import argparse
import hashlib
import io
import json
import posixpath
import re
import subprocess
import sys
import unittest
import zipfile
from bisect import bisect_left
from collections import Counter, defaultdict
from pathlib import Path
from urllib.parse import unquote
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
SWIFT = (ROOT / "Sources/ReaderDomain/StoryTavernRemoteInstaller.swift").read_text(encoding="utf8")
ASSETS = (ROOT / "Sources/ReaderDomain/StoryTavernBundleAssets.swift").read_text(encoding="utf8")
PAGE_TAG = re.compile(re.search(r'let tag = .+?\n.*?pattern: #"(.*?)"#', ASSETS)[1])
PAGE_ATTRIBUTE = re.compile(re.search(r'let attribute = .+?\n.*?pattern: #"(.*?)"#', ASSETS)[1])
SCRIPT_TYPES = set(re.findall(r'"([^"]*)"', re.search(r'let scriptTypes: .+?= \[([^]]+)]', ASSETS)[1]))
SCANNER = re.compile(re.search(r'let moduleImports.+?\n.*?pattern: #"(.*?)"#', SWIFT)[1])
ROUTES = SWIFT.split("private static func hostModule(", 1)[1].split("private static func validateAsset", 1)[0]
MODULES = {
    name: symbol
    for labels, symbol in re.findall(r'case ([^:]+):\s*return "(__st\w+Module)"', ROUTES)
    for name in re.findall(r'"([\w.-]+\.js)"', labels)
}
MODULES["lib.js"] = "__stLibModule"
MODULES["engine.js"] = "__stRegexModule"
PINNED = (
    ("RT15548/LittleWhiteBox", "4056b875d95cdeee4d1908295afe3a37ce00850c"),
    ("xm212617-code/RUBY", "b597a627415453109ed1edee9113f3eba4cf1205"),
)
# N0VI028/JS-Slash-Runner at 49d19ce4d63118a8dc77de104063bc6ccd83ae05.
# The embedded page script is pinned independently of the ES module import.
HELPER_BLOBS = {
    "manifest.json": "f0cb57c1165bf58a94ec85a5fea452b1fc310586",
    "dist/index.js": "b8272a9f273eaff074c8ce799ef7aca1d17f5e91",
    "dist/index.css": "6987e2794a15c25049bd29dfb1553adaa802162f",
    "lib/jsoneditor.js": "68c4fc9df5289972bd3958cb3cd8feded3d771c7",
    "lib/tailwindcss.min.js": "a20afb5615fc7e33c12f20bfb9d0e345d18c1078",
    "i18n/en.json": "22dde133c32b91272b54115a52dcc4fec83b5f78",
}
PARSE = r"""
const vm = require('node:vm'), src = JSON.parse(require('node:fs').readFileSync(0,'utf8'));
const result = Object.create(null);
for (const [id, text] of Object.entries(src)) {
    try {
        const parsed = new vm.SourceTextModule(text, {identifier:id});
        result[id] = Array.from(parsed.dependencySpecifiers);
    } catch { result[id] = null; }
}
process.stdout.write(JSON.stringify(result));
"""


def dependencies(files):
    proc = subprocess.run(["node", "--no-warnings", "--experimental-vm-modules", "-e", PARSE],
                          input=json.dumps(files, ensure_ascii=False).encode("utf8"),
                          capture_output=True, cwd=ROOT, check=True)
    return json.loads(proc.stdout)


def no_suffix(path):
    return re.split(r"[?#]", path, maxsplit=1)[0]


def target(path, spec):
    return posixpath.normpath(posixpath.join(posixpath.dirname(path), no_suffix(spec)))


def host(path, spec):
    location = target(path, spec)
    if not (location.startswith("../") or location.startswith("/")):
        return None
    name = no_suffix(spec)
    if re.fullmatch(r"(?:/|(?:\.\./)+)lib/eventemitter\.js", name):
        return "__stScriptModule"
    key = re.sub(r"^(?:\.\./)+|^/", "", name)
    key = key.removeprefix("scripts/")
    if "/" in key and not (key.startswith(("slash-commands/", "macros/")) or
                          key in ("util/AccountStorage.js", "util/SimpleMutex.js", "extensions/regex/engine.js", "regex/engine.js")):
        return None
    if key == "lib.js" and name != "/lib.js" and not re.fullmatch(r"(?:\.\./)+lib\.js", name):
        return None
    if key == "engine.js":
        return None
    if posixpath.basename(key) == "chats.js" and key != "chats.js":
        return None
    return MODULES.get(posixpath.basename(key))


def code_offsets(text, candidates, *, literal_ends=None):
    """Mirror the Swift lexical states for candidate spans, not JS execution."""
    if not candidates:
        return set()
    words = {"return", "throw", "yield", "case", "delete", "void", "typeof",
             "new", "in", "instanceof", "await", "else", "do", "default"}
    word = re.compile(r"[a-zA-Z0-9_$]|[^\x00-\x7f\u2028\u2029\ufeff\xa0]")
    line_ends = "\r\n\u2028\u2029"
    accepted, levels = set(), []
    i = 0
    parentheses, statement_braces = [], []
    next_head, expects_body = "expression", False
    template, operand, prop = False, True, False
    ordered = sorted(candidates)
    last = max(candidates) if literal_ends is None else len(text)-1
    template_start = 0

    def accept_segment(start, end):
        if literal_ends is None:
            return
        for cursor in range(bisect_left(ordered, start), bisect_left(ordered, end)):
            offset = ordered[cursor]
            if literal_ends[offset] <= end:
                accepted.add(offset)

    while i <= last:
        if literal_ends is None and not template and not prop and i in candidates:
            accepted.add(i)
        ch, nxt = text[i], text[i + 1:i + 2]
        i += 1
        if template:
            if ch == "\\":
                i += 1
            elif ch == "\x60":
                accept_segment(template_start, i-1)
                template = operand = False
            elif ch == "$" and nxt == "{":
                accept_segment(template_start, i-1)
                levels.append(len(statement_braces))
                i += 1
                template, operand = False, True
            continue
        if ch <= " " or ch in "\ufeff\xa0" + line_ends:
            continue
        if ch == "/" and nxt == "/":
            while i < len(text) and text[i] not in line_ends:
                i += 1
            continue
        if ch == "/" and nxt == "*":
            end = text.find("*/", i + 1)
            i = len(text) if end < 0 else end + 2
            continue
        member, prop = prop, False
        head, next_head = next_head, "expression"
        body, expects_body = expects_body, False
        if ch in "\"'":
            literal_start = i
            while i < len(text):
                token = text[i]
                i += 1
                if token == ch:
                    accept_segment(literal_start, i-1)
                    break
                if token in line_ends:
                    break
                if token == "\\":
                    i += 2 if text.startswith("\r\n", i) else 1
            operand = False
        elif ch == "\x60":
            template = True
            template_start = i
        elif ch == "/" and operand:
            k, inside = i, False
            while k < len(text) and text[k] not in line_ends:
                token = text[k]
                if token == "\\":
                    k += 1
                elif token == "[":
                    inside = True
                elif token == "]":
                    inside = False
                elif token == "/" and not inside:
                    i, operand = k + 1, False
                    break
                k += 1
        elif ch == "(":
            parentheses.append(head)
            operand = True
        elif ch == ")":
            closed = parentheses.pop() if parentheses else "expression"
            operand = expects_body = closed != "expression"
        elif ch == "{":
            statement_braces.append(body)
            operand = True
        elif ch == "}":
            if levels and levels[-1] == len(statement_braces):
                levels.pop()
                template = True
                template_start = i
                operand = False
            else:
                operand = statement_braces.pop() if statement_braces else False
        elif ch == "]":
            operand = False
        elif ch == "." and text.startswith("..", i):
            i += 2
            operand = True
        elif ch == ".":
            prop, operand = True, False
        elif ch in "+-" and nxt == ch:
            i += 1
        elif word.match(ch):
            start = i - 1
            while word.match(text, i):
                i += 1
            if member:
                operand = False
                continue
            token = text[start:i]
            if token in ("if", "while", "with", "switch", "catch"):
                next_head = "control"
                expects_body = token == "catch"
            elif token == "for" or (token == "await" and head == "iteration"):
                next_head = "iteration"
            elif token in ("else", "do", "try", "finally"):
                expects_body = True
            if token == "of":
                operand = not operand and bool(parentheses) and parentheses[-1] == "iteration"
            else:
                operand = token in words
        else:
            operand = True
    return accepted


def import_sites(text):
    candidates = list(SCANNER.finditer(text))
    visible = code_offsets(text, {match.start() for match in candidates})
    return [match for match in candidates if match.start() in visible]


def embedded_builtins(text):
    """Read only the same versionless, literal tags accepted by the distribution map."""
    inventory = (ROOT / "Sources/ReaderDomain/StoryTavernFrameLibrary.swift").read_text(encoding="utf8")
    allowed = dict(re.findall(r'"([@./\w-]+)": "([.\w-]+)"', inventory))
    tags = [tag for tag in PAGE_TAG.finditer(text) if tag[1] and tag[1].lower() in {"script", "link"}]
    ends = {tag.start(): tag.end() for tag in tags}
    visible = code_offsets(text, set(ends), literal_ends=ends)
    result = []
    for tag in tags:
        if tag.start() not in visible:
            continue
        attrs = {}
        for match in PAGE_ATTRIBUTE.finditer(tag[0]):
            attrs.setdefault(match[1].lower(), match[2] or match[3] or match[4] or "")
        script = tag[1].lower() == "script"
        if "integrity" in attrs or (script and attrs.get("type", "").strip().lower() not in SCRIPT_TYPES - {"module"}):
            continue
        if not script and attrs.get("rel", "").lower() != "stylesheet":
            continue
        url = attrs.get("src" if script else "href", "").replace("\\/", "/")
        for cdn in ("https://testingcf.jsdelivr.net/", "https://cdn.jsdelivr.net/"):
            if url.startswith(cdn):
                target = allowed.get(url[len(cdn):], "")
                if target.endswith(".js" if script else ".css"):
                    result.append(target)
    return result


def embedded_scripts(text, path, aliases):
    """Use the product's tag and attribute patterns with literal-span filtering."""
    tags = [tag for tag in PAGE_TAG.finditer(text) if tag[1] and tag[1].lower() == "script"]
    ends = {tag.start(): tag.end() for tag in tags}
    visible = code_offsets(text, set(ends), literal_ends=ends)
    folders = {alias.casefold() for alias in aliases}
    found = set()
    for tag in tags:
        if tag.start() not in visible:
            continue
        attributes = {}
        for attr in PAGE_ATTRIBUTE.finditer(tag[0]):
            attributes.setdefault(attr[1].lower(), attr[2] or attr[3] or attr[4] or "")
        if "src" in attributes and attributes.get("type", "").strip().lower() in SCRIPT_TYPES:
            name = no_suffix(attributes["src"]).replace("\\/", "/")
            if not name or any(ch in name for ch in ":\\{$"):
                continue
            while name.startswith("./"):
                name = name[2:]
            start = path
            if name.startswith(("/scripts/extensions/", "scripts/extensions/")):
                parts = name.lstrip("/").split("/")[2:]
                if parts and parts[0] == "third-party":
                    parts = parts[1:]
                if not parts or unquote(parts[0]).casefold() not in folders:
                    continue
                name = "/".join(parts[1:])
                start = "manifest.json"
            if name.startswith("/") or any(unquote(p) in (".", "..") or any(ch in unquote(p) for ch in "\\/%\0")
                                            for p in name.split("/") if "%" in p):
                continue
            resource = target(start, unquote(name))
            if resource.startswith(("/", "../")) or not resource.lower().endswith((".js", ".mjs")):
                continue
            if {"server", "server-plugins"}.isdisjoint(resource.lower().split("/")):
                found.add(resource)
    return found


def route_source(path, text):
    """Mirror the source's supported import forms. Never interpret or evaluate the text."""
    files, symbols, found = set(), defaultdict(set), set()

    visible = {match.start() for match in import_sites(text)}

    def project(match):
        if match.start() not in visible:
            return match[0]
        spec = match[1] or match[3]
        statement = match[0]
        if spec is None:
            return statement
        found.add(spec)
        module = host(path, spec)
        if not module:
            files.add(target(path, spec))
            return statement
        obj = "window." + module
        symbols[module]  # include side-effect-only and namespace imports
        head = statement[6:-(len(spec) + 2)].strip()
        if head == "(":
            return "Promise.resolve(" + obj
        if not head:
            return "void " + obj + ";"
        if not head.endswith("from"):
            raise ValueError("unsupported module syntax")
        head = head[:-4].strip()
        parts = []
        if not head.startswith(("*", "{")):
            first, _, tail = head.partition(",")
            symbols[module].add("default")
            parts.append(f"const {first} = {obj}.default ?? {obj};")
            head = tail.strip()
        if head.startswith("*"):
            if statement.startswith("export"):
                return f"const __yjExport_{match.start()}_ = {obj}; export {{ __yjExport_{match.start()}_ as {head.split()[-1]} }};"
            parts.append(f"const {head.split()[-1]} = {obj};")
        elif head.startswith("{") and head.endswith("}"):
            for i, field in enumerate(head[1:-1].split(",")):
                names = field.split()
                if names:
                    symbols[module].add(names[0])
                    if statement.startswith("export"):
                        key = f"__yjExport_{match.start()}_{i}"
                        parts.append(f"const {key} = {obj}.{names[0]}; export {{ {key} as {names[-1]} }};")
            if statement.startswith("import"):
                fields = re.sub(r"\s+as\s+", ": ", head)
                parts.append(f"const {fields} = {obj};")
        elif head:
            raise ValueError("unrecognized import")
        return "\n".join(parts)

    projected = SCANNER.sub(project, text)
    return projected, files, symbols, found


def inspect(files, entry, declared):
    parsed = dependencies(files)
    if any(value is None for value in parsed.values()):
        raise ValueError("a public source is not a parseable ECMAScript module")
    projected, local = {}, {}
    symbols = defaultdict(set)
    for path, text in files.items():
        code, refs, required, detected = route_source(path, text)
        missing = set(parsed[path]) - detected
        if missing:
            raise ValueError(f"loader could not identify all static imports in {path}")
        for provider, fields in required.items():
            symbols[provider].update(fields)
        local[path] = refs
        projected[path] = code

    reached = set()
    queue = [entry, *declared]
    while queue:
        path = queue.pop()
        if path in reached:
            continue
        if path not in files:
            raise ValueError(f"missing module {path}")
        reached.add(path)
        queue.extend(local[path])
    reparsed = dependencies({p: projected[p] for p in reached})
    for path, refs in reparsed.items():
        if refs is None or any(target(path, spec) not in reached for spec in refs):
            raise ValueError(f"invalid projected module or unresolved static import in {path}")
    return reached, dict(symbols)


def missing_host_names(fields):
    """Compare exposed names only. A name match does not check implementation semantics."""
    inventory = subprocess.run(["node", "scripts/check_story_host_modules.mjs", "--surface"],
                               cwd=ROOT, capture_output=True, check=True)
    offered = json.loads(inventory.stdout)
    missing = {k: sorted(fields[k] - set(offered.get(k, []))) for k in fields}
    return {k: missing[k] for k in sorted(missing) if missing[k]}


def helper_report(root):
    """Validate one public fixture without importing, linking or running its modules."""
    root = root.resolve(strict=True)
    files = {}
    for name, expected in HELPER_BLOBS.items():
        path = (root / name).resolve(strict=True)
        if not path.is_relative_to(root):
            raise ValueError(f"Helper file leaves the selected folder: {name}")
        data = path.read_bytes()
        blob = hashlib.sha1(f"blob {len(data)}\0".encode("ascii") + data, usedforsecurity=False)
        if blob.hexdigest() != expected:
            raise ValueError(f"Helper file differs from the reviewed release: {name}")
        files[name] = data.decode("utf8")

    manifest = json.loads(files["manifest.json"])
    entry = manifest["js"]
    if manifest["version"] != "4.13.0" or entry != "dist/index.js" or not files[manifest["css"]].strip():
        raise ValueError("Unexpected Helper entry or stylesheet")
    languages = {"en", "en-us", "en-gb", "en-ca", "en-au"}
    if manifest["i18n"] != dict.fromkeys(languages, "i18n/en.json"):
        raise ValueError("The five locale aliases must resolve to one dictionary")
    translations = json.loads(files["i18n/en.json"])
    if not isinstance(translations, dict) or not translations or not all(isinstance(v, str) for v in translations.values()):
        raise ValueError("Invalid Helper translation dictionary")

    modules = {name: text for name, text in files.items() if name.endswith(".js")}
    aliases = [manifest["display_name"], manifest["homePage"].rstrip("/").split("/")[-1]]
    fixed = embedded_builtins(files[entry])
    # The second embedded template repeats the two Vue tags.
    if fixed != ["fontawesome.css", "jquery.js", "jquery-ui.js", "jquery-ui.css", "touch.js",
                 "vue.js", "vue-router.js", "frame-console.js", "vue.js", "vue-router.js", "frame-console.js"]:
        raise ValueError(f"Expected eleven tags for eight local resources. Got {fixed}")
    loader = "https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js"
    if files[entry].count(loader) != 3 or ("(`" + loader + "`)") not in files[entry]:
        raise ValueError("Unexpected dynamic Vue dependency")
    embedded = embedded_scripts(files[entry], entry, aliases)
    if embedded != {"lib/tailwindcss.min.js"}:
        raise ValueError(f"Unexpected embedded local script set {sorted(embedded)}")
    if any(embedded_scripts(code, path, aliases) for path, code in modules.items() if path != entry):
        raise ValueError("The pinned embedded file graph has changed")
    reached, symbols = inspect(modules, entry, sorted(embedded))
    if reached != set(modules) or symbols.get("__stI18nModule") != {"getCurrentLocale", "t"}:
        raise ValueError("The Helper graph must reach the local editor and the host locale functions")
    original = files[entry]
    static = dependencies({entry: original})[entry]
    sites = import_sites(original)
    if len(static) != 26 or Counter(m[1] for m in sites if m[1]) != Counter(static):
        raise ValueError("Expected all 26 static imports in the original entry")
    local = [spec for spec in static if not host(entry, spec)]
    if local != ["../lib/jsoneditor.js"]:
        raise ValueError("Only the editor should remain local among the 26 static imports")
    dynamic = [host(entry, m[3]) for m in sites if m[3]]
    if len(dynamic) != 9 or not all(dynamic):
        raise ValueError("Expected nine literal backtick imports of host modules")
    projected, _, _, _ = route_source(entry, original)
    if dependencies({entry: projected})[entry] != local or [m[1] for m in import_sites(projected)] != local:
        raise ValueError("Projected entry must retain the editor import")
    rewritten = re.findall(r"Promise\.resolve\(window\.(__st\w+Module)\)", projected)
    if rewritten != dynamic:
        raise ValueError("Dynamic import sites changed order, were lost, or still point outside the package")
    helper = json.loads((ROOT / "scripts/story_tavern_context.json").read_bytes())["helper"]
    if ({name: set(items) for name, items in helper["modules"].items()} != symbols or
            helper["version"] != manifest["version"]):
        raise ValueError("Pinned Helper module imports differ from the offline type checks")
    missing = missing_host_names(symbols)
    if len(symbols) != 22 or sum(map(len, symbols.values())) != 149 or missing:
        raise ValueError(f"Helper needs all 149 named imports on 22 providers. Missing {missing}")
    return dict(version=manifest["version"], files=len(files), modules=len(reached),
                staticImports=len(static), hostStatic=len(static) - len(local), localStatic=local,
                hostBacktickImports=len(dynamic), providers=len(symbols), names=sum(map(len, symbols.values())),
                missingNames=missing,
                locales=sorted(languages), translations=len(translations), translationFiles=1,
                embeddedScripts=sorted(embedded), embeddedLibraries=fixed, dynamicScripts=["vue.js"], unverifiedEmbeddedScripts=[], externalCodeExecuted=False,
                native=False, network=False)


def public_report(repo, revision):
    url = f"https://codeload.github.com/{repo}/zip/{revision}"
    request = Request(url, headers={"User-Agent": "YueJing-Module-Review", "Accept": "application/zip"})
    with urlopen(request, timeout=90) as response:
        if response.geturl() != url:
            raise ValueError("unexpected public archive location")
        contents = io.BytesIO(response.read())

    prefix = f"{repo.split('/')[-1]}-{revision}/"
    with zipfile.ZipFile(contents) as archive:
        if archive.namelist()[0] != prefix:
            raise ValueError("unexpected revision")
        paths = {p[len(prefix):] for p in archive.namelist() if p.startswith(prefix) and not p.endswith("/")}

        def read(path):
            return archive.read(prefix + path)

        manifest = json.loads(read("manifest.json"))
        package = {"manifest.json", manifest["css"]}
        declared = set()
        if "dist/manifest.json" in paths:
            build = json.loads(read("dist/manifest.json"))
            package |= {"dist/manifest.json", *build["pages"]}
            for section in ("entries", "resources"):
                for row in build[section].values():
                    package.update("dist/" + css for css in row["css"])
            declared = {"dist/" + path for path in build["resources"]}
            modules = {p for p in paths if p.startswith("dist/") and p.endswith(".js")}
            workers = modules - declared
            if not all(w.startswith("dist/assets/") and "worker" in w.lower() and
                       any(posixpath.basename(w).encode() in read(p) for p in declared)
                       for w in workers):
                raise ValueError("new undeclared script; check its loading path")
            declared |= workers
        else:
            modules = {p for p in paths if (p == manifest["js"] or p.startswith("src/")) and p.endswith(".js")}
        files = {p: read(p).decode("utf8") for p in modules}
        reached, fields = inspect(files, manifest["js"], declared)
        package.update(reached)
        if package - paths:
            raise ValueError("missing declared files")
        return dict(repo=repo, revision=revision, version=manifest["version"], assets=len(package),
                    bytes=sum(len(read(k)) for k in package), modules=len(reached),
                    unusedJS=len(files) - len(reached), providers=len(fields), names=sum(map(len, fields.values())),
                    missingNames=missing_host_names(fields),
                    interceptorMentioned=any(manifest["generate_interceptor"] in files[key] for key in reached),
                    externalCodeExecuted=False, native=False)


class ImportChecks(unittest.TestCase):
    def test_page_scripts_are_literal_owned_and_required(self):
        text = r"""
        // '<script src="comment.js"></script>'
        const path = "/scripts/extensions/third-party/Example/lib/path.js";
        const regex = /<script src="pattern.js">/;
        const escaped = "<script src=\"..\/lib\/escaped.js\"><\/script>";
        const page = `😀<script defer src="/scripts/extensions/third-party/Example/lib/ui.js?v=3#id"><\/script>
            <script src="/scripts/extensions/third-party/Ex%61mple/lib/ui.js"></script>
            <script type="module" src="./nested.mjs"></script>
            <script type="text/plain" src="./plain.js"></script>
            <script src="./noncode.js" type="application/json"></script>
            <script data-src="./dataset.js"></script><a href="./link.js">link</a>
            <script title="sample src='inside.js'" defer></script>
            <script src="./${folder}/dynamic.js"></script>
            <!-- <script src="hidden.js"></script> -->
            <script src="/scripts/extensions/third-party/Example-suffix/lib/other.js"></script>
            <script src="https://cdn.invalid/external.js"></script>
            <script src="//cdn.invalid/external.js"></script>
            <script src="../../escape.js"></script>
            <script src="/scripts/extensions/third-party/Example/%2e%2e/sibling.js"></script>
            <script src="../server/api.js"></script><script src="../server-plugins/ext.js"></script>`;
        """
        resources = embedded_scripts(text, "dist/index.js", ["Example"])
        self.assertEqual(resources, {"lib/ui.js", "lib/escaped.js", "dist/nested.mjs"})
        conditional = r"""if (ok) /['<script src="ghost.js">']/.test(s); const page = '<script src="./real.js"></script>';"""
        self.assertEqual(embedded_scripts(conditional, "dist/index.js", []), {"dist/real.js"})
        files = {"dist/index.js": text, "lib/ui.js": 'import "./base.js";',
                 "lib/base.js": "throw Error('inert');", "dist/nested.mjs": "", "lib/escaped.js": ""}
        reached, _ = inspect(files, "dist/index.js", sorted(resources))
        self.assertEqual(reached, set(files))
        del files["lib/ui.js"]
        with self.assertRaisesRegex(ValueError, r"missing module lib/ui\.js"):
            inspect(files, "dist/index.js", sorted(resources))

    def test_only_tavern_root_event_emitter_uses_the_host(self):
        path = "dist/index.js"
        source = '''import { EventEmitter as Bus } from "/lib/eventemitter.js";
        const other = import(`../../lib/eventemitter.js?v=1`);
        import { EventEmitter as Owned } from "../lib/eventemitter.js";'''
        projected, refs, symbols, _ = route_source(path, source)
        self.assertIn('from "../lib/eventemitter.js"', projected)
        self.assertEqual(refs, {"lib/eventemitter.js"})
        self.assertEqual(symbols, {"__stScriptModule": {"EventEmitter"}})
        self.assertIn("Promise.resolve(window.__stScriptModule)", projected)
        for spec in ("../lib/eventemitter.js", "./lib/eventemitter.js", "/scripts/lib/eventemitter.js",
                     "/scripts/extensions/third-party/mine/lib/eventemitter.js", "../../other/lib/eventemitter.js"):
            self.assertIsNone(host(path, spec))

    def test_nested_templates_and_false_candidates_after_regex(self):
        examples = r"""// import("./comment.js")
        /* import("../../../scripts/utils.js") */
        const sample = 'import("./quoted.js")';
        const pattern = /[import("./regex.js")]/;
        const quotes = /['"`]/, url = "https://example.invalid/🐉";
        const text = `literal import("./template.js")`;
        const variable = name => import(`./${name}.js`);
        receiver. import(`./property.js`);"""
        source = examples + """
        const nested = `outer ${`inner ${import(`../../../scripts/templates.js`)}`}`;
        import{chat}from"../../../script.js";
        import{local}from"../script.js";
        const later = import(`../scripts/utils.js`);"""
        path = "dist/index.js"
        projected, refs, symbols, _ = route_source(path, source)
        self.assertTrue(projected.startswith(examples))
        self.assertIn('`inner ${Promise.resolve(window.__stTemplatesModule)}`', projected)
        self.assertIn('const later = import(`../scripts/utils.js`)', projected)
        self.assertEqual(refs, {"script.js", "scripts/utils.js"})
        self.assertEqual(symbols, {"__stScriptModule": {"chat"}, "__stTemplatesModule": set()})
        reached, _ = inspect({path: source, "script.js": "export const local = 0;",
                              "scripts/utils.js": "throw Error('inert');"}, path, [])
        self.assertEqual(reached, {path, *refs})

        controls = r"""
        if /* head */ (ok && ready(fn())) /[import("./fake.js")]/.test(s); import("./ok.js");
        while ((ok)) /"/.test(s); import("./loop.js");
        if (ok) { let x = {}; } /"/.test(s); import("./block.js");
        async function demo() { for await (const item of items) /"/.test(item); import("./async.js"); }
        const x = receiver.if(ok) / (await import("./method.js")).n / 2;
        const y = (fn()) / (await import("./expr.js")).n / 2;
        const of = 1; of / (await import("./operand.js")).n / 2;
        const t = [... /"/.exec(s)]; import("./spread.js");
        for (const row of /[import("../../../scripts/utils.js")]/.exec(s)) break;
        try {} catch {} /"/.test(s); import("./catch.js");
        const method = receiver?.while /* call */ (ok) / (await import("./optional.js")).n / 2;
        const value = receiver.return / (await import("./member.js")).n / 2;
        const ratio = { n: 2 } / (await import("./object.js")).n / 2;
        """
        names = ("ok", "loop", "block", "async", "method", "expr", "operand", "spread",
                 "catch", "optional", "member", "object")
        files = {f"dist/{name}.js": "export const n = 2;" for name in names}
        self.assertEqual(route_source(path, controls)[:2], (controls, set(files)))
        reached, _ = inspect({path: controls, **files}, path, [])
        self.assertEqual(reached, {path, *files})

    def test_missing_literal_dynamic_module_is_not_a_host_fallback(self):
        with self.assertRaisesRegex(ValueError, r"missing module dist/user\.js"):
            inspect({"dist/index.js": "import(`./user.js`)"}, "dist/index.js", [])

    def test_static_and_dynamic_names(self):
        source = """import{chat as c}from"../../script.js";import*as e from"/scripts/events.js";
        const later = import("/scripts/world-info.js"); import "./nested.js";"""
        graph, fields = inspect({"index.js": source, "nested.js": "throw Error('do not run')"}, "index.js", [])
        self.assertEqual(graph, {"index.js", "nested.js"})
        self.assertEqual(fields, {"__stScriptModule": {"chat"}, "__stWorldInfoModule": set()})

    def test_quoted_example_and_local_names(self):
        body = r"""// import {user} from '/scripts/user.js';
        const x="import('/scripts/openai.js')";
        import{custom}from"../script.js";"""
        graph, fields = inspect({"src/main.js": body, "script.js": "export const custom=3"}, "src/main.js", [])
        self.assertEqual(graph, {"src/main.js", "script.js"})
        self.assertEqual(fields, {})

    def test_unresolved_throws_without_evaluating(self):
        with self.assertRaisesRegex(ValueError, "missing module"):
            inspect({"index.js": "import './gone.js'"}, "index.js", [])

    def test_namespace_and_named_reexports(self):
        _, symbols = inspect({"index.js": """export{eventSource as bus}from"/script.js";
                           export * as macros from"/scripts/macros/macro-system.js";"""}, "index.js", [])
        self.assertEqual(symbols["__stScriptModule"], {"eventSource"})
        self.assertEqual(symbols["__stMacrosModule"], set())

    def test_external_plugin_and_same_name_are_not_host_modules(self):
        for spec in ("./user.js", "../events.js", "/scripts/extensions/third-party/demo/script.js",
                     "../../shared/script.js"):
            self.assertIsNone(host("src/main.js", spec))
        self.assertEqual(host("src/main.js", "../../../regex/engine.js"), "__stRegexModule")
        self.assertEqual(host("src/main.js", "../../../slash-commands/SlashCommandParser.js"), "__stSlashModule")

    def test_floor_module_uses_host_attachments_and_keeps_its_own_chat_file(self):
        text = ('import{appendFileContent as file}from"../../../../../chats.js";'
                'import{setFloatingPrompt as note}from"../../../../../authors-note.js";'
                'import{local}from"../chats.js";export const inspect=[file,note,local];')
        entry = "output/fragments/read.js"
        files = {entry: text, "output/chats.js": "export const local=1;"}
        reached, symbols = inspect(files, entry, [])
        self.assertEqual(reached, set(files))
        self.assertEqual(symbols, {"__stChatsModule": {"appendFileContent"},
                                   "__stAuthorsNoteModule": {"setFloatingPrompt"}})
        self.assertFalse(missing_host_names(symbols))
        for spec in ("../../../sibling/chats.js", "/server/chats.js", "../../../macros/chats.js"):
            self.assertIsNone(host(entry, spec))


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    fixtures = args.add_mutually_exclusive_group()
    fixtures.add_argument("--public", action="store_true", help="also read the two pinned public ZIPs into memory")
    fixtures.add_argument("--helper-root", type=Path, help="local directory of the Helper 4.13.0 release")
    options = args.parse_args()
    result = unittest.main(argv=[sys.argv[0]], exit=False)
    if not result.result.wasSuccessful():
        raise SystemExit(1)
    if options.public:
        for target_repo, rev in PINNED:
            print(json.dumps(public_report(target_repo, rev), sort_keys=True), flush=True)
    if options.helper_root:
        print(json.dumps(helper_report(options.helper_root), sort_keys=True), flush=True)
