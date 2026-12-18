"""Reproduce the offline Tavern resources from pinned, verified npm archives.

No npm install, package scripts or source evaluation. Default to an offline comparison.
The only optional network action is downloading the exact files listed in the lock.
"""
import argparse
import base64
import hashlib
import io
import json
import posixpath
import re
import tarfile
from pathlib import Path
from urllib.request import urlopen

HERE = Path(__file__).resolve().parent
RESOURCES = HERE.parent / "App/Resources"
LOCK = json.loads((HERE / "story_tavern_libraries.lock.json").read_bytes())
CORE = "YueJingTavernCore.js"
LIBS = "YueJingTavernLib.js"
CODE = "YueJingTavernHL.js"
UI = "YueJingTavernUI.js"
TOKENS = "YueJingTavernTokens.js"
CREDITS = "YueJingTavern-LICENSE.txt"
FRAMES = "YueJingTavernFrames.json"
OUTPUTS = (CORE, LIBS, CODE, UI, TOKENS, CREDITS, FRAMES)


def verify(payload, record):
    method, digest = record["integrity"].split("-", 1)
    if method != "sha512" or base64.b64decode(digest, validate=True) != hashlib.sha512(payload).digest():
        raise ValueError(f"Integrity mismatch for {record['url']}")


def library(folder, name, record, download):
    path = folder / (name.replace("/", "--") + ".tgz")
    if not path.is_file() and download:
        url = record["url"]
        if not url.startswith("https://registry.npmjs.org/"):
            raise ValueError("Only official npm archive URLs are supported")
        with urlopen(url, timeout=60) as response:
            if response.geturl() != url:
                raise ValueError("Unexpected redirect")
            data = response.read()
        verify(data, record)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(data)
    data = path.read_bytes()
    verify(data, record)
    # No archive entry is ever extracted to the filesystem.
    with tarfile.open(fileobj=io.BytesIO(data), mode="r:gz") as tg:
        files = {member.name[8:]: tg.extractfile(member).read() for member in tg
                 if member.isfile() and member.name.startswith("package/")}
    meta = json.loads(files["package.json"])
    if (meta["name"], meta["version"]) != (name, record["version"]):
        raise ValueError(f"Unexpected package {name}")
    return files


def clean(data):
    text = data.decode("utf-8-sig").replace("\r\n", "\n")
    text = re.sub(r"(?m)^\s*//# sourceMappingURL=.*$", "", text)
    return "\n".join(line.rstrip(" \t\r") for line in text.split("\n")).strip("\n")


def license_for(name, files, mit):
    for key in ("LICENSE", "LICENSE.txt", "LICENSE.md", "LICENSE.markdown", "license", "MIT-LICENSE.txt"):
        if key in files:
            text = clean(files[key])
            if name == "dompurify":
                text = "Distributed under the Apache 2.0 option.\n" + text
            if name == "gpt-tokenizer":
                text += "\n" + clean(files["data/Unicode-LICENSE.txt"])
            return text
    if name == "seedrandom":
        return clean(files["seedrandom.js"]).split("*/", 1)[0][2:].strip()
    source = {"jquery.transit": "jquery.transit.js", "jquery-ui-touch-punch": "jquery.ui.touch-punch.js",
              "toastr": "toastr.js"}[name]
    notice = clean(files[source]).split("*/", 1)[0]
    if "MIT" not in notice:
        raise ValueError("Expected MIT header")
    return notice + "*/\n\n" + mit


def chalk_browser(files):
    """Wrap only the browser entry and its three ESM imports, with no Node polyfills."""
    def esm(path):
        return re.sub(r"(?m)^export (?=const |function |class )", "", clean(files[path]))
    ansi = esm("source/vendor/ansi-styles/index.js")
    colors = esm("source/vendor/supports-color/browser.js")
    utils = esm("source/utilities.js")
    main = esm("source/index.js")
    if "export default ansiStyles;" not in ansi or "export default supportsColor;" not in colors:
        raise ValueError("Unexpected color module")
    main = main.split("from './utilities.js';", 1)[1].split("export {", 1)[0]
    return "\n".join([
        "const ansiStyles = (()=>{", ansi.replace("export default ansiStyles;", "return ansiStyles;"), "})();",
        "const supportsColor = (()=>{", colors.replace("export default supportsColor;", "return supportsColor;"),
        "})();", utils, main, "module.exports = chalk;"
    ])


