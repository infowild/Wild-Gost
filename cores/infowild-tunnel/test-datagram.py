#!/usr/bin/env python3
"""Loopback smoke tests for the two socket-based Shabdiz carriers."""
import os
from pathlib import Path
import socket
import socketserver
import subprocess
import sys
import tempfile
import threading
import time


class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        data, sock = self.request
        sock.sendto(data, self.client_address)


def free_port(kind, excluded):
    while True:
        with socket.socket(socket.AF_INET, kind) as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
            if port not in excluded:
                return port


def check(binary, carrier):
    with tempfile.TemporaryDirectory(prefix="wild-shabdiz-") as directory:
        folder = Path(directory)
        with socketserver.UDPServer(("127.0.0.1", 0), Echo) as backend:
            target = backend.server_address[1]
            tunnel = free_port(socket.SOCK_STREAM if carrier == "shabdiz-tcp" else socket.SOCK_DGRAM, {target})
            forward = free_port(socket.SOCK_DGRAM, {target, tunnel})
            threading.Thread(target=backend.serve_forever, daemon=True).start()
            pair = subprocess.check_output(
                [binary, "init", "--tunnel-addr", f"127.0.0.1:{tunnel}", "--carrier", carrier,
                 "--forward", f"127.0.0.1:{forward}=127.0.0.1:{target}/udp"],
                text=True,
            )
            configs = {}
            for line in pair.splitlines():
                if line.startswith("########## entry.toml"):
                    role = "entry"
                    configs[role] = []
                elif line.startswith("########## exit.toml"):
                    role = "exit"
                    configs[role] = []
                else:
                    configs[role].append(line)
            processes = []
            try:
                for role in ("entry", "exit"):
                    config = folder / f"{role}.toml"
                    config.write_text(f'control_socket = "{folder / (role + ".sock")}"\n'
                                      + "\n".join(configs[role]) + "\n")
                    subprocess.run([binary, "check", "-c", str(config)], stdout=subprocess.DEVNULL, check=True)
                    processes.append(subprocess.Popen([binary, "run", "-c", str(config)],
                                                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
                payload = os.urandom(128)
                with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as client:
                    client.settimeout(0.5)
                    deadline = time.monotonic() + 15
                    while time.monotonic() < deadline:
                        client.sendto(payload, ("127.0.0.1", forward))
                        try:
                            if client.recv(65536) == payload:
                                print(f"{carrier}: UDP echo PASS")
                                return
                        except socket.timeout:
                            pass
                        if any(process.poll() is not None for process in processes):
                            raise RuntimeError(f"{carrier} peer exited early")
                    raise RuntimeError(f"{carrier} did not echo a datagram")
            finally:
                for process in processes:
                    process.terminate()
                for process in processes:
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                backend.shutdown()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit("Usage: test-datagram.py /path/to/infowild-tunnel")
    for carrier in ("shabdiz-udp", "shabdiz-tcp"):
        check(str(Path(sys.argv[1]).resolve()), carrier)

