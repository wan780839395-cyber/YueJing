"""Offline checks. --browser runs our own page against bundled libraries only.
--reference-root reads the pinned SillyTavern files as data, never executes them.
"""
import argparse
import hashlib
import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from build_story_libraries import HERE, RESOURCES, CORE, CODE, CREDITS, FRAMES, LIBS, LOCK, TOKENS, UI, OUTPUTS, verify

ROOT = HERE.parent
APP = ROOT / "App/Story"
REFERENCE = json.loads((HERE / "story_tavern_context.json").read_bytes())


class TavernLibraries(unittest.TestCase):
    def test_digest_index_matches_all_resources(self):
        self.assertEqual(set(OUTPUTS), set(LOCK["sha256"]))
        self.assertEqual(len(LOCK["packages"]), 39)
        for name, signature in LOCK["sha256"].items():
            path = RESOURCES / name
            self.assertEqual(hashlib.sha256(path.read_bytes()).hexdigest(), signature, name)
            if name.endswith(".js"):
                subprocess.run(["node", "--check", str(path)], check=True)

    def test_all_archives_are_pinned_with_notices(self):
        legal = (RESOURCES / CREDITS).read_text(encoding="utf8")
        for package, info in LOCK["packages"].items():
            self.assertIn(f"{package} {info['version']} ====", legal, package)
            self.assertTrue(info["url"].startswith("https://registry.npmjs.org/"))
            self.assertTrue(info["integrity"].startswith("sha512-"))
            with self.assertRaisesRegex(ValueError, "Integrity mismatch"):
                verify(b"truncated", info)

    def test_frame_distribution_map_matches_browser_resources(self):
        swift = (ROOT / "Sources/ReaderDomain/StoryTavernFrameLibrary.swift").read_text(encoding="utf8")
        fixed = dict(re.findall(r'"([@./\w-]+)": "([.\w-]+)"', swift))
        resources = json.loads((RESOURCES / FRAMES).read_bytes())
        self.assertEqual(len(fixed), 8)
        self.assertEqual(set(fixed.values()), set(resources))
        for path, text in resources.items():
            self.assertNotIn("../webfonts/", text)
            self.assertTrue(text.strip(), path)
            if path.endswith(".css"):
                for url in re.findall(r"url\(([^)]+)\)", text):
                    self.assertTrue(url.strip(' \t"\'').startswith("data:"), f"External CSS asset in {path}")
            else:
                subprocess.run(["node", "--check"], input=text.encode("utf8"), check=True)

    def test_project_includes_offline_resources(self):
        self.assertRegex((ROOT / "project.yml").read_text(encoding="utf8"),
                         r"path: App/Resources\s+buildPhase: resources")
        builtin = (APP / "StoryTavernBuiltins.swift").read_text(encoding="utf8")
        for name in (CORE, LIBS, CODE, UI, TOKENS):
            self.assertIn('"' + Path(name).stem + '"', builtin)
        self.assertIn(".atDocumentStart", builtin)
        self.assertNotIn("URLSession", builtin)

    def test_preset_review_matches_the_live_surface(self):
        domain = ROOT / "Sources/ReaderDomain"
        source = (domain / "StoryPresetScriptScan.swift").read_text(encoding="utf8")
        checks = (HERE / "check_story_context_surface.mjs").read_text(encoding="utf8")
        data = checks.split("const dataFields=new Set((")[1].split(").split(")[0]
        values = set("".join(re.findall(r"'([^']*)'", data)).split())
        methods = source.split("private static let scopedMethods:")[1].split("var methods =")[0]
        fields = " ".join(re.findall(r'\(\.\w+, "([\w ]+)"\)', methods)).split()
        self.assertEqual(len(fields), 108)
        self.assertEqual(set(fields), set(REFERENCE["fields"]) - values)
        products = (domain / "StoryTavernRemoteInstaller.swift").read_text(encoding="utf8")
        self.assertEqual(set(re.findall(r'"(__st\w+Module)"', products)),
                         set(re.findall(r'"(__st\w+Module)"', source)))
        events = source.split("private static let eventTypes:")[1].split("]")[0]
        self.assertEqual(len(set(re.findall(r'"(\w+)"', events))), 104)
        self.assertIn("StoryPresetLibraryHints(names: scan.libraryNames)",
                      (APP / "StoryPresetDependencyPanel.swift").read_text(encoding="utf8"))
        self.assertIn('Bundle.main.url(forResource: "YueJingTavern-LICENSE", withExtension: "txt")',
                      (ROOT / "App/Library/LibraryExploreSettings.swift").read_text(encoding="utf8"))

    def test_each_story_host_uses_builtins(self):
        for name in ("StoryGameplayEnhancementSheets", "StoryPersistentWebHost", "StoryHTMLBlockWebView"):
            swift = (APP / (name + ".swift")).read_text(encoding="utf8")
            self.assertIn("StoryTavernBuiltins.prepare(", swift, name)
            self.assertIn("StoryTavernBuiltins.install(", swift, name)
            if name == "StoryHTMLBlockWebView":
                self.assertIn("StoryTavernBuiltins.prepare(inline: true)", swift)

    def test_release_checks_actual_copies_and_rejects_incomplete_sets(self):
        from validate_task3 import validate_tavern_resources
        with tempfile.TemporaryDirectory() as folder:
            dest = Path(folder)
            for name in OUTPUTS:
                shutil.copyfile(RESOURCES / name, dest / name)
            self.assertEqual(validate_tavern_resources(dest), LOCK["sha256"])
            for name in OUTPUTS:
                with (dest / name).open("ab") as file:
                    file.write(b"changed")
                with self.assertRaisesRegex(ValueError, "Missing or changed"):
                    validate_tavern_resources(dest)
                shutil.copyfile(RESOURCES / name, dest / name)
            (dest / CREDITS).unlink()
            with self.assertRaisesRegex(ValueError, "Missing or changed"):
                validate_tavern_resources(dest)

    def test_manifest_pins_both_inventory_and_build(self):
        self.assertEqual(REFERENCE["revision"], LOCK["sillytavern"]["revision"])
        self.assertEqual(REFERENCE["version"], LOCK["sillytavern"]["version"])
        self.assertEqual(len(set(REFERENCE["libraries"])), 25)
        self.assertEqual(len(set(REFERENCE["fields"])), 146)
        self.assertEqual(len([item for item in LOCK["packages"].values() if item["group"] == "lib"]), 23)