def chevrotain_browser(files):
    source = clean(files["lib/chevrotain.min.mjs"])
    def namespace(match):
        entries = []
        for pair in match[1].split(","):
            local, _, exported = pair.partition(" as ")
            if not all(re.fullmatch(r"[\w$]+", part) for part in (local, exported or local)):
                raise ValueError("Unexpected lexer export")
            entries.append((exported or local) + ":" + local)
        return "module.exports={" + ",".join(entries) + "};"
    result, count = re.subn(r"export\{([^{}]*)\};", namespace, source)
    if count != 1:
        raise ValueError("Missing Chevrotain export")
    return result


# All code stays in real functions so WKWebView can load the resources without
# eval or a CDN. Only literal, local dependencies in the pinned builds are linked.
def commonjs(files, entry):
    modules = {}
    def visit(path):
        if path in modules:
            return
        modules[path] = None
        def project(m):
            if m[2] is None:  # Full-line examples are not dependencies.
                return m[0]
            dependency = m[2]
            if dependency == "buffer":
                return "({})"  # Use the browser's atob/btoa branches.
            if dependency == "process":
                return "({env:{}})"
            if dependency == "crypto":
                return "window.crypto"  # seedrandom's getRandomValues fallback
            if not dependency.startswith("."):
                raise ValueError(f"Unlinked library {dependency} in {path}")
            key = posixpath.normpath(posixpath.join(posixpath.dirname(path), dependency))
            if key not in files:
                key += ".js"
            visit(key)
            return "require(" + json.dumps(key) + ")"
        modules[path] = re.sub(r"""(?m)^\s*//[^\r\n]*|\brequire\((['"])([^'"\r\n]+)\1\)""", project, clean(files[path]))
    visit(entry)
    return "\n".join([
        "const sources=Object.create(null), cache=Object.create(null);",
        *("sources[" + json.dumps(key) + "]=function(module,exports,require){\n" + body + "\n};"
          for key, body in modules.items()),
        "function localRequire(path) {",
        " if (cache[path]) return cache[path].exports;",
        " const item=cache[path]={exports:{}};",
        " sources[path](item, item.exports, localRequire);",
        " return item.exports;",
        "}",
        "module.exports=localRequire(" + json.dumps(entry) + ");"
    ])


def register(keys, body, result="module.exports", finish=""):
    if isinstance(keys, str):
        keys = [keys]
    return "\n".join([
        "window.__yjTavernLibraries.register(" + json.dumps(keys) + ",function(){",
        "const module={exports:{}};",
        "(function(module,exports,define){", body, "}).call(window,module,module.exports);",
        finish,
        "return " + ("{" + keys[0] + ":" + result + "}" if len(keys) == 1 else result) + ";",
        "});"
    ])


def module(name, files):
    paths = {
        "lodash": ("lodash", "lodash.min.js"),
        "fuse.js": ("Fuse", "dist/fuse.min.js"),
        "dompurify": ("DOMPurify", "dist/purify.min.js"),
        "localforage": ("localforage", "dist/localforage.nopromises.min.js"),
        "handlebars": ("Handlebars", "dist/handlebars.min.js"),
        "@adobe/css-tools": ("css", "dist/cjs/adobe-css-tools.cjs"),
        "bowser": ("Bowser", "es5.js"),
        "diff-match-patch": ("DiffMatchPatch", "index.js"),
        "@iconfu/svg-inject": ("SVGInject", "dist/svg-inject.min.js"),
        "showdown": ("showdown", "dist/showdown.min.js"),
        "moment": ("moment", "min/moment.min.js"),
        "@popperjs/core": ("Popper", "dist/umd/popper.min.js"),
        "droll": ("droll", "droll.min.js"),
        "morphdom": ("morphdom", "dist/morphdom-umd.min.js"),
        "slidetoggle": ("slideToggle", "dist/slidetoggle.js"),
        "js-sha256": ("sha256", "build/sha256.min.js"),
        "marked": ("marked", "marked.min.js"),
        "json5": ("JSON5", "dist/index.min.js"),
        "zod": ("Zod", "lib/index.umd.js"),
        "jszip": ("JSZip", "dist/jszip.min.js"),
        "dayjs": ("dayjs", "dayjs.min.js"),
        "react": ("React", "umd/react.production.min.js"),
    }
    if name in paths:
        key, path = paths[name]
        body = clean(files[path])
        if name == "localforage":
            # Use the theater's Web Storage projection (shared preferences)
            # as the default in every instance, including nested createInstance.
            drivers = "[bb.INDEXEDDB._driver,bb.WEBSQL._driver,bb.LOCALSTORAGE._driver]"
            if body.count(drivers) != 1:
                raise ValueError("Check localForage default driver order")
            return register(key, body.replace(drivers, "[bb.LOCALSTORAGE._driver]"))
        if name == "marked":
            return register(key, body, "module.exports.marked || module.exports")
        return register(key, body, "module.exports.toggle" if name == "slidetoggle" else "module.exports")
    if name == "react-dom":
        body = clean(files["umd/react-dom.production.min.js"])
        return "\n".join([
            'window.__yjTavernLibraries.register(["ReactDOM"],function(){',
            "const module={exports:{}};",
            "const require=function(id){if(id==='react')return window.React;throw new Error('Unknown dependency: '+id);};",
            "(function(module,exports,define,require){", body, "}).call(window,module,module.exports,undefined,require);",
            "return {ReactDOM:module.exports};",
            "});"
        ])
    if name == "fflate":
        # The UMD entry detects the wrapper's CommonJS module and selects
        # worker_threads. This explicit browser build uses a local Blob Worker.
        return register(["gzipSync", "gzip"], clean(files["lib/browser.cjs"]))
    if name == "chalk":
        return register("chalk", chalk_browser(files))
    if name == "chevrotain":
        return register("chevrotain", chevrotain_browser(files))
    if name == "@mozilla/readability":
        return register(["Readability", "isProbablyReaderable"], commonjs(files, "index.js"))
    key, entry = {"yaml": ("yaml", "dist/index.js"), "seedrandom": ("seedrandom", "index.js"),
                  "highlight.js": ("hljs", "lib/index.js")}[name]
    return register(key, commonjs(files, entry))


