"""Optional local browser check of the synthetic WebKit scenarios. No plugin downloads or accounts."""
from pathlib import Path
import argparse
import html
import json
import os
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def source(path):
    return (ROOT / path).read_text(encoding="utf-8-sig")


def extract(text, start, end):
    return text.split(start, 1)[1].split(end, 1)[0]


def settings_fixture():
    """Exercise the exact synthetic plugin installed by the simulator fixture."""
    fixture = extract(source("App/Testing/ReadingUITestFixture.swift"), "func seedSettingsPlugin(", "func seedCinemaEvidence(")
    script = extract(fixture, 'scriptSource: #"""', '"""#')
    return """
    step='UI fixture installation';
    await window.__yjHostDOMReady;
    context.extensionSettings=window.__testPreferences || {};
    const saves=[], flushes=[];
    context.saveSettingsDebounced=()=>saves.push({wrenLamp:context.extensionSettings.wrenLamp,wrenSail:context.extensionSettings.wrenSail,shoreNote:context.extensionSettings.shoreNote});
    const plugin='yj-settings-wren';
    const runtime=install({automatic:false,flushSettingsStorage:()=>flushes.push(localStorage.getItem('panelVisits'))},
                          [],[{id:plugin,name:'苇岸',source:%s}]);
    await runtime.boot();
    await window.__yjFlushDocumentReady();
    runtime.setPanelPresented(true);
    const query=async edit=>JSON.parse(await window.__yjPluginForm(JSON.stringify({plugin,edit})));
    let form=await query();
    const field=title=>form.rows.find(row=>row.title===title);
    const lamp='显示岸灯', wave='本页波纹', note='沿岸留言';
    check(form.state==='ready' && form.rows.length===4 && field(note)?.kind==='text' && form.tabs.length===2 &&
          form.tabs[0].selected && form.tabs[1].title==='小岛' && field('显示远帆').tab===form.tabs[1].id &&
          [lamp,wave].every(title=>field(title)?.kind==='toggle'),'both real form labels');
    check(field(wave).values[0]==='0' && saves.length===0 && flushes.length===0,'passive read did not save');
    if(window.__testPreferences) {
      check(field(lamp).values[0]==='1' && field(note).values[0]==='ferry' && field('显示远帆').values[0]==='1','only saved preferences restored');
    } else {
      check(field(lamp).values[0]==='0','new lamp starts off');
      for(const title of [wave,lamp]) {
        const row=field(title);
        form=await query({id:row.id,revision:row.revision,values:['1']});
        check(form.result==='applied' && field(title).values[0]==='1','read changed field '+title);
        if(title===wave)check(flushes.length===1 && flushes[0]==='1' && saves.length===0,
                              'unrelated storage is not a preference save');
      }
      check(flushes.length===2 && saves.length===1 && saves[0].wrenLamp===true,'only the lamp invoked save');
      const original=field(note);
      for(let attempt=1;attempt<=3;attempt++) {
        form=await query({id:original.id,revision:original.revision,values:['ferry']});
        check(field(wave).note==='留言提交 '+attempt+' 次','one submission per click '+attempt);
        if(attempt<3) {
          check(form.result==='refused' && field(note).values[0]==='' && saves.length===1,'veto and async failure retain old value');
          if(attempt===2) {
            runtime.pauseSettings();
            runtime.setPanelPresented(true);
            runtime.revealSettings(plugin);
            runtime.setPanelPresented(false);
          }
          form=await query();
          check(field(note).id===original.id && field(note).revision===original.revision &&
                flushes.length===attempt+2 && saves.length===1,'reread or panel switch keeps the same draft without replay');
        }
      }
      check(form.result==='applied' && field(note).values[0]==='ferry' && saves.length===2,'explicit retry saved');
      form=await query({id:original.id,revision:original.revision,values:['late']});
      check(form.result==='stale' && saves.length===2 && field(wave).note==='留言提交 3 次','old edit cannot overwrite success');
      const sail=field('显示远帆');
      form=await query({id:sail.id,revision:sail.revision,values:['1']});
      check(form.result==='applied' && saves.length===3 && saves[2].wrenSail && form.tabs[0].selected,
            'inactive page edit persisted without clicking its tab');
    }
    check(calls===0,'form never asked for a model');
    window.__fixtureReceipt=JSON.stringify(saves.at(-1) || {});
    runtime.stopSettings();
    """ % json.dumps(script, ensure_ascii=True)


