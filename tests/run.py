"""Run Godot 4.7/GUT tests with isolated user data and a loopback fixture."""
import argparse
from collections import Counter, defaultdict
from contextlib import contextmanager
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import re
import shutil
import ssl
import struct
import subprocess
from tempfile import TemporaryDirectory
import threading
import time
import uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


ROOT = Path(__file__).resolve().parents[1]
ADDON = "game_telemetry_sdk"
TRANSIENT = {
    "HTTP500": 500, "HTTP503": 503, "HTTP408": 408, "HTTP502": 502,
    "HTTP201": 201, "HTTP204": 204,
}
SUSPEND = {"HTTP401": 401, "HTTP403": 403, "HTTP404": 404, "HTTP405": 405, "HTTP415": 415}
FIXTURE_CASES = (
    set(TRANSIENT) | set(SUSPEND) | {
        "incomplete", "receipt_count", "receipt_type", "receipt_json", "too_large_response",
        "timeout", "rate_limit", "redirect", "global422", "proxy413",
    }
)


class Traffic:
    def __init__(self):
        self.lock = threading.Lock()
        self.calls = Counter()
        self.times = defaultdict(list)
        self.events = defaultdict(list)
        self.errors = []
        self.bodies = defaultdict(list)


class Handler(BaseHTTPRequestHandler):
    def log_message(self, format, *args):
        pass

    def do_GET(self):
        with self.server.traffic.lock:
            self.server.traffic.errors.append("unexpected GET or followed redirect")
        self.reply(404, {})

    def do_POST(self):
        traffic = self.server.traffic
        try:
            assert self.path == "/v1/events"
            assert self.headers.get("Content-Type") == "application/json"
            assert self.headers.get("Content-Encoding") in (None, "identity")
            auth = self.headers["Authorization"]
            assert auth in ("Bearer fixture-test-key", "Bearer fixture-rotated-key")
            raw = self.rfile.read(int(self.headers["Content-Length"]))
            wire = json.loads(raw, object_pairs_hook=self.unique_keys, parse_constant=self.invalid_number)
            assert set(wire) == {"events"} and wire["events"]
            events = wire["events"]
            name = events[0]["event_name"]
            if name == "rotate":
                assert auth == "Bearer fixture-rotated-key"
            with traffic.lock:
                traffic.calls[name] += 1
                attempt = traffic.calls[name]
                traffic.times[name].append(time.monotonic())
                traffic.bodies[name].append(raw)
                for event in events:
                    assert str(uuid.UUID(event["event_id"])) == event["event_id"]
                    assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{6}Z", event["timestamp"])
                    assert "project_id" not in event and "ingested_at" not in event
                    traffic.events[event["event_name"]].append(event)
            if name == "byte_cap":
                assert len(events) == 1 and len(raw) <= 1024
            if name.startswith("batch413") and any(event["event_name"].endswith(".bad") for event in events):
                self.reply(413, {"error": {"code": "event_too_large"}})
                return
            if name.startswith("field422"):
                for index, event in enumerate(events):
                    if event["event_name"].endswith(".bad"):
                        self.reply(422, {"error": {"fields": [{"path": f"events[{index}].properties"}]}})
                        return
            if name == "slow":
                time.sleep(0.75)
            elif name in ("slow.fenced", "overflow.last", "after_snapshot"):
                time.sleep(0.5)
            if attempt == 1 and self.first_reply(name):
                return
            self.reply(202, {"accepted": len(events)})
        except OSError:
            # Cancellation and deliberately large or truncated responses can close the socket.
            pass
        except (AssertionError, KeyError, ValueError, TypeError) as exc:
            with traffic.lock:
                traffic.errors.append(f"invalid fixture request ({type(exc).__name__})")
            self.reply(400, {})

    def first_reply(self, name):
        if name in TRANSIENT or name in SUSPEND:
            self.reply((TRANSIENT | SUSPEND)[name], {})
        elif name == "incomplete":
            self.reply(202, b'{"accepted":1}', content_length=100)
        elif name == "receipt_count":
            self.reply(202, {"accepted": 2})
        elif name == "receipt_type":
            self.reply(202, b'{"accepted":1.0}')
        elif name == "receipt_json":
            self.reply(202, b'{"accepted":1,}')
        elif name == "too_large_response":
            self.reply(202, b"x" * 17000)
        elif name == "timeout":
            time.sleep(2.5)
            self.reply(202, {"accepted": 1})
        elif name == "rate_limit":
            self.reply(429, {}, headers={"Retry-After": "1"})
        elif name == "redirect":
            self.reply(302, {}, headers={"Location": "/redirect-target"})
        elif name == "global422":
            self.reply(422, {"error": {"fields": [{"path": "events"}]}})
        elif name == "proxy413":
            self.reply(413, b"<html>proxy</html>")
        else:
            return False
        return True

    def reply(self, status, body, *, content_length=None, headers=None):
        if not isinstance(body, bytes):
            body = json.dumps(body).encode("ascii")
        if status == 204:
            body = b""
        self.send_response(status)
        self.send_header("Content-Length", str(len(body) if content_length is None else content_length))
        self.send_header("Connection", "close")
        for key, value in (headers or {}).items():
            self.send_header(key, value)
        self.end_headers()
        if body:
            self.wfile.write(body)

    @staticmethod
    def unique_keys(pairs):
        result = dict(pairs)
        assert len(pairs) == len(result)
        return result

    @staticmethod
    def invalid_number(_):
        raise ValueError("nonfinite JSON")