def widgets(packages, frames):
    # Scripts shipped by the underlying widget projects, not the Tavern app's
    # copies. Load these classic dependencies in an isolated document, in order.
    scripts = {
        "jquery": "dist/jquery.min.js",
        "jquery-ui-dist": "jquery-ui.min.js",
        "jquery.transit": "jquery.transit.js",
        "jquery.cookie": "jquery.cookie.js",
        "jquery-ui-touch-punch": "jquery.ui.touch-punch.min.js",
        "cropperjs": "dist/cropper.min.js",
        "jquery-cropper": "dist/jquery-cropper.min.js",
        "select2": "dist/js/select2.min.js",
        "paginationjs": "dist/pagination.min.js",
        "toolcool-color-picker": "dist/toolcool-color-picker.min.js",
        "swiped-events": "dist/swiped-events.min.js",
        "toastr": "build/toastr.min.js",
    }
    styles = {"jquery-ui-dist": "jquery-ui.min.css", "cropperjs": "dist/cropper.min.css",
              "select2": "dist/css/select2.min.css", "paginationjs": "dist/pagination.css",
              "toastr": "build/toastr.min.css"}
    def local_styles(name, path):
        def image(m):
            data = packages[name][m[1]]
            return "url(data:image/png;base64," + base64.b64encode(data).decode("ascii") + ")"
        css = clean(packages[name][path])
        css = re.sub(r'url\("?(images/[\w.-]+\.png)"?\)', image, css)
        css = re.sub(r'url\(%22images%2F([\w.-]+\.png)%22\)',
                     lambda m: image([None, "images/" + m[1]]), css)
        return css
    css = "\n".join(local_styles(k, v) for k, v in styles.items())
    icons = packages["@fortawesome/fontawesome-free"]
    icon_css = clean(icons["css/all.min.css"])
    # Keep the 4/5/6 family aliases. WOFF2 works on the whole deployment target.
    icon_css = re.sub(r',url\(\.\./webfonts/[^)]+\.ttf\) format\("truetype"\)', '', icon_css)
    woff2 = {k.split("/")[-1]: base64.b64encode(v).decode("ascii")
             for k, v in icons.items() if k.startswith("webfonts/") and k.endswith(".woff2")}
    paths = set(re.findall(r'url\(\.\./webfonts/([^)]+)\)', icon_css))
    if paths != set(woff2) or len(woff2) != 4:
        raise ValueError("Unexpected icon font inventory")
    # These unmodified browser globals also work in a Blob/srcdoc realm,
    # where parent jQuery would select the wrong document.
    for key, name, path in [
        ("jquery", "jquery", scripts["jquery"]),
        ("jquery-ui", "jquery-ui-dist", scripts["jquery-ui-dist"]),
        ("touch", "jquery-ui-touch-punch", scripts["jquery-ui-touch-punch"]),
        ("vue", "vue", "dist/vue.runtime.global.prod.js"),
        ("vue-router", "vue-router", "dist/vue-router.global.prod.js"),
    ]:
        frames[key + ".js"] = clean(packages[name][path])
    frames["frame-console.js"] = (HERE / "story_tavern_frame_console.js").read_text("utf-8")
    # A subdocument has no shared JavaScript intrinsics with its parent.
    frames["vue.js"] = (HERE / "story_tavern_compat.js").read_text("utf-8") + "\n" + frames["vue.js"]
    frames["jquery-ui.css"] = local_styles("jquery-ui-dist", styles["jquery-ui-dist"])
    frames["fontawesome.css"] = re.sub(r'url\(\.\./webfonts/([^)]+)\)',
        lambda match: "url(data:font/woff2;base64," + woff2[match[1]] + ")", icon_css)
    parts = []
    for name, path in scripts.items():
        code = clean(packages[name][path])
        if name == "jquery.cookie":
            # Bind the legacy format to a page-local jar, never to HTTP cookies.
            code = code.replace("document.cookie", "jar.cookie")
        parts.extend([f"// {name}", "(function(module,exports,define){", code, "}).call(window);"])
    adapter = (HERE / "story_tavern_widgets.js").read_text("utf8")
    return (adapter.replace("/*__icons__*/''", json.dumps(icon_css))
            .replace("/*__fonts__*/{}", json.dumps(woff2, sort_keys=True))
            .replace("/*__classic__*/", "\n".join(parts))
            .replace("/*__css__*/''", json.dumps(css)))


