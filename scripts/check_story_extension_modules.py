"""Check the module loader with inert source text. No plugin code is evaluated.

Default: synthetic fixtures, no network.
--public: read two public, immutable repositories in memory and report structure.
The JavaScript parser uses vm.SourceTextModule.dependencySpecifiers only. The
Swift pattern is read from source and mirrored in Python, not run in Foundation.
"""
import argparse
import io
import json
import posixpath
import re
import subprocess
import sys
import unittest
import zipfile
from collections import defaultdict
from pathlib import Path
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
SWIFT = (ROOT / "Sources/ReaderDomain/StoryTavernRemoteInstaller.swift").read_text(encoding="utf8")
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
    key = re.sub(r"^(?:\.\./)+|^/", "", name)
    key = key.removeprefix("scripts/")
    if "/" in key and not (key.startswith(("slash-commands/", "macros/")) or
                          key in ("util/AccountStorage.js", "extensions/regex/engine.js", "regex/engine.js")):
        return None
    if key == "lib.js" and name != "/lib.js" and not re.fullmatch(r"(?:\.\./)+lib\.js", name):
        return None
    if key == "engine.js":
        return None
    return MODULES.get(posixpath.basename(key))


def route_source(path, text):
    """Mirror the source's supported import forms. Never interpret or evaluate the text."""
    files, symbols, found = set(), defaultdict(set), set()

    def project(match):
        spec = match[1]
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
        inventory = subprocess.run(["node", "scripts/check_story_host_modules.mjs", "--surface"],
                                   cwd=ROOT, capture_output=True, check=True)
        offered = json.loads(inventory.stdout)
        missing = {k: sorted(fields[k] - set(offered.get(k, []))) for k in fields}
        return dict(repo=repo, revision=revision, version=manifest["version"], assets=len(package),
                    bytes=sum(len(read(k)) for k in package), modules=len(reached),
                    unusedJS=len(files) - len(reached), providers=len(fields), names=sum(map(len, fields.values())),
                    missingNames={k: missing[k] for k in sorted(missing) if missing[k]},
                    interceptorMentioned=any(manifest["generate_interceptor"] in files[key] for key in reached),
                    externalCodeExecuted=False, native=False)


class ImportChecks(unittest.TestCase):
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


if __name__ == "__main__":
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("--public", action="store_true", help="also read the two pinned public ZIPs into memory")
    options = args.parse_args()
    result = unittest.main(argv=[sys.argv[0]], exit=False)
    if not result.result.wasSuccessful():
        raise SystemExit(1)
    if options.public:
        for target_repo, rev in PINNED:
            print(json.dumps(public_report(target_repo, rev), sort_keys=True), flush=True)