def page(scenario, persisted=None):
    suite = source("Tests/YueJingHostTests/StoryTavernBrowserTests.swift")
    shell = extract(suite, 'let document = """\n        <!doctype html>', '\n        """')
    runtime = extract(source("App/Story/StoryTavernBrowserRuntime.swift"), 'static let javascript = #"""', '"""#')
    # The Swift literal is a plain multiline string. Only Swift escape sequences are unquoted.
    shim = source("App/Story/StoryGameplayEnhancementSheets.swift").split(
        'static func jQueryShimJS() -> String {', 1)[1].split('"""')[1]
    shim = re.sub(r'\\\\|\\n|\\r|\\t|\\"', lambda m: json.loads('"' + m[0] + '"'), shim)
    script = settings_fixture() if scenario == "settingsFixture" else extract(
        suite, 'private static let ' + scenario + ' = #"""', '"""#')
    setup = """<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline'; connect-src 'none'">
    <script>
    window.webkit={messageHandlers:{testReceipt:{postMessage(value){document.title=value;}}}};
    window.onerror=(msg,source,line)=>{document.title='JS error '+line+' '+msg;};
    </script>"""
    shell = re.sub(r'\\\(StoryTavernBrowserRuntime.networkPolicy[^\n]+', lambda _: setup, shell, count=1)
    shell = shell.replace(r'\(panelSource)', shim).replace(r'\(StoryTavernBrowserRuntime.javascript)', runtime)
    if persisted is not None:
        script = 'window.__testPreferences=' + json.dumps(persisted, ensure_ascii=True) + ';' + script
    if scenario == "pluginForms":
        shell = shell.replace("testReceipt.postMessage('ok')",
                              "testReceipt.postMessage(JSON.stringify({sparrow:window.__yjExtensionPreferences().sparrow}))")
    if scenario == "settingsFixture" and persisted is None:
        shell = shell.replace("testReceipt.postMessage('ok')", "testReceipt.postMessage(window.__fixtureReceipt)")
    return '<!doctype html>' + shell.replace(r'\(scenario)', script)


def browser():
    for name in ("chromium", "chromium-browser", "google-chrome", "chrome", "msedge"):
        if path := shutil.which(name):
            return path
    for base, tail in (("ProgramFiles", "Google/Chrome/Application/chrome.exe"),
                       ("ProgramFiles(x86)", "Microsoft/Edge/Application/msedge.exe")):
        if base in os.environ and (path := Path(os.environ[base]) / tail).is_file():
            return str(path)
    raise SystemExit("Provide an existing Chromium executable with --browser.")