@contextmanager
def fixture(traffic, context=None):
    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    server.traffic = traffic
    if context:
        server.socket = context.wrap_socket(server.socket, server_side=True)
    worker = threading.Thread(target=server.serve_forever, daemon=True)
    worker.start()
    try:
        scheme = "https" if context else "http"
        yield f"{scheme}://127.0.0.1:{server.server_port}/v1/events"
    finally:
        server.shutdown()
        server.server_close()
        worker.join()


def make_tls(temp):
    openssl = shutil.which("openssl")
    if not openssl and os.name == "nt" and shutil.which("git"):
        candidate = Path(shutil.which("git")).parent.parent / "usr/bin/openssl.exe"
        openssl = str(candidate) if candidate.exists() else None
    if not openssl:
        return None, None
    cert, key = temp / "fixture.crt", temp / "fixture.key"
    subprocess.run([openssl, "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                    "-days", "2", "-keyout", str(key), "-out", str(cert),
                    "-subj", "/CN=127.0.0.1", "-addext", "subjectAltName=DNS:127.0.0.1,IP:127.0.0.1"],
                   check=True, capture_output=True)
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    return context, cert


def isolated_env(temp):
    env = os.environ.copy()
    for name, directory in [("APPDATA", "appdata"), ("LOCALAPPDATA", "localappdata"), ("XDG_DATA_HOME", "data"),
                            ("XDG_CONFIG_HOME", "config"), ("XDG_CACHE_HOME", "cache")]:
        env[name] = str(temp / directory)
        Path(env[name]).mkdir()
    return env


def run(godot, project, env, *args, timeout=120):
    return subprocess.run([godot, "--headless", "--path", str(project), *args],
                          env=env, check=True, timeout=timeout)


