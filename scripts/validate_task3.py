"""Evidence gates for the one-shot Task 3 native workflow; never repairs build output."""

import hashlib
import json
import math
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import subprocess
import sys
import zipfile

import task3_test_inventory as inventory
ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "artifacts/task3"
APP = ROOT / "build/DerivedData/Build/Products/Release-iphoneos/YueJing.app"
RESOLVED = ROOT / "YueJing.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"


def require(condition, message):
    if not condition:
        raise ValueError(message)


def run(args):
    return subprocess.check_output(args, text=True, stderr=subprocess.STDOUT, timeout=90).strip()


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def report(name, value):
    OUT.mkdir(parents=True, exist_ok=True)
    with (OUT / name).open("x", encoding="utf-8") as output:
        json.dump(value, output, indent=2)
        output.write("\n")
    print(json.dumps(value, indent=2))


def select_simulator():
    require(platform.machine() == "arm64", "This batch requires the standard arm64 runner")
    devices = json.loads((OUT / "devices.json").read_text())["devices"]
    runtimes = json.loads((OUT / "runtimes.json").read_text())["runtimes"]
    sdk = run(["xcrun", "--sdk", "iphonesimulator", "--show-sdk-version"])

    def version(value):
        return tuple((list(map(int, value.split("."))) + [0, 0, 0])[:3])

    choices = []
    for runtime in runtimes:
        if not runtime.get("isAvailable") or not runtime["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):
            continue
        if not version("16.6") <= version(runtime["version"]) <= version(sdk):
            continue
        if runtime.get("supportedArchitectures") and "arm64" not in runtime["supportedArchitectures"]:
            continue
        for device in devices.get(runtime["identifier"], []):
            if device.get("isAvailable") and device["name"].startswith("iPhone"):
                choices.append((version(runtime["version"]), device["name"], runtime, device))
    require(choices, "No installed supported iPhone simulator; do not install a runtime")
    _, _, runtime, device = max(choices, key=lambda item: (item[0], item[1]))
    report("simulator-selection.json", dict(device_name=device["name"], udid=device["udid"],
           runtime=runtime["name"], runtime_version=runtime["version"], sdk=sdk,
           architecture="arm64", physical_device=False))
    with open(os.environ["GITHUB_ENV"], "a", encoding="utf-8") as output:
        output.write("SIMULATOR_UDID=" + device["udid"] + "\n")


def resolved():
    pins = json.loads(RESOLVED.read_text())["pins"]
    from check_epub_batch import validate_checkouts
    packages = validate_checkouts(pins, ROOT)
    shutil.copyfile(RESOLVED, OUT / "Package.resolved")
    # Keep the legacy GRDB fields for readers of old receipts, with an explicit exact-two closure.
    report("dependency-resolution.json", {**packages["grdb.swift"], "packages": packages})


def grdb_checkout():
    choices = [path for path in (ROOT / "build/SourcePackages/checkouts").iterdir()
               if path.name.lower() == "grdb.swift"]
    require(len(choices) == 1, "Expected exactly one resolved GRDB checkout")
    return choices[0]


def settings():
    selected = {}
    keys = ["PRODUCT_TYPE", "SWIFT_VERSION", "SWIFT_STRICT_CONCURRENCY", "IPHONEOS_DEPLOYMENT_TARGET",
            "TEST_HOST", "BUNDLE_LOADER", "TEST_TARGET_NAME"]
    for target in ("TXTCoreTests", "ReaderDomainTests"):
        result = subprocess.run(["xcodebuild", "-project", "YueJing.xcodeproj", "-target", target,
            "-configuration", "Debug", "-sdk", "iphonesimulator", "-showBuildSettings", "-json",
            "-clonedSourcePackagesDirPath", "build/SourcePackages", "-disableAutomaticPackageResolution",
            "CODE_SIGNING_ALLOWED=NO", "ARCHS=arm64"], capture_output=True, text=True, timeout=120)
        (OUT / (target + "-settings.log")).write_text(result.stderr, encoding="utf-8")
        require(result.returncode == 0, target + " effective settings failed: " + result.stderr)
        rows = [row["buildSettings"] for row in json.loads(result.stdout) if row.get("target") == target]
        require(len(rows) == 1, "Missing or ambiguous target settings: " + target)
        values = {key: rows[0].get(key, "") for key in keys}
        selected[target] = values
        require(values["PRODUCT_TYPE"] == "com.apple.product-type.bundle.unit-test", "Expected ordinary unit-test target")
        require(not any(values[key] for key in ("TEST_HOST", "BUNDLE_LOADER", "TEST_TARGET_NAME")), "Unexpected application test host")
        require(values["SWIFT_VERSION"] == "6.0" and values["IPHONEOS_DEPLOYMENT_TARGET"] == "16.6"
                and values["SWIFT_STRICT_CONCURRENCY"] == "complete", "Unexpected language/isolation/deployment settings")
    report("effective-test-settings.json", selected)


def measurement_settings(targets=("TXTCore", "ReaderDomain", "ReaderDomainTests"), name="measurement-settings"):
    selected = {}
    for target in targets:
        result = subprocess.run(["xcodebuild", "-project", "YueJing.xcodeproj", "-target", target,
            "-configuration", "Release", "-sdk", "iphonesimulator", "-showBuildSettings", "-json",
            "-clonedSourcePackagesDirPath", "build/SourcePackages", "-disableAutomaticPackageResolution",
            "CODE_SIGNING_ALLOWED=NO", "ENABLE_TESTABILITY=YES", "ARCHS=arm64"], capture_output=True, text=True, timeout=120)
        (OUT / (target + "-" + name + ".log")).write_text(result.stderr, encoding="utf-8")
        require(result.returncode == 0, "Measurement build settings failed")
        rows = [row["buildSettings"] for row in json.loads(result.stdout) if row.get("target") == target]
        require(len(rows) == 1, "Ambiguous measurement settings")
        values = {key: rows[0].get(key, "") for key in
                  ("CONFIGURATION", "SWIFT_OPTIMIZATION_LEVEL", "ENABLE_TESTABILITY", "ARCHS", "IPHONEOS_DEPLOYMENT_TARGET", "SWIFT_VERSION")}
        require(values["CONFIGURATION"] == "Release" and values["SWIFT_OPTIMIZATION_LEVEL"] == "-O"
                and values["SWIFT_VERSION"] == "6.0" and values["IPHONEOS_DEPLOYMENT_TARGET"] == "16.6",
                "Unexpected measurement configuration")
        require(values["ENABLE_TESTABILITY"] == "YES", "Measurement testability is not enabled")
        selected[target] = values
    report(name + ".json", selected)


def decoder_comparison():
    log = (OUT / "TXTBlockDecoderTests.log").read_text(encoding="utf-8", errors="replace")
    fields = ("bytes", "oldScalarConversions", "newBatchConversions", "newScalarConversions",
              "oldReferenceSeconds", "newWrapperSeconds", "processorSeconds")
    pattern = r"TXT_BLOCK_COMPARISON " + " ".join(key + r"=([0-9.eE+\-]+)" for key in fields)
    matches = re.findall(pattern, log)
    require(len(matches) == 1, "Expected exactly one synthetic timed comparison pair")
    values = dict(zip(fields, matches[0]))
    for key in fields[:4]:
        values[key] = int(values[key])
    for key in fields[4:]:
        values[key] = float(values[key])
        require(math.isfinite(values[key]) and values[key] >= 0, "Invalid decoder timing")
    require(values["bytes"] == 16385 and values["oldScalarConversions"] == 8192
            and 0 < values["newBatchConversions"] < 8192 // 100 and values["newScalarConversions"] == 0,
            "Unexpected decoder sample or actual batch conversion counters")
    require(values["processorSeconds"] <= values["newWrapperSeconds"] + 0.000001, "Nested timing exceeds wrapper")
    report("decoder-comparison.json", dict(source_commit=os.environ["GITHUB_SHA"],
           simulator=json.loads((OUT / "simulator-selection.json").read_text()),
           configuration="Release/-O, ENABLE_TESTABILITY=YES", timed_pairs=1, encoding="GBK/CP936",
           sample="8192 repeated synthetic U+4E2D as D6 D0 plus one LF; 16385 bytes",
           ordering="timed frozen reference, timed new actor call, then one additional unmeasured old/new equality check",
           old_count_scope="8192 is fixture/source-derived, not an instrumented old counter",
           new_count_scope="actual TXTDecodeMetrics batch/scalar counters from the timed new decode",
           timing_scope="old reference runs synchronously in test module; new wrapper includes actor scheduling; processor is nested",
           warmup_scope="same process, serialized six-test suite; other tests may already have initialized converters; not cold start",
           memory_scope="this 16KiB pair does not measure RSS; the separate existing 10MiB path records boundary RSS",
           physical_device=False, values=values))


def processing_measurements():
    log = (OUT / "ProcessingReuseMeasurementTests.log").read_text(encoding="utf-8", errors="replace")
    rows = [json.loads(line.split("PROCESSING_REUSE_METRIC ", 1)[1])
            for line in log.splitlines() if "PROCESSING_REUSE_METRIC " in line]
    require([row["scenario"] for row in rows] ==
            ["import", "first_open", "same_service_reopen", "new_service_cold_cache"], "Missing/duplicate measurement scenarios")
    require(all(row["sample_bytes"] == 10485760 and row["seconds"] >= 0 for row in rows), "Unexpected sample or timing")
    warm = rows[2]
    require(warm["decode_calls"] == 1 and warm["chapter_calls"] == 1 and warm["document_hits"] == 2
            and warm["chapter_hits"] == 1, "Warm reuse was not demonstrated")
    require(not any(p["phase"] in ("decode", "chapters") for p in warm["phases"]), "Warm path recomputed content")
    report("processing-measurements.json", dict(source_commit=os.environ["GITHUB_SHA"],
           simulator=json.loads((OUT / "simulator-selection.json").read_text()),
           configuration="Release/-O, ENABLE_TESTABILITY=YES", repetitions=1, sample="10MiB chinese-chapters-v1, no BOM; fixture generation/write excluded",
           first_paint="not measured", system_picker_copy="not measured", app_cold_start="not measured; new service in same process only",
           memory="test-host process RSS at boundaries, includes fixture/allocator; not a sampled peak or cache delta", rows=rows))


def validate_tavern_resources(app):
    """Check the actual copy phase as well as the source files before packaging."""
    names = {"YueJingTavern" + part + ".js" for part in ("Core", "Lib", "HL", "UI", "Tokens")}
    names.update(("YueJingTavern-LICENSE.txt", "YueJingTavernFrames.json"))
    expected = json.loads((ROOT / "scripts/story_tavern_libraries.lock.json").read_bytes())["sha256"]
    require(set(expected) == names, "Tavern resource index is incomplete")
    for name, signature in expected.items():
        source = ROOT / "App/Resources" / name
        resource = app / name
        require(source.is_file() and resource.is_file() and not resource.is_symlink()
                and digest(source) == signature == digest(resource), f"Missing or changed library resource: {name}")
    return expected


def candidate_files():
    paths = [ROOT / "project.yml", ROOT / "App/Resources/YueJingTavernFrames.json",
             ROOT / "scripts/story_tavern_libraries.lock.json",
             ROOT / "scripts/story_tavern_context.json"]
    for folder in ("App", "Sources", "Tests", "scripts", ".github/workflows"):
        paths += [p for p in (ROOT / folder).rglob("*") if p.is_file() and p.suffix in (".swift", ".py", ".yml", ".txt", ".js", ".mjs")]
    return {p.relative_to(ROOT).as_posix(): digest(p) for p in sorted(paths)}


def freeze_candidate():
    if os.environ.get("VALIDATION_SCOPE") == "woff2-native-024":
        # Verify this batch's bounded declaration inventory, not a historical full-suite count.
        from run_woff2_native import read_plan
        plan = read_plan()
        source_inventory = dict(kind="SOURCE_INVENTORY_NOT_NATIVE", scope=plan["scope"], cases=plan["cases"], native_executions=0)
    else:
        source_inventory = inventory.validate_source()
    require(run(["git", "rev-parse", "HEAD"]) == os.environ["GITHUB_SHA"], "Checkout SHA mismatch")
    require(not run(["git", "status", "--porcelain", "--untracked-files=no"]), "CI requires a clean committed candidate")
    require(set(candidate_files()) <= set(run(["git", "ls-files"]).splitlines()),
            "Every candidate source and validation file must belong to the committed revision")
    report("candidate-sources.json", dict(source_commit=os.environ["GITHUB_SHA"],
           run_id=os.environ["GITHUB_RUN_ID"], run_attempt=os.environ["GITHUB_RUN_ATTEMPT"],
           files=candidate_files(), inventory=source_inventory))


def check_candidate():
    frozen = json.loads((OUT / "candidate-sources.json").read_text())
    require(frozen["source_commit"] == os.environ["GITHUB_SHA"]
            and frozen["run_id"] == os.environ["GITHUB_RUN_ID"] and frozen["run_attempt"] == "1"
            and frozen["files"] == candidate_files() and frozen["inventory"] == inventory.validate_source(),
            "Candidate source/inventory/run changed")


def test_counts(target, expected=None):
    check_candidate()
    count = inventory.COUNTS[target]
    require(expected is None or expected == count, "Caller expected count differs from reviewed inventory")
    log_path = OUT / (target + ".log")
    parsed = inventory.parse_swift_log(target, log_path.read_text(encoding="utf-8", errors="replace"),
                                      int((OUT / (target + "-exit-code.txt")).read_text()))
    if parsed['parameter_events']:
        from run_epub_freeze_validation import xcresult_export, parameter_result
        raw = xcresult_export(OUT / (target + '.xcresult'), 'tests')
        with (OUT / (target + '-xcresult-tests.json')).open('xb') as output:
            output.write(raw)
        tests = json.loads(raw)
        for name in parsed["parameter_events"]:
            parameter_result(tests, name)
    report(target + "-counts.json", dict(source_commit=os.environ["GITHUB_SHA"],
           run_id=os.environ["GITHUB_RUN_ID"], run_attempt=os.environ["GITHUB_RUN_ATTEMPT"],
           expected=count, inventory_sha256=digest(Path(inventory.__file__)),
           source_files=["Tests/" + p for p in sorted(inventory.FILES) if inventory.group_for(p) == target],
           selection=inventory.selection(target), log_sha256=digest(log_path), **parsed))


def canvas_settings():
    import xml.etree.ElementTree as ET
    scheme = ROOT / "YueJing.xcodeproj/xcshareddata/xcschemes/YueJingCanvas.xcscheme"
    xml = ET.parse(scheme).getroot()
    targets = {n.find("BuildableReference").get("BlueprintName")
               for n in xml.findall("./TestAction/Testables/TestableReference") if n.get("skipped") == "NO"}
    require(targets == {"YueJingCanvasTests"}, "Canvas scheme selection mismatch")
    values = json.loads(run(["xcodebuild", "-project", "YueJing.xcodeproj", "-target", "YueJingCanvasTests",
        "-configuration", "Debug", "-sdk", "iphonesimulator", "-showBuildSettings", "-json",
        "-clonedSourcePackagesDirPath", "build/SourcePackages", "-disableAutomaticPackageResolution",
        "CODE_SIGNING_ALLOWED=NO", "ARCHS=arm64"]))
    rows = [r["buildSettings"] for r in values if r.get("target") == "YueJingCanvasTests"]
    require(len(rows) == 1, "Missing Canvas host settings")
    s = rows[0]
    require(s["PRODUCT_TYPE"] == "com.apple.product-type.bundle.unit-test"
            and Path(s["TEST_HOST"]).name == "YueJing" and Path(s["TEST_HOST"]).parent.name == "YueJing.app"
            and s["BUNDLE_LOADER"] == s["TEST_HOST"] and s["SWIFT_VERSION"] == "6.0"
            and s["SWIFT_STRICT_CONCURRENCY"] == "complete" and s["IPHONEOS_DEPLOYMENT_TARGET"] == "16.6",
            "Canvas is not the fixed-toolchain real App-host target")
    report("canvas-settings.json", dict(source_commit=os.environ["GITHUB_SHA"], scheme_sha256=digest(scheme), settings=s))


def unsigned(path):
    result = subprocess.run(["/usr/bin/codesign", "--display", str(path)], capture_output=True, text=True,
                            timeout=15, env={**os.environ, "LC_ALL": "C"})
    require(result.returncode == 1 and "not signed at all" in result.stderr, "Product is not confirmed unsigned: " + path.name)


VALIDATION_ERRORS = (
    OSError,
    ValueError,
    KeyError,
    TypeError,
    IndexError,
    AttributeError,
    UnicodeError,
    subprocess.SubprocessError,
)


def validate_swift_group(target):
    require(target in inventory.SWIFT_GROUPS, "Not an authorized Swift group: " + str(target))
    expected = inventory.COUNTS[target]
    counts = json.loads((OUT / (target + "-counts.json")).read_text(encoding="utf-8"))
    log_path = OUT / (target + ".log")
    parsed = inventory.parse_swift_log(target, log_path.read_text(encoding="utf-8", errors="replace"),
                                      int((OUT / (target + "-exit-code.txt")).read_text(encoding="utf-8")))
    require(counts["source_commit"] == os.environ["GITHUB_SHA"] and counts["run_id"] == os.environ["GITHUB_RUN_ID"]
            and counts["run_attempt"] == "1" and counts["expected"] == expected
            and counts["inventory_sha256"] == digest(Path(inventory.__file__))
            and counts["selection"] == inventory.selection(target) and counts["log_sha256"] == digest(log_path),
            "Native group provenance/selection mismatch: " + target)
    require(all(counts[k] == json.loads(json.dumps(v)) for k, v in parsed.items()), "Native group evidence mismatch: " + target)
    return dict(target=target, expected=expected, passed=parsed["passed"], failed=0, skipped=0, unexecuted=0,
                log_sha256=digest(log_path), selection=inventory.selection(target))


def validate_canvas_settings():
    canvas = json.loads((OUT / "canvas-settings.json").read_text(encoding="utf-8"))
    require(canvas["source_commit"] == os.environ["GITHUB_SHA"] and canvas["scheme_sha256"] == digest(
        ROOT / "YueJing.xcodeproj/xcshareddata/xcschemes/YueJingCanvas.xcscheme"), "Canvas settings provenance mismatch")
    return canvas


def validate_app_group(target):
    import run_reading_ui_tests as ui
    require(target in ui.GROUPS, "Not an authorized App group: " + str(target))
    expected = ui.GROUPS[target]
    native = ROOT / "artifacts" / ("epub-ui-native" if target == "YueJingEPUBUITests" else "reading-ui-native")
    counts = json.loads((native / (target + "-counts.json")).read_text(encoding="utf-8"))
    selection = json.loads((native / (target + "-selection.json")).read_text(encoding="utf-8"))
    execution = json.loads((native / (target + "-execution.json")).read_text(encoding="utf-8"))
    settings = json.loads((native / (target + "-settings.json")).read_text(encoding="utf-8"))
    sources = json.loads((native / (target + "-source-hashes.json")).read_text(encoding="utf-8"))
    for record in (counts, selection, execution):
        require(record["source_commit"] == os.environ["GITHUB_SHA"] and record["run_id"] == os.environ["GITHUB_RUN_ID"]
                and record["run_attempt"] == "1" and record["target"] == target and record["expected"] == expected
                and record["scheme"] == "YueJingUI" and record["configuration"] == "Debug"
                and record["declared"] == ui.declarations(target), "App suite selection/provenance mismatch: " + target)
    require(counts["command"] == selection["command"] == execution["command"]
            and selection["command"].count("-only-testing:" + target) == 1
            and not any(arg.startswith("-skip-testing") for arg in selection["command"]), "App suite filtering mismatch")
    require(execution["native_exit"] == int((native / (target + "-exit-code.txt")).read_text(encoding="utf-8")) == 0
            and not execution["timed_out"], "App suite command failed or timed out")
    require(settings["source_commit"] == sources["source_commit"] == os.environ["GITHUB_SHA"]
            and settings["fixture_environment"] and set(settings["testables"]) == set(ui.GROUPS), "Missing isolated real App settings")
    ui.uuid.UUID(settings["fixture_environment"])
    require(settings["scheme_sha256"] == digest(ROOT / "YueJing.xcodeproj/xcshareddata/xcschemes/YueJingUI.xcscheme"), "Generated App test scheme changed")
    app, test = settings["targets"]["YueJing"], settings["targets"][target]
    require(all(values["SWIFT_VERSION"] == "6.0" and values["SWIFT_STRICT_CONCURRENCY"] == "complete"
                and values["IPHONEOS_DEPLOYMENT_TARGET"] == "16.6" for values in (app, test)), "App suite settings changed")
    require(app["PRODUCT_TYPE"] == "com.apple.product-type.application" and "DEBUG" in app["SWIFT_ACTIVE_COMPILATION_CONDITIONS"].split(), "Real App Debug fixture not enabled")
    if target == "YueJingHostTests":
        require(test["PRODUCT_TYPE"] == "com.apple.product-type.bundle.unit-test" and Path(test["TEST_HOST"]).name == "YueJing"
                and Path(test["TEST_HOST"]).parent.name == "YueJing.app" and test["BUNDLE_LOADER"] == test["TEST_HOST"], "Invalid actual App host")
    else:
        require(test["PRODUCT_TYPE"] == "com.apple.product-type.bundle.ui-testing" and test["TEST_TARGET_NAME"] == "YueJing", "Invalid real UI test target")
    source_paths = sorted((ROOT / "App").rglob("*.swift")) + [ROOT / "project.yml"]
    source_paths += [p for group in ui.GROUPS for p in sorted((ROOT / "Tests" / group).glob("*.swift"))]
    require(set(sources["files"]) == {p.relative_to(ROOT).as_posix() for p in source_paths}
            and all(digest(ROOT / name) == value for name, value in sources["files"].items()), "App/test source changed")
    log_path = native / (target + ".log")
    log = log_path.read_text(encoding="utf-8", errors="replace")
    actual = ui.count_log(target, log, execution["native_exit"])
    all_xctest = re.findall(r"Test Case '-\[[^\r\n]+\]' passed \(", log)
    require(len(all_xctest) == (expected if target in ui.UI_CLASSES else 0), "Unexpected XCTest execution outside selection")
    require(target not in ui.UI_CLASSES or not re.findall(r"\bTest (\w+)\(\) passed after\b", log), "Unexpected Swift Testing execution in UI selection")
    require(counts["native_exit"] == 0 and counts["passed"] == actual["passed"] and counts["log_sha256"] == digest(log_path)
            and counts["failed"] == counts["skipped"] == counts["unexecuted"] == 0, "App suite native count mismatch")
    return dict(target=target, expected=expected, passed=actual["passed"], failed=0, skipped=0, unexecuted=0,
                log_sha256=digest(log_path), selection=selection["command"])


def validate_group_events(target):
    import run_reading_ui_tests as ui
    from audit_native_case_events import parse_events
    require(target in inventory.COUNTS, "Not an authorized Task3 group: " + str(target))
    expected = inventory.COUNTS[target]
    folder = (ROOT / "artifacts/epub-ui-native" if target == "YueJingEPUBUITests" else
              ROOT / "artifacts/reading-ui-native" if target in ui.GROUPS else OUT)
    raw = (folder / (target + '.log')).read_bytes()
    adapted, arguments = inventory.parameter_events(raw.decode('utf-8'), inventory.expected_names(target))
    events = parse_events(adapted.encode('utf-8'), inventory.expected_names(target),
                          ui=target in ui.UI_CLASSES, ui_class=ui.UI_CLASSES.get(target, 'ReadingFlowUITests'))
    events['raw_sha256'] = hashlib.sha256(raw).hexdigest()
    events['parameter_events'] = arguments
    if arguments:
        from run_epub_freeze_validation import xcresult_export, parameter_result
        saved = (folder / (target + '-xcresult-tests.json')).read_bytes()
        live = xcresult_export(folder / (target + '.xcresult'), 'tests')
        require(json.loads(saved) == json.loads(live), 'Parameter xcresult export drift')
        tests = json.loads(live)
        results = [parameter_result(tests, name) for name in arguments]
        events['parameter_result'] = results[0] if len(results) == 1 else dict(cases=results)
    for case in events['cases']:
        for kind in ('starts', 'finishes', 'skips', 'issues'):
            for row in case[kind]:
                if 'text' in row:
                    row['text'] = raw.decode('utf-8').splitlines()[row['line']-1]
    require(events["parser_complete"] and events["totals"]["passed"] == expected
            and all(v == 0 for k, v in events["totals"].items() if k != "passed"),
            "Native start/finish event chain incomplete: " + target)
    return events


def validate_selected_union(selected):
    require(sorted(selected) == sorted(n for g in inventory.COUNTS for n in inventory.expected_names(g))
            and len(selected) == len(set(selected)) == inventory.TOTAL, "Selected native union must exactly match reviewed cases")
    return selected


def collect_all_test_evidence():
    """Collect validation results across all eight groups without failing fast or writing files."""
    import run_reading_ui_tests as ui
    errors = []
    failed_targets = set()
    try:
        require(os.environ.get("GITHUB_RUN_ATTEMPT") == "1" and os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch",
                "Only the single authorized dispatch attempt is accepted")
    except VALIDATION_ERRORS as error:
        errors.append("run-provenance: " + str(error))
    try:
        check_candidate()
    except VALIDATION_ERRORS as error:
        errors.append("candidate-sources: " + str(error))
    raw_groups = []
    for target in inventory.SWIFT_GROUPS:
        try:
            raw_groups.append(validate_swift_group(target))
        except VALIDATION_ERRORS as error:
            errors.append(target + ": " + str(error))
            failed_targets.add(target)
    try:
        validate_canvas_settings()
    except VALIDATION_ERRORS as error:
        errors.append("canvas-settings: " + str(error))
        failed_targets.add("YueJingCanvasTests")
    for target in ui.GROUPS:
        try:
            raw_groups.append(validate_app_group(target))
        except VALIDATION_ERRORS as error:
            errors.append(target + ": " + str(error))
            failed_targets.add(target)
    for target in inventory.COUNTS:
        try:
            validate_group_events(target)
        except VALIDATION_ERRORS as error:
            errors.append(target + "-events: " + str(error))
            failed_targets.add(target)
    groups = [group for group in raw_groups if group["target"] not in failed_targets]
    selected = [name for group in groups for name in group["passed"]]
    try:
        validate_selected_union(selected)
    except VALIDATION_ERRORS as error:
        errors.append("selected-union: " + str(error))
    native_passed = len(selected)
    passed = not errors and native_passed == inventory.TOTAL
    return dict(source_commit=os.environ.get("GITHUB_SHA"), run_id=os.environ.get("GITHUB_RUN_ID"),
                run_attempt=os.environ.get("GITHUB_RUN_ATTEMPT"), passed=passed,
                selected_declarations=inventory.TOTAL, planned_executions=inventory.EXECUTION_TOTAL,
                verified_executions=inventory.EXECUTION_TOTAL if passed else None,
                native_passed=native_passed, verified_passed=native_passed,
                failed=0 if passed else None, skipped=0 if passed else None,
                unexecuted=0 if passed else None, unverified=inventory.TOTAL - native_passed,
                groups=groups, errors=errors, inventory_sha256=digest(Path(inventory.__file__)))


def all_test_evidence():
    """Reparse all eight selected groups; never creates or repairs native evidence."""
    result = collect_all_test_evidence()
    require(not result["errors"] and result["passed"], "; ".join(result["errors"]) or "Native test evidence validation failed")
    return result


def write_all_test_evidence():
    result = collect_all_test_evidence()
    report("native-test-gate.json", result)
    require(not result["errors"] and result["passed"], "; ".join(result["errors"]) or "Native test evidence validation failed")
    return result


# These Swift 5 runtime libraries ship with iOS 12.2+, below this App's 16.6
# minimum. This is deliberately not a libswift* wildcard (notably not WebKit).
SYSTEM_SWIFT_RPATH_LIBRARIES = frozenset(
    "libswift" + name + ".dylib"
    for name in ("Core", "CoreFoundation", "Darwin", "Dispatch", "ObjectiveC", "XPC", "Foundation")
)


def system_swift_runtime(link, search_paths, sdk, output):
    """Resolve only known OS runtime aliases, retaining the selected SDK proof."""
    name = link.removeprefix("@rpath/")
    if link != "@rpath/" + name or name not in SYSTEM_SWIFT_RPATH_LIBRARIES:
        return None
    if "/usr/lib/swift" not in search_paths:
        return None
    relative = Path("usr/lib/swift") / (name.removesuffix(".dylib") + ".tbd")
    stub = sdk / relative
    require(stub.is_file() and stub.resolve().is_relative_to(sdk.resolve()),
            "Missing selected iPhoneOS SDK Swift runtime stub: " + name)
    text = stub.read_text(encoding="utf-8")
    # Read the primary v4 document only, never a reexport's target/install-name.
    primary = re.split(r"(?m)^---", text, maxsplit=2)
    header = primary[1] if len(primary) > 1 else ""
    targets = re.search(r"(?m)^targets:\s*\[([^\]]+)\]", header)
    install = re.search(r"(?m)^install-name:\s*['\"]?([^'\"\s]+)['\"]?\s*$", header)
    system_path = "/usr/lib/swift/" + name
    require(header.startswith(" !tapi-tbd") and re.search(r"(?m)^tbd-version:\s*4\s*$", header)
            and targets and "arm64-ios" in [v.strip().strip("'\"") for v in targets[1].split(",")]
            and install and install[1] == system_path,
            "SDK stub does not prove the arm64 iOS system runtime: " + name)
    destination = output / "system-swift-stubs" / stub.name
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        require(destination.read_bytes() == stub.read_bytes(), "SDK stub evidence drift")
    else:
        destination.write_bytes(stub.read_bytes())
    return dict(dependency=link, resolved_system_path=system_path,
                sdk_stub=relative.as_posix(), stub_evidence=destination.relative_to(output).as_posix(),
                stub_sha256=digest(stub), target="arm64-ios", availability="iOS 12.2+ Swift 5 runtime")


def package_gate(reused=False, epub_compat=False, epub_paging=False, epub_reading=False, diagnostic=False, epub_freeze=False, epub_author_layout=False, userfont=False):
    require(sys.platform == "darwin", "Packaging gates require the real macOS output")
    require(sum(map(bool, (reused, epub_compat, epub_paging, epub_reading, diagnostic, epub_freeze, epub_author_layout, userfont))) <= 1, "Native qualification modes are mutually exclusive")
    extra_fields = {}
    if userfont:
        from userfont_package import verify_native
        extra_fields = verify_native()
    elif reused:
        from reuse_native_evidence import validate_saved
        validate_saved()
    elif epub_compat:
        from run_epub_compat_validation import validate_saved
        validate_saved()
    elif epub_paging:
        from run_epub_paging_validation import validate_saved
        validate_saved()
    elif epub_reading:
        from run_epub_reading_validation import validate_saved
        validate_saved()
    elif diagnostic:
        from epub_diagnostic_package import validate_saved
        device_scope = validate_saved()
    elif epub_author_layout:
        from run_epub_author_layout_validation import delivery_gate
        delivery_gate()
    elif epub_freeze:
        from run_epub_freeze_validation import delivery_gate
        delivery_gate()
    else:
        # The original full mode still requires this run's exact native union.
        require(json.loads((OUT / "native-test-gate.json").read_text()) == all_test_evidence(),
                "Same-run reviewed-case acceptance is required before packaging")
        require(json.loads((OUT / "decoder-comparison.json").read_text())["source_commit"] == os.environ["GITHUB_SHA"],
                "Missing same-commit native decoder comparison")
        require(json.loads((OUT / "processing-measurements.json").read_text())["source_commit"] == os.environ["GITHUB_SHA"],
                "Missing same-commit processing evidence")
    require((OUT / "app-build-exit-code.txt").read_text().strip() == "0", "Device App build did not pass")
    unsigned(APP)
    require(not list(APP.rglob("embedded.mobileprovision")) and not list(APP.rglob("_CodeSignature")), "Unexpected signing material")
    binaries = [APP / "YueJing"]
    for name, identity in (("TXTCore", "dev.yuejing.txtcore"), ("ReaderDomain", "dev.yuejing.reader-domain")):
        framework = APP / "Frameworks" / (name + ".framework")
        require(framework.is_dir() and not framework.is_symlink(), "Required dynamic framework is not embedded: " + name)
        with (framework / "Info.plist").open("rb") as source:
            info = plistlib.load(source)
        require(info.get("CFBundleIdentifier") == identity and info.get("MinimumOSVersion") == "16.6"
                and info.get("CFBundleSupportedPlatforms") == ["iPhoneOS"], "Framework metadata mismatch: " + name)
    for framework in (APP / "Frameworks").glob("*.framework"):
        with (framework / "Info.plist").open("rb") as source:
            info = plistlib.load(source)
        binaries.append(framework / info["CFBundleExecutable"])
    binaries += list((APP / "Frameworks").glob("*.dylib"))
    images, rpaths = {}, {}
    for binary in binaries:
        require(binary.is_file() and not binary.is_symlink(), "Missing real embedded binary")
        require(run(["xcrun", "lipo", "-archs", str(binary)]).split() == ["arm64"], "Embedded binary is not arm64")
        build = run(["xcrun", "vtool", "-show-build", str(binary)])
        require(re.search(r"^\s*platform IOS\s*$", build, re.MULTILINE), "Embedded binary is not an iOS device image")
        minimum = re.search(r"^\s*minos (\d+)\.(\d+)(?:\.\d+)?\s*$", build, re.MULTILINE)
        require(minimum and tuple(map(int, minimum.groups())) <= (16, 6), "Embedded binary requires a newer iOS")
        unsigned(binary)
        load = run(["xcrun", "otool", "-l", str(binary)])
        rpaths[binary] = re.findall(r"cmd LC_RPATH\s+cmdsize \d+\s+path (.+?) \(offset \d+\)", load)
        links = run(["xcrun", "otool", "-L", str(binary)]).splitlines()[1:]
        images[binary] = [line.strip().split(" (", 1)[0] for line in links if line.strip()]
    graph, evidence = {}, []
    sdk = Path(run(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"]))
    for binary, links in images.items():
        edges, system_dependencies = [], []
        for link in links:
            if link.startswith(("/System/Library/", "/usr/lib/")):
                continue
            paths = []
            if link.startswith("@rpath/"):
                for base in rpaths[binary] + rpaths[binaries[0]]:
                    base = base.replace("@executable_path", str(APP)).replace("@loader_path", str(binary.parent))
                    paths.append(Path(base) / link[len("@rpath/"):])
            elif link.startswith(("@executable_path/", "@loader_path/")):
                paths.append(Path(link.replace("@executable_path", str(APP)).replace("@loader_path", str(binary.parent))))
            matches = [path.resolve() for path in paths if path.is_file() and path.resolve().is_relative_to(APP.resolve())]
            if not matches:
                system = system_swift_runtime(link, rpaths[binary] + rpaths[binaries[0]], sdk, OUT)
                if system is not None:
                    system_dependencies.append(system)
                    continue
            require(matches and matches[0] in images, "Unresolved bundled dynamic dependency: " + link)
            edges.append(matches[0])
        graph[binary] = edges
        evidence.append(dict(binary=str(binary.relative_to(APP)), sha256=digest(binary),
                             rpaths=rpaths[binary], dependencies=links, system_dependencies=system_dependencies))
    reached, pending = set(), [binaries[0]]
    while pending:
        binary = pending.pop()
        if binary not in reached:
            reached.add(binary)
            pending.extend(graph[binary])
    require(all(APP / "Frameworks" / (name + ".framework") / name in reached for name in ("TXTCore", "ReaderDomain")),
            "App dependency graph does not load both required custom frameworks")
    checkout = grdb_checkout()
    privacy = checkout / "GRDB/PrivacyInfo.xcprivacy"
    resources = [path for path in APP.rglob("PrivacyInfo.xcprivacy") if digest(path) == digest(privacy)]
    require(resources, "Resolved GRDB privacy resource is missing or changed in the built App")
    validate_tavern_resources(APP)
    license_path = APP / "GRDB-LICENSE.txt"
    require(license_path.is_file() and digest(license_path) == digest(ROOT / "App/Resources/GRDB-LICENSE.txt")
            and digest(license_path) == digest(checkout / "LICENSE"), "GRDB license resource is missing or changed")
    from check_epub_batch import validate_checkouts, ZIP_LICENSE_SHA256
    packages = validate_checkouts(json.loads(RESOLVED.read_text())["pins"], ROOT)
    zip_license = APP / "ZIPFoundation-LICENSE.txt"
    zip_checkout = next(p for p in (ROOT / "build/SourcePackages/checkouts").iterdir() if p.name.lower() == "zipfoundation")
    require(zip_license.is_file() and digest(zip_license) == ZIP_LICENSE_SHA256
            and digest(zip_checkout / "LICENSE") == ZIP_LICENSE_SHA256
            and digest(ROOT / "App/Resources/ZIPFoundation-LICENSE.txt") == ZIP_LICENSE_SHA256,
            "ZIPFoundation official license resource is missing or changed")
    if userfont:
        from epub_diagnostic_package import release_licenses
        from userfont_package import release_hashes
        extra_fields.update(mit_licenses=release_licenses(), release_files_sha256=release_hashes(APP))
    if diagnostic:
        from epub_diagnostic_package import DEVICE_BATCH, WOFF2, release_licenses
        if DEVICE_BATCH:
            from userfont_package import release_hashes
            extra_fields.update(device_scope=device_scope, release_files_sha256=release_hashes(APP))
        if WOFF2 or DEVICE_BATCH:
            extra_fields.update(mit_licenses=release_licenses(), run_id=os.environ["GITHUB_RUN_ID"],
                                run_attempt=os.environ["GITHUB_RUN_ATTEMPT"])
    report("app-dependency-gate.json", dict(source_commit=os.environ["GITHUB_SHA"], actual_images=evidence,
           **extra_fields,
           grdb_linkage="dynamic" if any(path.name == "GRDB" for path in binaries) else "SPM automatic/static",
           packages=packages, zipfoundation_license_sha256=digest(zip_license),
           grdb_privacy_resources=[str(path.relative_to(APP)) for path in resources],
           grdb_privacy_sha256=digest(privacy), grdb_license_sha256=digest(license_path), signing="unsigned",
           **(dict(run_id=os.environ["GITHUB_RUN_ID"], run_attempt=os.environ["GITHUB_RUN_ATTEMPT"]) if epub_freeze or epub_author_layout else {})))


def verify_ipa(reused=False, epub_compat=False, epub_paging=False, epub_reading=False, diagnostic=False, epub_freeze=False, epub_author_layout=False, userfont=False):
    require(sum(map(bool, (reused, epub_compat, epub_paging, epub_reading, diagnostic, epub_freeze, epub_author_layout, userfont))) <= 1, "Native qualification modes are mutually exclusive")
    artifacts = ROOT / "artifacts"
    manifest = json.loads((artifacts / "manifest.json").read_text(encoding="utf-8"))
    version = manifest.get("version")
    build = manifest.get("build")
    ipa_name = manifest.get("ipa_file")
    require(isinstance(version, str) and re.fullmatch(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*))?", version),
            "Invalid version in manifest")
    require(isinstance(build, str) and re.fullmatch(r"[1-9][0-9]*", build),
            "Invalid numeric build in manifest")
    require(ipa_name == f"YueJing-{version}.ipa" and "TESTS-NOT-RUN" not in ipa_name,
            "Manifest ipa_file is not the expected short release filename")
    with (APP / "Info.plist").open("rb") as source:
        info = plistlib.load(source)
    require(info.get("CFBundleShortVersionString") == version and info.get("CFBundleVersion") == build,
            "Manifest version/build differs from the built App")
    ipa = artifacts / ipa_name
    require(ipa.is_file() and not ipa.is_symlink(), "Expected packaged IPA is missing")
    require([path.name for path in artifacts.glob("*.ipa")] == [ipa_name], "Unexpected extra IPA in artifacts")
    require(manifest["source_commit"] == os.environ["GITHUB_SHA"]
            and manifest.get("signing") == "unsigned"
            and manifest.get("ipa_bytes") == ipa.stat().st_size
            and manifest["ipa_sha256"] == digest(ipa), "IPA provenance mismatch")
    expected = {"Payload/YueJing.app/" + path.relative_to(APP).as_posix(): path for path in APP.rglob("*") if path.is_file()}
    require("Payload/YueJing.app/Assets.car" in expected and manifest.get("app_icon_files")
            and all("Payload/YueJing.app/" + name in expected for name in manifest["app_icon_files"]),
            "Packaged App is missing compiled icon resources")
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)) and archive.testzip() is None, "Duplicate/corrupt IPA entries")
        require(all(name.startswith("Payload/") and ".." not in Path(name).parts for name in names), "Unexpected IPA layout")
        require({name for name in names if not name.endswith("/")} == set(expected), "Packaged files differ from the actual built App")
        for name, path in expected.items():
            require(hashlib.sha256(archive.read(name)).hexdigest() == digest(path), "Packaged bytes differ: " + name)
    if userfont:
        from userfont_package import verify_native, check_release_gate
        qualification = verify_native()
        gate = OUT / "app-dependency-gate.json"
        check_release_gate(gate, qualification, manifest, {name: digest(path) for name, path in expected.items()})
        report("ipa-verification.json", dict(**manifest, **qualification, verified_packaged_files=len(expected),
               dependency_gate=gate.name, dependency_gate_sha256=digest(gate)))
    elif epub_compat:
        from run_epub_compat_validation import validate_saved
        qualification = validate_saved()
        require(version == "0.2.2" and build == "4", "EPUB compatibility release identity differs")
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               native_tests_executed_this_run=33, coverage="EPUB_TARGETED_NOT_FULL",
               native_evidence=qualification, dependency_gate="app-dependency-gate.json"))
    elif epub_paging:
        from run_epub_paging_validation import validate_saved
        qualification = validate_saved()
        require(version == "0.2.3" and build == "5", "EPUB paging release identity differs")
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               native_tests_executed_this_run=6, coverage="EPUB_PAGING_TARGETED_NOT_FULL",
               native_evidence=qualification, dependency_gate="app-dependency-gate.json"))
    elif epub_reading:
        from run_epub_reading_validation import validate_saved
        qualification = validate_saved()
        require(version == "0.2.4" and build == "6", "EPUB reading release identity differs")
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               native_tests_executed_this_run=15, coverage="EPUB_READING_TARGETED_NOT_FULL",
               native_evidence=qualification, dependency_gate="app-dependency-gate.json"))
    elif diagnostic:
        from epub_diagnostic_package import validate_saved, VERSION, BUILD, WOFF2, DEVICE_BATCH, release_licenses
        qualification = validate_saved()
        require(version == VERSION and build == BUILD, "Diagnostic package identity differs")
        diagnostic_fields = dict(native_tests_executed_this_run=0)
        if WOFF2 or DEVICE_BATCH:
            dependency = json.loads((OUT / "app-dependency-gate.json").read_bytes())
            hashes = {name: digest(path) for name, path in expected.items()}
            require(all(dependency[key] == qualification[key] for key in ("run_id", "run_attempt", "source_commit"))
                    and dependency["mit_licenses"] == release_licenses() and dependency["signing"] == "unsigned"
                    and all(hashes["Payload/YueJing.app/" + row["binary"]] == row["sha256"] for row in dependency["actual_images"]),
                    "WOFF2 dependency receipt or actual device Release bytes changed before verification")
            diagnostic_fields = dict(native_tests_executed_this_job=0, release_files_sha256=hashes)
            if DEVICE_BATCH:
                from bookmark_device_package import check_gate
                diagnostic_fields['dependency_gate_sha256'] = check_gate(qualification, hashes)
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               **diagnostic_fields, coverage="UI_NOT_QUALIFIED",
               qualification="DEVICE_DIAGNOSTIC_ONLY", diagnostic_evidence=qualification,
               separate_validation_reference=qualification["validation_reference"],
               dependency_gate="app-dependency-gate.json"))
    elif epub_author_layout:
        from run_epub_author_layout_validation import complete_delivery, VERSION, BUILD
        require(version == VERSION and build == BUILD, "EPUB author layout release identity differs")
        qualification = complete_delivery(manifest, len(expected))
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               native_tests_executed_this_run=qualification["native_tests_executed_this_run"],
               coverage=qualification["coverage"], qualification=qualification["qualification"],
               native_evidence=qualification, dependency_gate="app-dependency-gate.json"))
    elif epub_freeze:
        from run_epub_freeze_validation import complete_delivery, VERSION, BUILD
        require(version == VERSION and build == BUILD, "EPUB reopen release identity differs")
        qualification = complete_delivery(manifest, len(expected))
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               native_tests_executed_this_run=qualification["native_tests_executed_this_run"],
               coverage=qualification["coverage"], qualification=qualification["qualification"],
               native_evidence=qualification, dependency_gate="app-dependency-gate.json"))
    elif reused:
        from reuse_native_evidence import validate_saved
        qualification = validate_saved()
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               native_tests_executed_this_run=0, reused_native_passed=205,
               native_evidence=qualification, dependency_gate="app-dependency-gate.json"))
    else:
        report("ipa-verification.json", dict(**manifest, verified_packaged_files=len(expected),
               tests_passed=inventory.TOTAL, dependency_gate="app-dependency-gate.json"))


