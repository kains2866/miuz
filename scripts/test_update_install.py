#!/usr/bin/env python3
"""Exercise a Debug miuz update in a disposable bundle and library on this Mac."""

import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
from threading import Thread
import time
from uuid import uuid4


SCRIPT_DIR = Path(__file__).resolve().parent
FIXTURE_EXECUTABLE = "miuz-update-fixture"


def run(*args, **kwargs):
    return subprocess.run(args, check=True, timeout=90, **kwargs)


def output(*args):
    return run(*args, capture_output=True, text=True).stdout.strip()


def wait_for(predicate, message, timeout=45):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        result = predicate()
        if result:
            return result
        time.sleep(0.25)
    raise RuntimeError(message)


def running_pid(app):
    executable = str(app / "Contents/MacOS" / FIXTURE_EXECUTABLE)
    for line in output("ps", "-axo", "pid=,comm=").splitlines():
        pid, command = line.strip().split(maxsplit=1)
        if command == executable:
            return int(pid)
    return None


def quit_fixture(app, bundle_id):
    if running_pid(app):
        result = subprocess.run(["osascript", "-e", f'tell application id "{bundle_id}" to quit'],
                                timeout=30, capture_output=True, text=True)
        # A prepared update cancels the first quit and lets Sparkle request its own.
        if result.returncode and "(-128)" not in result.stderr:
            raise RuntimeError(result.stderr.strip())