def verify(traffic):
    assert not traffic.errors, traffic.errors
    for name in FIXTURE_CASES:
        assert traffic.calls[name] == 2, (name, traffic.calls[name])
        assert traffic.bodies[name][0] == traffic.bodies[name][1], name
    assert traffic.times["rate_limit"][1] - traffic.times["rate_limit"][0] >= 1.0
    first, second = traffic.events["typed"][0], traffic.events["typed.second"][0]
    assert first["player_id"] == "first" and first["run_id"] == "run-42"
    assert "player_id" not in second and "run_id" not in second
    assert first["session_id"] == second["session_id"]
    assert first["environment"] == second["environment"] == "test"
    values = first["properties"]["types"]
    assert list(map(type, values)) == [int] * 4 + [float] * 5 + [bool, bool, type(None), dict, list]
    assert values == [
        -(2**63), 2**63 - 1, 2**53 + 1, 1, 1.0, 1.2345678901234567,
        math.ulp(0.0), float.fromhex("0x1.fffffffffffffp+1023"), -0.0, True, False, None, {}, [],
    ]
    assert math.copysign(1, values[8]) < 0
    assert first["properties"]["🪼"] == "é\x01\x0b\\v\n"
    assert second["properties"] == {"": ""}
    expected = [struct.unpack_from("<d", sha256(str(i).encode("ascii")).digest())[0] for i in range(512)]
    actual = traffic.events["binary64"][0]["properties"]["numbers"]
    assert all(type(number) is float for number in actual)
    assert list(map(float.hex, actual)) == [number.hex() for number in expected if math.isfinite(number)]
    assert "evicted" not in traffic.events and "must_not_send" not in traffic.events
    assert traffic.calls["count_cap.first"] == 1 and "count_cap.last" in traffic.events
    assert traffic.calls["byte_cap"] == 3
    assert traffic.calls["tls.must_fail"] == 0
    for prefix in ("batch413", "field422"):
        for suffix in ("first", "bad", "last"):
            versions = traffic.events[f"{prefix}.{suffix}"]
            assert versions and all(event == versions[0] for event in versions)
    print("Fixture verified independently parsed JSON types, exact retry bodies, split events, and Retry-After.", flush=True)


def verify_processes(godot, temp, env, traffic):
    args = ("-s", "res://tests/process_probe.gd", "--")
    user_dir = next(Path(env["APPDATA"] if os.name == "nt" else env["XDG_DATA_HOME"]).rglob("game-telemetry-sdk"))
    state, scratch = user_dir / "telemetry/queue.bin", user_dir / "telemetry/queue.tmp"
    run(godot, ROOT, env, *args, "write")
    assert state.is_file() and b"fixture-test-key" not in state.read_bytes()
    wire = (user_dir / "expected-wire.json").read_bytes()
    run(godot, ROOT, env, *args, "read")
    assert traffic.bodies["restart"][0] == wire
    before, after = traffic.events["restart"][0], traffic.events["identity_after_restart"][0]
    assert before["player_id"] == after["player_id"] and before["session_id"] != after["session_id"]
    run(godot, ROOT, env, *args, "write")
    state.replace(scratch)
    valid = scratch.read_bytes()
    state.write_bytes(b"x" * len(valid))
    run(godot, ROOT, env, *args, "recover")
    assert traffic.bodies["restart"][1] == (user_dir / "expected-wire.json").read_bytes()
    state.write_bytes(b"x" * len(valid))
    run(godot, ROOT, env, *args, "corrupt")
    run(godot, ROOT, env, *args, "write")
    run(godot, ROOT, env, *args, "check_disabled")
    run(godot, ROOT, env, *args, "check_empty")
    run(godot, ROOT, env, *args, "write_expired")
    run(godot, ROOT, env, *args, "check_expired")
    run(godot, ROOT, env, *args, "write_isolated")
    run(godot, ROOT, env, *args, "deny")
    assert (user_dir / "telemetry/opt-out").is_file() and not state.exists() and not scratch.exists()
    run(godot, ROOT, env, *args, "check_denied")
    with (temp / "writer.log").open("w", encoding="utf-8") as output:
        writer = subprocess.Popen([godot, "--headless", "--path", str(ROOT), *args, "lock_hold"],
                                  env=env, stdout=output, stderr=subprocess.STDOUT)
        try:
            deadline = time.monotonic() + 8
            while "WRITER_READY" not in (temp / "writer.log").read_text(encoding="utf-8"):
                assert writer.poll() is None and time.monotonic() < deadline, "writer failed to initialize"
                time.sleep(0.05)
            run(godot, ROOT, env, *args, "lock_contender")
            writer.kill()
            writer.wait()
            run(godot, ROOT, env, *args, "check_denied")
        finally:
            if writer.poll() is None:
                writer.kill()
                writer.wait()
    (user_dir / "telemetry/opt-out").unlink()
    run(godot, ROOT, env, *args, "bench")
    print("Separate processes verified restart/recovery, identity, consent, storage disablement, and single-writer ownership.")


