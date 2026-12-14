"""Run local story checks against synthetic fixtures, without invoking a native build.

Use Python 3 and the existing Node installation with vm.SourceTextModule.
A successful result covers SQLite, source wiring and isolated JavaScript only.
Inspect real preset files separately with check_story_preset_samples.py.
"""
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

import task3_test_inventory as inventory


ROOT = Path(__file__).resolve().parent.parent
SUITES = (
    "cast_storage", "launch_storage", "preset_storage", "preset_roundtrip",
    "image_gallery", "portraits", "turn_storage", "generation_storage", "memory_storage",
    "fork_storage", "timeline_storage", "preset_dependencies", "integration",
    "data_bank", "world_book_ownership", "world_book_export", "preset_samples",
    "tavern_helper_import", "character_card_pack", "extension_modules", "workshop_ui", "bundled_libraries",
)
RUNTIMES = {
    "direct_cinema": r'(?m)^\{"checks":(\d+),"preselection":',
    "film_language": r'(?m)^\{"checks":(\d+),"shots":.*"native":0,"network":0\}$',
    "scene_recorder": r"OFFLINE_SCENE_RECORDER checks=(\d+) native=0 network=0",
    "browser_features": r"OFFLINE_BROWSER_FEATURES checks=(\d+) native=0 network=0",
    "helper_replacement": r"OFFLINE_HELPER_REPLACEMENT checks=(\d+) native=0 network=0",
    "event_surface": r"OFFLINE_EVENT_SURFACE checks=(\d+) native=0 network=0",
    "context_surface": r"OFFLINE_CONTEXT_SURFACE checks=(\d+) fields=146 native=0 network=0",
    "worldinfo_surface": r"OFFLINE_WORLDINFO checks=(\d+) native=0 network=0",
    "character_surface": r"OFFLINE_CHARACTER_SURFACE checks=(\d+) native=0 network=0",
    "completion_surface": r"OFFLINE_COMPLETION_SURFACE checks=(\d+) synthetic_requests=\d+ native=0 network=0",
    "quick_reply": r"Quick Reply interpreter passed (\d+) synthetic cases",
    "message_state": r"State preview passed (\d+) synthetic patches",
    "web_host": r"OFFLINE_PRODUCTION_JS_ONLY synthetic checks=(\d+) vm_modules=1 native=0 network=0",
    "plugin_commands": r"OFFLINE_PLUGIN_COMMAND_ENTRY synthetic checks=(\d+) native=0 network=0",
    "helper_environment": r"OFFLINE_HELPER_ENVIRONMENT synthetic checks=(\d+) native=0 network=0",
    "build_manifest": r"OFFLINE_BUILD_MANIFEST discovery=(\d+) native=0 network=0 externalCode=0",
    "generation_bridge": r"SYNTHETIC_HOST_CALLS checks=(\d+) native=0 network=0",
    "host_modules": r"OFFLINE_HOST_MODULES checks=(\d+) native=0 network=0",
    "inline_html": r"OFFLINE_INLINE_HTML checks=(\d+) native=0 network=0",
    "offline_builder": r"(?m)^(?:ℹ |# )pass (\d+)\s*$",
    "helper_switches": r"(?m)^(?:ℹ |# )pass (\d+)\s*$",
    "extension_dom": r"OFFLINE_EXTENSION_DOM synthetic checks=(\d+) native=0 network=0",
    "scoped_regex": r"OFFLINE_SCOPED_REGEX checks=(\d+) native=0 network=0",
    "openai_preparation": r"OFFLINE_CHAT_PREPARATION checks=(\d+) native=0 network=0",
    "local_cast": r"OFFLINE_LOCAL_CAST checks=(\d+) native=0 network=0",
    "plugin_gallery": r"OFFLINE_PLUGIN_GALLERY checks=(\d+) native=0 network=0",
    "persona_share": r"OFFLINE_PERSONA_SHARE checks=(\d+) native=0 network=0",
    "preset_switch": r"(?m)^(?:ℹ |# )pass (\d+)\s*$",
    "helper_gzip": r"(?m)^(?:ℹ |# )pass (\d+)\s*$",
}


def run(name, pattern, *, javascript=False):
    if javascript:
        command = ["node"]
        if name == "web_host":
            command.append("--experimental-vm-modules")
        command.append(f"scripts/check_story_{name}.mjs")
    else:
        command = [sys.executable, "-B", "-X", "utf8", f"scripts/check_story_{name}.py"]
    env = {**os.environ, "PYTHONUTF8": "1", "PYTHONDONTWRITEBYTECODE": "1"}
    with tempfile.TemporaryDirectory(prefix="story-check-") as scratch:
        env["PI_SCRATCH_DIR"] = scratch
        result = subprocess.run(command, cwd=ROOT, env=env, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace")
    match = re.search(pattern, result.stdout)
    if (result.returncode or not match or int(match[1]) == 0
            or (not javascript and not re.search(r"^OK\s*$", result.stdout, re.MULTILINE))):
        print(result.stdout, file=sys.stderr)
        raise SystemExit(f"{name} failed or did not report a completed suite")
    count = int(match[1])
    print(f"{name}  {count}", flush=True)
    if name == "integration":
        print(next(line for line in result.stdout.splitlines() if line.startswith("Prepared ")))
    return count


def main():
    if len(sys.argv) != 1:
        raise SystemExit(__doc__)
    selected = inventory.validate_source()["selected"]
    print(f"Swift declarations matched: {selected} (not executed)")
    fixtures = sum(run(name, r"Ran (\d+) tests? in") for name in SUITES)
    javascript = sum(run(name, pattern, javascript=True) for name, pattern in RUNTIMES.items())
    print(f"Offline checks passed: Python={fixtures} Node={javascript} Swift=0 app=0 models=0")


if __name__ == "__main__":
    main()