def measure_panel(executable, folder):
    """The optional local release contributes CSS only. Use a synthetic setting and no extension code."""
    import hashlib
    css = (folder / "dist/index.css").read_bytes()
    if hashlib.sha256(css).hexdigest() != "2b4c65de51af2393410b0a5e92bfc22f43f1f0615ede84b148698bc922094713":
        raise SystemExit("Expected the checked 4.13.0 panel stylesheet for this comparison.")
    host = source("App/Story/StoryGameplayEnhancementSheets.swift")
    styles = extract(host, "/* Keep the stock panel operable", "'#extensions_settings .inline-drawer,")
    additions = " ".join(re.findall(r"^\s*'([^']*)',\s*$", styles, re.M))
    widgets = source("App/Resources/YueJingTavernUI.js")
    start = widgets.index('style.textContent = "') + len('style.textContent = ')
    widget_css = json.JSONDecoder().raw_decode(widgets[start:])[0]
    icons = json.loads(source("App/Resources/YueJingTavernFrames.json"))["fontawesome.css"]
    head = """<!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; font-src data:; connect-src 'none'">"""
    head += f'<style>{widget_css}</style><style data-yj-tavern="icons">{icons}</style><style>{css.decode("utf-8")}</style>'
    sample = """
    <div id="extensions_settings"><div class="TH-custom-tailwind">
    <div class="flex w-full items-center justify-between"><span>合成选项</span>
    <div class="flex-none shrink-0"><div class="relative inline-block h-1 w-2">
    <input id="fixture" type="checkbox" class="peer sr-only"><label for="fixture"
    class="absolute inset-0 rounded-full bg-gray-300 after:absolute after:content-[''] after:h-0.75 after:w-0.75"></label>
    </div></div></div><i class="fa-solid fa-toggle-off"></i></div></div>
    <script>
    const label=document.querySelector('label'), icon=document.querySelector('i');
    const rect=label.getBoundingClientRect();
    const target=document.elementFromPoint(rect.left+rect.width/2,rect.top+rect.height/2);
    if(target===label)target.click();
    document.fonts.ready.then(()=>document.title=JSON.stringify({
      width:rect.width,height:rect.height,clicked:document.querySelector('input').checked,
      glyph:getComputedStyle(icon,'::before').content,iconWidth:icon.getBoundingClientRect().width
    }));
    </script>"""
    before, after = [json.loads(run(executable, head + "<style>" + extra + "</style>" + sample))
                     for extra in ("", additions)]
    print("Local panel CSS, before / after", before, after)
    if before["clicked"] or not after["clicked"] or min(after["height"], after["width"], after["iconWidth"]) <= 0:
        raise SystemExit("Expected a collapsed control followed by a reachable switch.")
    if before["glyph"] != after["glyph"]:
        raise SystemExit("A working icon was replaced.")


def run(executable, markup):
    with tempfile.TemporaryDirectory(prefix="yj-settings-") as directory:
        base = Path(directory)
        document = base / "synthetic.html"
        document.write_text(markup, encoding="utf-8")
        result = subprocess.run([
            executable, "--headless=new", "--disable-gpu", "--disable-background-networking",
            "--disable-component-update", "--disable-sync", "--no-first-run", "--no-default-browser-check",
            "--host-resolver-rules=MAP * ~NOTFOUND", "--user-data-dir=" + str(base / "profile"),
            "--window-size=390,844", "--virtual-time-budget=5000", "--dump-dom", document.as_uri()
        ], capture_output=True, timeout=45, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        title = re.search(r"<title>(.*?)</title>", result.stdout.decode("utf-8", errors="replace"), re.S)
        if result.returncode or not title:
            raise SystemExit("No browser receipt for synthetic settings.")
        return html.unescape(title[1])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--browser")
    parser.add_argument("--helper-root", type=Path, help="optional local 4.13.0 release, CSS comparison only")
    args = parser.parse_args()
    executable = args.browser or browser()
    # Keep the same projection on a fresh browser profile. Native storage is tested separately.
    saved = run(executable, page("pluginForms"))
    if not saved.startswith("{"):
        raise SystemExit("Synthetic plugin form failed: " + saved)
    preferences = json.loads(saved)
    if preferences != {"sparrow": {"enabled": False, "mode": "loud"}}:
        raise SystemExit("The original panel did not save its last selection.")
    print("pluginForms · ok")
    scenarios = ("restoredForms", "declaredForms", "interleavedForms", "tabbedForms", "changingPrivacy",
                 "cachedHelper", "authorPanelNavigation")
    for scenario in scenarios:
        receipt = run(executable, page(scenario, preferences if scenario == "restoredForms" else None))
        print(f"{scenario} · {receipt}")
        if receipt != "ok":
            raise SystemExit("Synthetic plugin settings failed")
    saved = run(executable, page("settingsFixture"))
    if not saved.startswith("{") or json.loads(saved) != {"wrenLamp": True, "shoreNote": "ferry", "wrenSail": True}:
        raise SystemExit("Simulator fixture form failed: " + saved)
    print("settingsFixture · ok")
    receipt = run(executable, page("settingsFixture", json.loads(saved)))
    if receipt != "ok":
        raise SystemExit("Fresh fixture document failed: " + receipt)
    print("settingsFixture reopened · ok")
    if args.helper_root:
        measure_panel(executable, args.helper_root)
    print(f"OFFLINE_PLUGIN_SETTINGS scenarios={len(scenarios) + 3} synthetic=1 native=0 network=0")


if __name__ == "__main__":
    main()
