"""Exercise the built helper with an isolated home and no notification service."""
import subprocess
import sys
import tempfile
import time
from pathlib import Path

helper = Path(sys.argv[1])
with tempfile.TemporaryDirectory() as home:
    marker = Path(home) / '.cache/audio-notify-toggle-enabled'
    command = [str(helper), str(marker)]
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as owner:
        try:
            assert owner.stdout.read(1) == b'\x01'
            assert marker.is_file() and marker.stat().st_mode & 0o077 == 0
            duplicate = subprocess.run(command, input=b'', capture_output=True, timeout=3)
            assert duplicate.returncode == 1 and marker.is_file()
            marker.unlink()
            deadline = time.monotonic() + 3
            while not marker.is_file() and time.monotonic() < deadline:
                time.sleep(0.02)
            assert marker.is_file()
            owner.stdin.close()
            assert owner.wait(timeout=3) == 0
            assert not marker.exists()
        finally:
            if owner.poll() is None:
                owner.kill()
    print('Marker lifecycle passed.')