def check_reference(root):
    def read(path, signature):
        data = (root / path).read_bytes()
        if hashlib.sha256(data).hexdigest() != signature:
            raise ValueError(f"Unexpected pinned reference bytes: {path}")
        return data.decode("utf8")

    context = read(REFERENCE["path"], REFERENCE["sha256"]).split("    return {", 1)[1]
    if re.findall(r"^        (\w+)[,:]", context, re.M) != REFERENCE["fields"]:
        raise ValueError("Context surface changed")
    for section, names in (("swipe", "swipe"), ("local", "variables"), ("global", "variables")):
        subset = context.split(section + ": {", 1)[1].split("}", 1)[0]
        if re.findall(r"^\s+(\w+):", subset, re.M) != REFERENCE[names]:
            raise ValueError("Nested field set changed for " + section)
    library = read("public/lib.js", "df877daae2d037af354ceaa47a2f17ceedd43f697502a1241e757a831bc33a7e")
    keys = re.findall(r"^\s+(\w+),", library.split("export {", 1)[1], re.M)
    if keys != REFERENCE["libraries"]:
        raise ValueError("Shared exports changed")
    package_lock = json.loads(read("package-lock.json", "a295d25687263c7807018119333eeb93d22c531f998a753a76f8613b09af1877"))
    for name, item in LOCK["packages"].items():
        if item["group"] != "lib":
            continue
        record = package_lock["packages"]["node_modules/" + name]
        if (item["version"], item["integrity"]) != (record["version"], record["integrity"]):
            raise ValueError(f"Reference package changed: {name}")
    print("Verified pinned reference 146 context fields, nested groups, 25 exports and 23 library packages")