def prepare(folder, download=False):
    sources = {key: ["// Generated by scripts/build_story_libraries.py. See YueJingTavern-LICENSE.txt."]
               for key in (CORE, LIBS, CODE, UI, TOKENS)}
    for script in ("story_tavern_compat.js", "story_tavern_library_loader.js"):
        sources[CORE].append((HERE / script).read_text("utf-8"))
    notices = ["YueJing offline Tavern libraries",
               "Versions and original package archives are pinned in scripts/story_tavern_libraries.lock.json.",
               "Modified for offline browser use: local module wrappers, style assets,",
               "browser exports and Web Storage driver defaults. See scripts/build_story_libraries.py."]
    ui = {}
    for name, record in LOCK["packages"].items():
        files = library(folder, name, record, download)
        if record["group"] == "tokenizer":
            # Isolate BPE ranks from inline pages. No vocabulary is decoded until
            # a plugin explicitly asks the host for its associated tokenizer.
            sources[TOKENS].append("window.__yjTokenizers = Object.create(null);")
            for key in ("r50k_base", "cl100k_base", "o200k_base"):
                sources[TOKENS].extend([
                    "Object.defineProperty(window.__yjTokenizers," + json.dumps(key) + ",{configurable:true,get(){",
                    "const module={exports:{}};",
                    commonjs(files, "cjs/encoding/" + key + ".js"),
                    "Object.defineProperty(this," + json.dumps(key) + ",{value:module.exports});",
                    "return module.exports; }});"
                ])
        elif record["group"] in ("ui", "frames"):
            ui[name] = files
            if name == "vue":
                # Also expose Vue 3 globally on the main document for preset consoles.
                vue_body = clean(files["dist/vue.global.prod.js"])
                sources[LIBS].extend([
                    "// vue " + record["version"],
                    'window.__yjTavernLibraries.register(["Vue"],function(){',
                    vue_body,
                    "return {Vue:Vue};",
                    "});"
                ])
        else:
            resource = {"lodash": CORE, "highlight.js": CODE}.get(name, LIBS)
            sources[resource].extend(["// " + name + " " + record["version"], module(name, files)])
        notices.extend([f"\n==== {name} {record['version']} ====\n{record['url']}", (name, files)])
    frames = {}
    sources[UI].append(widgets(ui, frames))
    sources[FRAMES] = [json.dumps(frames, ensure_ascii=False, sort_keys=True, separators=(",", ":"))]
    mit = clean(ui["jquery"]["LICENSE.txt"]).split("\n\n", 1)[1]
    sources[CREDITS] = [row if isinstance(row, str) else license_for(*row, mit) for row in notices]
    return {key: ("\n".join(items).rstrip() + "\n").encode("utf-8") for key, items in sources.items()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archives", type=Path, required=True)
    parser.add_argument("--download", action="store_true", help="Fetch missing pinned archives into --archives")
    parser.add_argument("--write", action="store_true", help="Update the bundled resources and digest index")
    args = parser.parse_args()
    outputs = prepare(args.archives, args.download)
    index = {key: hashlib.sha256(data).hexdigest() for key, data in outputs.items()}
    if args.write:
        for key, data in outputs.items():
            (RESOURCES / key).write_bytes(data)
        LOCK["sha256"] = index
        (HERE / "story_tavern_libraries.lock.json").write_text(json.dumps(LOCK, indent=2) + "\n", "utf8", newline="\n")
    if index != LOCK["sha256"] or any((RESOURCES / k).read_bytes() != data for k, data in outputs.items()):
        raise ValueError("Bundled Tavern resources differ from the pinned archives")
    print("Verified", len(LOCK["packages"]), "packages,", len(outputs), "resources")


if __name__ == "__main__":
    main()
