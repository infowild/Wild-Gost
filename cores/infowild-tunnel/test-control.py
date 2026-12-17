#!/usr/bin/env python3
"""Exercise the patched panel auth over localhost HTTPS."""
import json
import os
from pathlib import Path
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request


def request(url, body=None, token=None):
    headers = {}
    if body is not None:
        headers["Content-Type"] = "application/json"
        body = json.dumps(body).encode("utf-8")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, data=body, headers=headers)
    # The test panel generates a temporary self-signed certificate on loopback.
    context = ssl._create_unverified_context()
    try:
        with urllib.request.urlopen(req, context=context, timeout=2) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as exc:
        return exc.code, exc.read()


def main(binary):
    with tempfile.TemporaryDirectory(prefix="infowild-tunnel-panel-") as directory:
        folder = Path(directory)
        with socket.socket() as ephemeral:
            ephemeral.bind(("127.0.0.1", 0))
            port = ephemeral.getsockname()[1]
        invalid = folder / "public.toml"
        refused = subprocess.run(
            [binary, "init", "-c", str(invalid), "--listen", f"0.0.0.0:{port}", "--password", ""],
            capture_output=True,
            timeout=10,
        )
        assert refused.returncode != 0 and not invalid.exists()
        invalid.write_text(f'listen = "0.0.0.0:{port}"\npassword = ""\n')
        refused = subprocess.run([binary, "serve", "-c", str(invalid)], capture_output=True, timeout=10)
        assert refused.returncode != 0

        config = folder / "control.toml"
        subprocess.run(
            [binary, "init", "-c", str(config), "--listen", f"127.0.0.1:{port}",
             "--username", "test-user", "--password", "test-password-123"],
            stdout=subprocess.DEVNULL, check=True, timeout=10,
        )
        if os.name == "posix":
            assert stat.S_IMODE(config.stat().st_mode) == 0o600
        process = subprocess.Popen([binary, "serve", "-c", str(config)], stdout=subprocess.DEVNULL,
                                   stderr=subprocess.DEVNULL)
        url = f"https://127.0.0.1:{port}"
        try:
            for _ in range(30):
                try:
                    assert request(url + "/api/status")[0] == 401
                    code, page = request(url + "/")
                    assert code == 200 and b"<title>Infowild Tunnel Control Center</title>" in page
                    break
                except OSError:
                    if process.poll() is not None:
                        raise RuntimeError("Patched panel exited while starting")
                    time.sleep(0.2)
            else:
                raise RuntimeError("Patched panel did not start")
            login = {"username": "test-user", "password": "test-password-123"}
            code, body = request(url + "/api/login", login)
            assert code == 200
            token = json.loads(body)["token"]
            assert len(token) == 64 and all(c in "0123456789abcdef" for c in token)
            assert request(url + "/api/status", token=token)[0] == 200
            assert request(url + "/api/status", token="invalid")[0] == 401
            bad = {"username": "test-user", "password": "wrong"}
            for _ in range(10):
                assert request(url + "/api/login", bad)[0] == 401
            assert request(url + "/api/login", bad)[0] == 429
            assert request(url + "/api/status", token=token)[0] == 200
        finally:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
    print("Patched panel auth: public empty password refused, private config, token and rate limit PASS.")


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: test-control.py /path/to/infowild-tunnel-control")
    main(str(Path(sys.argv[1]).resolve()))