def browser_test(browser, inline):
    """Use a disposable, offline profile. Do not use the user's regular browser session."""
    with tempfile.TemporaryDirectory(prefix="yj-tavern-browser-", ignore_cleanup_errors=True) as scratch:
        directory = Path(scratch)
        modules = [RESOURCES / name for name in (CORE, LIBS, CODE, UI)]
        if inline:
            bridge = subprocess.check_output(["node", str(HERE / "check_story_inline_html.mjs"), "--bridge-source"],
                                             encoding="utf8")
            js = directory / "inline.js"
            js.write_text("""window.__yjInlineMount = 'card-1';
window.__inlineMessages = [];
window.webkit = {messageHandlers: {yjSTscript: {postMessage(message) {
    window.__inlineMessages.push(message);
    const value = message.form?.variableReceipt ? 'ok' : message.form?.value ?? '';
    queueMicrotask(() => window.__yjResolveSTscript(message.id, value));
}}}};
""" + bridge, encoding="utf8")
            modules.append(js)
        else:
            modules.append(RESOURCES / TOKENS)
            swift = (APP / "StoryTavernBrowserRuntime.swift").read_text(encoding="utf8")
            runtime = swift.split('static let javascript = #"""', 1)[1].split('"""#', 1)[0]
            gp = (APP / "StoryGameplayEnhancementSheets.swift").read_text(encoding="utf8")
            literal = gp.split("static func jQueryShimJS() -> String {", 1)[1].split('"""')[1]
            shim = re.sub(r'\\\\|\\n|\\r|\\t|\\"', lambda m: json.loads('"' + m[0] + '"'), literal)
            # Exercise the production standalone loader. A prepared blob in
            # this fixture would bypass the HTTPS panel's URL selection.
            builtins = (APP / "StoryTavernBuiltins.swift").read_text(encoding="utf8")
            loader = builtins.split("func classicLoader()", 1)[1].split('"""', 2)[1]
            placeholder = r"\(String(decoding: data, as: UTF8.self))"
            if loader.count(placeholder) != 1:
                raise ValueError("Missing standalone classic script table")
            frames = json.loads((RESOURCES / FRAMES).read_bytes())
            manifest = {"yuejing-st://builtin/v1/" + name: text for name, text in frames.items() if name.endswith(".js")}
            loader = loader.replace(placeholder, json.dumps(manifest))
            for name, src in (("classic-loader", loader), ("jquery-shim", shim), ("runtime", runtime)):
                js = directory / (name + ".js")
                js.write_text(src, encoding="utf8")
                modules.append(js)
            modules.append(HERE / "story_tavern_context_fixture.js")
            assets = directory / "frames.js"
            assets.write_bytes(b"window.__fixtureAssets=" + (RESOURCES / FRAMES).read_bytes() + b";")
            modules.append(assets)
        page = directory / "test.html"
        config = {"__libNames": REFERENCE["libraries"], "__lockLodash": LOCK["packages"]["lodash"]["version"],
                  "__inline": inline, "__probe": {"checks": 0, "uncaught": [], "done": False}}
        if not inline:
            config["__helperModules"] = REFERENCE["helper"]["modules"]
        policy = ("default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval' 'self' blob:; "
                  "media-src data:; img-src data: blob:; connect-src 'none'; worker-src blob:; "
                  "font-src data:; frame-src about: blob: data:; style-src 'unsafe-inline' blob:; base-uri 'none'")
        if inline:
            policy = "default-src 'none'; script-src 'unsafe-inline' 'self'; style-src 'unsafe-inline'; img-src data:; font-src data:; base-uri 'none'"
        header = """<script>
        window.onerror=(m,u,l)=>__probe.uncaught.push([String(m),String(u).split('/').at(-1),l]);
        window.onunhandledrejection=e=>__probe.uncaught.push(['promise',String(e.reason)]);
        document.addEventListener('securitypolicyviolation',e=>__probe.uncaught.push(['CSP',e.violatedDirective]));
        </script>"""
        def fixture(index, path):
            name = f"fixture-{index}.js"
            shutil.copyfile(path, directory / name)
            return name
        scripts = ''.join(f'<script src="{fixture(i, path)}"></script>\n' for i, path in enumerate(modules))
        test_js = fixture(len(modules), HERE / "check_story_browser_libraries.js")
        page.write_text('<!doctype html><html><head><meta charset="utf-8">'
                        f'<meta http-equiv="Content-Security-Policy" content="{policy}">'
                        f'<script>Object.assign(window,{json.dumps(config)});</script>' + header + scripts +
                        '</head><body><pre id="result"></pre>'
                        f'<script src="{test_js}"></script></body></html>', encoding="utf8")
        return probe(browser, directory, "inline" if inline else "panel")