class FeedHandler(SimpleHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_GET(self):
        self.server.requests.append(self.path)
        if self.server.interrupt_archive and self.path.endswith(".zip"):
            archive = Path(self.translate_path(self.path))
            self.send_response(200)
            self.send_header("Content-Length", str(archive.stat().st_size))
            self.end_headers()
            with archive.open("rb") as content:
                self.wfile.write(content.read(4096))
            self.close_connection = True
            return
        super().do_GET()
        if self.path == "/test/appcast.xml":
            self.server.feed_served = True


def test_update(root, server, source, identity, tools):
    serve = root / "http" / "test"
    serve.mkdir(parents=True)
    feed_url = f"http://127.0.0.1:{server.server_port}/test/appcast.xml"
    bundle_id = f"com.kains.miuz.fixture.{uuid4().hex}.test"
    key_file = root / "test-key"
    public_key = run("xcrun", "swift", "-e", """
        import CryptoKit
        import Foundation
        let key = Curve25519.Signing.PrivateKey()
        let destination = URL(fileURLWithPath: ProcessInfo.processInfo.environment["MIUZ_UPDATE_TEST_KEY_FILE"]!)
        try key.rawRepresentation.base64EncodedString().write(to: destination, atomically: true, encoding: .utf8)
        print(key.publicKey.rawRepresentation.base64EncodedString())
    """, env=dict(os.environ, MIUZ_UPDATE_TEST_KEY_FILE=str(key_file)),
        stdout=subprocess.PIPE, text=True).stdout.strip()
    key_file.chmod(0o600)
    app = root / "running" / "miuz.app"
    new_app = root / "new" / "miuz.app"
    state_root = root / "library"
    state_root.mkdir()
    registry_file = state_root / "LibraryRegistry.json"
    source_info = plistlib.loads((source / "Contents/Info.plist").read_bytes())

    def make_app(destination, number):
        destination.parent.mkdir()
        run("ditto", source, destination)
        binary = destination / "Contents/MacOS/miuz"
        binary.rename(binary.with_name(FIXTURE_EXECUTABLE))
        info = dict(source_info, CFBundleIdentifier=bundle_id, CFBundleDisplayName="miuz Update Fixture Test",
                    CFBundleName="miuz Update Fixture", CFBundleExecutable=FIXTURE_EXECUTABLE,
                    CFBundleShortVersionString=f"{number}.0.0", CFBundleVersion=str(number),
                    MIUZUpdateReleaseChannel="test", MIUZUpdatePrimaryFeedURL=feed_url,
                    MIUZUpdateFallbackFeedURL="", MIUZTestUpdatePrimaryFeedURL=feed_url,
                    MIUZTestUpdateFallbackFeedURL="", MIUZProductionUpdatePublicEDKey="",
                    MIUZTestUpdatePublicEDKey=public_key, SUFeedURL=feed_url, SUPublicEDKey=public_key,
                    MIUZDebugLibraryRoot=str(state_root),
                    NSAppTransportSecurity={"NSAllowsLocalNetworking": True})
        (destination / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "--deep", "--preserve-metadata=entitlements,flags",
            "--sign", identity, "--timestamp=none", destination)
        run("codesign", "--verify", "--deep", "--strict", destination)

    def installed_build():
        info = app / "Contents/Info.plist"
        return plistlib.loads(info.read_bytes())["CFBundleVersion"] if info.exists() else None

    def active_library():
        if not registry_file.exists():
            return None
        registry = json.loads(registry_file.read_bytes())
        active_id = registry.get("activeLibraryID")
        for item in registry["libraries"]:
            if item["id"] == active_id:
                library_path = Path(item["lastKnownPath"]).resolve()
                if not library_path.is_relative_to(state_root):
                    raise RuntimeError("miuz registered a library outside the test directory")
                return item["id"], library_path
        return None

    def launch():
        run("open", "-n", "-a", app)
        pid = wait_for(lambda: running_pid(app), "The isolated miuz app did not launch")
        wait_for(active_library, "The isolated library was not registered and activated")
        return pid

    def interact(pid, script):
        run("osascript", "-e", f'''
            tell application "System Events"
                set appProcess to first application process whose unix id is {pid}
                repeat 40 times
                    try
                        {script}
                        return
                    on error details
                        set lastError to details
                    end try
                    delay 0.25
                end repeat
                error lastError
            end tell
        ''')

    def check_manually(pid):
        interact(pid, '''
            set frontmost of appProcess to true
            set appMenu to menu bar item 2 of menu bar 1 of appProcess
            click appMenu
            repeat with entry in menu items of menu 1 of appMenu
                set itemName to name of entry
                if itemName is not missing value and itemName starts with "检查更新" then
                    click entry
                    return
                end if
            end repeat
            set itemNames to name of menu items of menu 1 of appMenu
            key code 53
            error "The app menu has no update command: " & (itemNames as text)
        ''')

    def click_alert(pid, button):
        interact(pid, f'click button "{button}" of window 1 of appProcess')

    def wait_for_log(pid, message):
        predicate = f'processIdentifier == {pid} AND eventMessage CONTAINS "{message}"'
        wait_for(lambda: message in output(
            "/usr/bin/log", "show", "--last", "2m", "--style", "compact", "--predicate", predicate
        ), f"miuz did not report: {message}")

    def assert_open_sheet_blocks_install(pid):
        interact(pid, 'set frontmost of appProcess to true\nkeystroke "o" using command down')
        interact(pid, 'get sheet 1 of window 1 of appProcess')
        with subprocess.Popen(["osascript", "-e", f'tell application id "{bundle_id}" to quit'],
                              stderr=subprocess.PIPE, text=True) as quit_request:
            try:
                click_alert(pid, "好")
            finally:
                if quit_request.poll() is None:
                    quit_request.terminate()
        if running_pid(app) != pid or installed_build() != "1":
            raise RuntimeError("miuz installed while an import sheet was open")
        interact(pid, 'set frontmost of appProcess to true\nkey code 53')
        print("PASS open-sheet-blocks-install", flush=True)

    try:
        make_app(app, 1)
        make_app(new_app, 2)
        notes = root / "notes.md"
        notes.write_text("- Isolated miuz update fixture\n")
        packages = root / "packages"
        run(SCRIPT_DIR / "package_updates.sh", "--development", new_app, notes, packages,
            env=dict(os.environ, MIUZ_UPDATE_TEST_KEY_FILE=str(key_file)))
        feed = serve / "appcast.xml"
        archive_name = "miuz-2.0.0-macOS-arm64.zip"
        shutil.copy2(packages / archive_name, serve / archive_name)
        valid_feed = (packages / "appcast.xml").read_bytes()
        run("defaults", "write", bundle_id, "automaticUpdatesEnabled", "-bool", "false")
        run("defaults", "write", bundle_id, "automaticUpdatesPreferenceMigrated", "-bool", "true")
        with (packages / "miuz-2.0.0-macOS-arm64.sha256").open() as manifest:
            run("shasum", "-a", "256", "-c", cwd=packages, stdin=manifest)

        for scenario in ("invalid-feed-signature", "wrong-bundle", "downgrade", "dismiss", "interrupt", "install"):
            candidate = valid_feed
            if scenario == "invalid-feed-signature":
                candidate = valid_feed.replace(b"Isolated miuz", b"Changed miuz", 1)
            elif scenario == "wrong-bundle":
                candidate = valid_feed.replace(bundle_id.encode(), b"com.kains.miuz.unrelated.test", 1)
            elif scenario == "downgrade":
                candidate = re.sub(rb"<sparkle:version>2</sparkle:version>",
                                   b"<sparkle:version>0</sparkle:version>", valid_feed)
            if scenario in ("invalid-feed-signature", "wrong-bundle", "downgrade") and candidate == valid_feed:
                raise RuntimeError(f"Failed to create the {scenario} fixture")
            feed.write_bytes(candidate)
            if scenario in ("wrong-bundle", "downgrade"):
                run(tools / "sign_update", "--ed-key-file", key_file, feed)
            server.requests.clear()
            server.feed_served = False
            server.interrupt_archive = scenario == "interrupt"
            old_pid = launch()
            library = active_library()
            marker = library[1] / "fixture-data.txt"
            if not marker.exists():
                marker.write_text("miuz update fixture\n")
            check_manually(old_pid)
            wait_for(lambda: server.feed_served, "miuz did not receive the test feed")

            if scenario == "invalid-feed-signature":
                wait_for_log(old_pid, "EdDSA signature does not match")
            elif scenario == "wrong-bundle":
                wait_for_log(old_pid, "no sparkle:bundleIdentifier element in the feed matches")
            elif scenario == "downgrade":
                click_alert(old_pid, "好")
            elif scenario == "dismiss":
                click_alert(old_pid, "稍后")
            else:
                click_alert(old_pid, "下载更新")
                wait_for(lambda: f"/test/{archive_name}" in server.requests, "miuz did not request the signed ZIP")
                if scenario == "interrupt":
                    wait_for_log(old_pid, "NSURLErrorDomain")

            if scenario == "install":
                wait_for(lambda: subprocess.run(["defaults", "read", bundle_id, "updateReadyMetadata"],
                                                 capture_output=True).returncode == 0,
                         "The valid update did not become ready")
                assert_open_sheet_blocks_install(old_pid)
                quit_fixture(app, bundle_id)
                wait_for(lambda: installed_build() == "2" and running_pid(app) not in (None, old_pid),
                         "Sparkle did not replace the old app and relaunch it")
                if active_library() != library:
                    raise RuntimeError("miuz did not retain the isolated library registration")
            else:
                if installed_build() != "1" or (scenario != "interrupt" and f"/test/{archive_name}" in server.requests):
                    raise RuntimeError(f"miuz accepted an invalid or dismissed update: {scenario}")
                quit_fixture(app, bundle_id)
                wait_for(lambda: running_pid(app) is None, "The test app did not quit")
            run("codesign", "--verify", "--deep", "--strict", app)
            if marker.read_text() != "miuz update fixture\n":
                raise RuntimeError("The isolated library marker changed")
            print(f"PASS {scenario}", flush=True)
    finally:
        quit_fixture(app, bundle_id)
        wait_for(lambda: running_pid(app) is None, "The test app did not quit")
        subprocess.run(["defaults", "delete", bundle_id], capture_output=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to the Debug miuz.app from build_app.sh")
    args = parser.parse_args()
    executable = args.app / "Contents/MacOS/miuz"
    if not executable.is_file() or b"MIUZDebugLibraryRoot" not in executable.read_bytes():
        parser.error("Use the Debug miuz.app with fixture library isolation")
    identity = os.environ.get("MIUZ_UPDATE_TEST_SIGN_IDENTITY", "Apple Development")
    tools = Path(os.environ["MIUZ_SPARKLE_BIN"]).resolve()
    test_parent = Path(os.environ.get("MIUZ_UPDATE_TEST_TMPDIR", tempfile.gettempdir()))
    with tempfile.TemporaryDirectory(prefix="miuz-update-test-", dir=test_parent) as temp:
        root = Path(temp).resolve()
        handler = partial(FeedHandler, directory=root / "http")
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            server.requests = []
            Thread(target=server.serve_forever, daemon=True).start()
            try:
                test_update(root, server, args.app.resolve(), identity, tools)
            finally:
                server.shutdown()


if __name__ == "__main__":
    main()