def verify_clean_project(godot, temp, env):
    project = temp / "clean"
    shutil.copytree(ROOT / "addons" / ADDON, project / "addons" / ADDON,
                    ignore=shutil.ignore_patterns("telemetry.cfg"))
    driver = project / "addons/probe"
    driver.mkdir()
    shutil.copy2(ROOT / "tests/plugin_probe.gd", driver)
    (driver / "plugin.cfg").write_text('[plugin]\nname="Probe"\nscript="plugin_probe.gd"\n', encoding="utf-8")
    (project / "settings").mkdir()
    (project / "settings/existing.cfg").write_bytes(b"# unchanged\n")
    (project / "unrelated.gd").write_text("extends Node\n", encoding="utf-8")
    (project / "project.godot").write_text(
        'config_version=5\n[application]\nconfig/name="sdk-clean-install"\nconfig/version="fixture"\n'
        'config/features=PackedStringArray("4.7", "GL Compatibility")\n[rendering]\n'
        'renderer/rendering_method="gl_compatibility"\n[editor_plugins]\n'
        'enabled=PackedStringArray("res://addons/probe/plugin.cfg")\n', encoding="utf-8")
    run(godot, project, env, "--editor", timeout=30)


def verify_windows_export(godot, temp, env, traffic):
    version = subprocess.check_output([godot, "--version"], text=True).strip()
    template_version = version.split(".official", 1)[0]
    installed_templates = Path(os.environ["APPDATA"]) / "Godot/export_templates" / template_version
    isolated_templates = Path(env["APPDATA"]) / "Godot/export_templates" / template_version
    isolated_templates.mkdir(parents=True)
    for name in ("windows_debug_x86_64.exe", "windows_release_x86_64.exe"):
        source = installed_templates / name
        if not source.is_file():
            raise SystemExit(f"Install the matching Windows export template: {source}")
        shutil.copy2(source, isolated_templates / name)
    project = temp / "export-project"
    shutil.copytree(ROOT / "addons" / ADDON, project / "addons" / ADDON,
                    ignore=shutil.ignore_patterns("telemetry.cfg"))
    (project / "settings").mkdir()
    (project / "settings/base.cfg").write_text("[collection]\nenabled=false\n", encoding="utf-8")
    (project / "settings/selected.cfg").write_text(
        f'[connection]\nendpoint="{env["TELEMETRY_TEST_HTTP"]}"\n'
        'project_identifier="export-fixture"\ningestion_key="fixture-test-key"\n[collection]\nenabled=true\n',
        encoding="utf-8")
    shutil.copy2(ROOT / "tests/export_probe.gd", project / "export_probe.gd")
    (project / "export_probe.tscn").write_text(
        '[gd_scene load_steps=2 format=3]\n[ext_resource type="Script" path="res://export_probe.gd" id="1"]\n'
        '[node name="Probe" type="Node"]\nscript=ExtResource("1")\n', encoding="utf-8")
    (project / "project.godot").write_text(
        'config_version=5\n[application]\nconfig/name="sdk-export-fixture"\n'
        'run/main_scene="res://export_probe.tscn"\nconfig/features=PackedStringArray("4.7", "GL Compatibility")\n'
        f'[autoload]\nTelemetry="*res://addons/{ADDON}/telemetry.gd"\n'
        '[telemetry]\nconfig/path="res://settings/base.cfg"\n'
        'config/path.telemetry_fixture="res://settings/selected.cfg"\n'
        '[rendering]\nrenderer/rendering_method="gl_compatibility"\n', encoding="utf-8")
    (project / "export_presets.cfg").write_text(
        '[preset.0]\nname="Windows fixture"\nplatform="Windows Desktop"\n'
        'custom_features="telemetry_fixture"\nexport_filter="all_resources"\n'
        'include_filter="settings/selected.cfg"\nexclude_filter="settings/base.cfg,*.cfg.example"\n'
        '[preset.0.options]\nbinary_format/architecture="x86_64"\n',
        encoding="utf-8")
    executable = temp / "sdk-export-fixture.exe"
    run(godot, project, env, "--editor", "--import")
    run(godot, project, env, "--export-release", "Windows fixture", str(executable))
    subprocess.run([str(executable), "--headless", "--log-file", str(temp / "export.log")],
                   env=env, check=True, timeout=30)
    assert traffic.calls["exported_config"] == 1
    print("Windows release executable verified build-specific res:// configuration and real fixture delivery.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--godot", default=shutil.which("godot") or "godot", help="Godot 4.7+ executable")
    parser.add_argument("--export-windows", action="store_true", help="Verify a Windows release export with installed templates")
    parser.add_argument("--live", action="store_true", help="Run only the disposable live ingestion probe")
    options = parser.parse_args()
    options.godot = shutil.which(options.godot) or options.godot
    if options.export_windows and os.name != "nt":
        parser.error("--export-windows requires a Windows test host.")
    if options.live:
        required = ("TELEMETRY_ENDPOINT", "TELEMETRY_PROJECT", "TELEMETRY_INGESTION_KEY")
        if not all(os.environ.get(name) for name in required):
            parser.error("Live ingestion needs the full endpoint, disposable project identifier, and key.")
        with TemporaryDirectory(prefix="telemetry-live-") as directory:
            temp = Path(directory)
            project = temp / "project"
            shutil.copytree(ROOT / "addons" / ADDON, project / "addons" / ADDON,
                            ignore=shutil.ignore_patterns("telemetry.cfg"))
            shutil.copy2(ROOT / "tests/live.gd", project)
            (project / "project.godot").write_text(
                'config_version=5\n[application]\nconfig/name="sdk-live-probe"\n'
                'config/features=PackedStringArray("4.7", "GL Compatibility")\n'
                f'[autoload]\nTelemetry="*res://addons/{ADDON}/telemetry.gd"\n',
                encoding="utf-8")
            run(options.godot, project, isolated_env(temp), "-s", "res://live.gd")
        return
    if not (ROOT / "addons/gut/gut_cmdln.gd").is_file():
        parser.error("Install GUT 9.7.0 in addons/gut first (see README.md).")
    with TemporaryDirectory(prefix="telemetry-fixture-") as directory:
        temp = Path(directory)
        env = isolated_env(temp)
        traffic = Traffic()
        tls_context, cert = make_tls(temp)
        with fixture(traffic) as http:
            env["TELEMETRY_TEST_HTTP"] = http
            run(options.godot, ROOT, env, "--editor", "--import")
            arguments = ("-s", "res://addons/gut/gut_cmdln.gd", "-gdir=res://tests", "-gexit", "-glog=1")
            if tls_context:
                with fixture(traffic, tls_context) as tls:
                    env["TELEMETRY_TEST_TLS"] = tls
                    run(options.godot, ROOT, env, *arguments)
                    trusted = temp / "trusted"
                    trusted.mkdir()
                    for name in ("addons", "tests", "demo"):
                        shutil.copytree(ROOT / name, trusted / name, ignore=shutil.ignore_patterns("telemetry.cfg", "__pycache__"))
                    shutil.copy2(ROOT / "icon.svg", trusted)
                    project = (ROOT / "project.godot").read_text(encoding="utf-8")
                    shutil.copy2(cert, trusted / "fixture.crt")
                    (trusted / "project.godot").write_text(
                        project + '\n[network]\n\ntls/certificate_bundle_override="res://fixture.crt"\n', encoding="utf-8")
                    env["TELEMETRY_TEST_TRUSTED"] = "1"
                    run(options.godot, trusted, env, "--editor", "--import")
                    run(options.godot, trusted, env, "-s", "res://addons/gut/gut_cmdln.gd",
                        "-gtest=res://tests/test_delivery.gd", "-gunit_test_name=test_tls_verification_toggle",
                        "-gexit", "-glog=1")
                    assert traffic.calls["tls"] == 2
            else:
                run(options.godot, ROOT, env, *arguments)
            verify(traffic)
            verify_processes(options.godot, temp, env, traffic)
            verify_clean_project(options.godot, temp, env)
            if options.export_windows:
                verify_windows_export(options.godot, temp, env, traffic)


if __name__ == "__main__":
    main()