if __name__ == "__main__":
    try:
        command = sys.argv[1]
        if command == "test-counts":
            test_counts(sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else None)
        else:
            {"freeze-candidate": freeze_candidate, "canvas-settings": canvas_settings,
             "select-simulator": select_simulator, "resolved": resolved, "settings": settings,
             "measurement-settings": measurement_settings, "processing-measurements": processing_measurements,
             "decoder-comparison-settings": lambda: measurement_settings(("TXTCore", "TXTCoreTests"), "decoder-comparison-settings"),
             "decoder-comparison": decoder_comparison,
             "all-test-gate": write_all_test_evidence,
             "package-gate": package_gate, "verify-ipa": verify_ipa,
             "package-gate-userfont": lambda: package_gate(userfont=True),
             "verify-ipa-userfont": lambda: verify_ipa(userfont=True),
             "package-gate-epub-compat": lambda: package_gate(epub_compat=True),
             "verify-ipa-epub-compat": lambda: verify_ipa(epub_compat=True),
             "package-gate-epub-paging": lambda: package_gate(epub_paging=True),
             "verify-ipa-epub-paging": lambda: verify_ipa(epub_paging=True),
             "package-gate-epub-reading": lambda: package_gate(epub_reading=True),
             "verify-ipa-epub-reading": lambda: verify_ipa(epub_reading=True),
             "package-gate-epub-diagnostic": lambda: package_gate(diagnostic=True),
             "verify-ipa-epub-diagnostic": lambda: verify_ipa(diagnostic=True),
             "package-gate-epub-author-layout": lambda: package_gate(epub_author_layout=True),
             "verify-ipa-epub-author-layout": lambda: verify_ipa(epub_author_layout=True),
             "package-gate-epub-freeze": lambda: package_gate(epub_freeze=True),
             "verify-ipa-epub-freeze": lambda: verify_ipa(epub_freeze=True),
             "package-gate-reused": lambda: package_gate(reused=True),
             "verify-ipa-reused": lambda: verify_ipa(reused=True)}[command]()
    except (*VALIDATION_ERRORS, zipfile.BadZipFile) as error:
        print("Task 3 validation stopped: " + str(error), file=sys.stderr)
        sys.exit(1)
