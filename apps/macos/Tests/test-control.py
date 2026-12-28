"""Exercise the CLI against the isolated Swift integration listener."""
import json
from pathlib import Path
import platform
import socket
import subprocess

cli = Path.home() / "audio-notifications"
endpoint = Path.home() / ".cache/audio-notifications/control.sock"
assert endpoint.parent.stat().st_mode & 0o077 == 0


def run(*args, fail=False):
    result = subprocess.run([cli, *args], capture_output=True, timeout=8)
    if fail:
        assert result.returncode and not result.stdout, result
        return
    assert result.returncode == 0, result.stderr
    return json.loads(result.stdout)


state = run()
assert state["listening"] and state["connected"] and state["mode"] == "mac-only"
assert "token" not in state and "messages" not in state and "text" not in state
direct = subprocess.check_output([cli.resolve(), "--cli", "status"], timeout=8)
assert json.loads(direct)["pid"] == state["pid"] == run("start")["pid"]
run("mac-only", "toggle", fail=True)
run("quit", "now", fail=True)
run("history", "101", fail=True)
run("replay", "missing", fail=True)
assert run("status")["macOnly"]
assert run("mac-only", "off")["mode"] == "both"
assert run("kokoro", "on")["kokoro"]
assert not run("kokoro", "off")["kokoro"]
if tuple(map(int, platform.mac_ver()[0].split(".")[:2])) >= (14, 2):
    assert run("mute-others", "on")["muteOthers"]
assert not run("mute-others", "off")["muteOthers"]
assert not run("pause")["listening"]
paused = run("pause")
assert paused["connection"] == "Paused" and paused["connected"] and paused["mode"] == "away"
message = run("history", "1")["messages"][0]
assert message["text"] == "Incoming takes priority"
assert run("replay", "latest")["replayID"] == message["id"]
assert "replayID" not in run("stop-replay")
assert run("resume")["listening"] and run("resume")["listening"]
for invalid in (b"{", b"x" * 4097):
    with socket.socket(socket.AF_UNIX) as client:
        client.settimeout(3)
        client.connect(str(endpoint))
        client.sendall(invalid)
        client.shutdown(socket.SHUT_WR)
        assert "error" in json.load(client.makefile("rb"))
assert run("status")["pid"] == state["pid"]
print("PASS: private socket, live switches, pause, replay, resume and rejected commands")