def browser_host(browser, mode):
    with tempfile.TemporaryDirectory(prefix="yj-host-browser-", ignore_cleanup_errors=True) as scratch:
        directory = Path(scratch)
        html = subprocess.check_output(["node", str(HERE / "check_story_helper_replacement.mjs"),
                                        "--document", mode]).decode("utf8")
        if html.count("Content-Security-Policy") != 1 or html.count("</script>") != (2 if mode == "manual" else 1):
            raise ValueError("Unexpected host document boundaries")
        setup = {"__mode": mode, "__manual": mode == "manual", "__contract": REFERENCE,
                 "__lockLodash": LOCK["packages"]["lodash"]["version"],
                 "__probe": {"checks": 0, "uncaught": [], "done": False}}
        browser_scripts = """<script>
          window.onerror=(m,u,l)=>__probe.uncaught.push([String(m),String(u).split('/').at(-1),l]);
          window.onunhandledrejection=e=>__probe.uncaught.push(['promise',String(e.reason)]);
          document.addEventListener('securitypolicyviolation',e=>__probe.uncaught.push(['CSP',e.violatedDirective]));
        </script>"""
        # WKUserScripts are present before the app's own CSP and script tags.
        # Only the synthetic native interface is provided here. CSP is unchanged.
        scripts = [RESOURCES / name for name in (CORE, LIBS, CODE, UI, TOKENS)]
        scripts.append(HERE / "story_tavern_real_page_probe.js")
        for index, path in enumerate(scripts):
            shutil.copyfile(path, directory / f"fixture-{index}.js")
            browser_scripts += f'<script src="fixture-{index}.js"></script>'
        init = '<meta charset="utf-8"><script>Object.assign(window,' + json.dumps(setup) + ');</script>'
        (directory / "test.html").write_text(html.replace("<head>", "<head>" + init + browser_scripts, 1),
                                              encoding="utf8")
        return probe(browser, directory, mode)


def probe(browser, directory, kind):
    cmd = ["node", str(HERE / "story_tavern_browser_runner.mjs"), str(browser.resolve()), str(directory)]
    out = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=55,
                         creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    if out.returncode or not out.stdout:
        failure = out.stderr.decode("utf8", errors="replace")[:900]
        raise RuntimeError(f"No completed browser report, exit {out.returncode}, page={kind}, {failure}")
    result = json.loads(out.stdout)
    if not result["done"] or result.get("error") or result["uncaught"] or result["externalRequests"] or not result["checks"]:
        raise RuntimeError(str(result).replace(directory.as_uri(), "local")[:1000])
    return result["checks"]

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--reference-root", type=Path)
    parser.add_argument("--browser", type=Path, help="path to installed Chromium-based browser")
    args = parser.parse_args()
    if not unittest.main(argv=[sys.argv[0]], exit=False).result.wasSuccessful():
        raise SystemExit(1)
    if args.reference_root:
        check_reference(args.reference_root)
    if args.browser:
        card = browser_test(args.browser, inline=True)
        panel = browser_test(args.browser, inline=False)
        print(f"BROWSER_LIBRARY_CHECKS inline={card} panel={panel} native=0 plugins=0 model=0", flush=True)
        for mode in ("resident", "manual"):
            count = browser_host(args.browser, mode)
            print(f"BROWSER_HOST_CHECKS {mode}={count} external=0 native=0 plugins=0 model=0", flush=True)
