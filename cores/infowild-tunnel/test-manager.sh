#!/usr/bin/env bash
# Manager regressions against a real built core, with an isolated systemctl mock.
set -euo pipefail

if [[ $# -ne 1 || ! -x $1 ]]; then
    echo "Usage: $0 /path/to/infowild-tunnel" >&2
    exit 2
fi
binary=$(realpath "$1")
[[ $("$binary" --version) == "infowild-tunnel 0.2.0" ]]
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=manage.sh
source "$script_dir/manage.sh"

test_dir=$(mktemp -d)
trap 'rm -rf -- "$test_dir"' EXIT
RK_BIN=$binary
RK_CONFIG_DIR=$test_dir/config
RK_UNIT_FILE=$test_dir/systemd/infowild-tunnel@.service
mkdir -p "$test_dir/systemd"

systemctl() {
    printf '%s\n' "$*" >> "$test_dir/systemctl.log"
    if [[ ${FAIL_SERVICE:-0} == 1 && $1 == is-active ]]; then return 1; fi
    if [[ ${FAIL_RESTART:-0} == 1 && $1 == restart ]]; then return 1; fi
    return 0
}

assert_fails() {
    if "$@"; then echo "Expected failure: $*" >&2; exit 1; fi
}

# Creation generates both validated configs and installs only the local peer.
created=$(rk_create_tunnel <<'EOF'
near
1
127.0.0.1:17000
2
1
17001
127.0.0.1:17002
EOF
)
link=$(printf '%s\n' "$created" | grep '^infowild-tunnel://')
[[ $(rk_role "$RK_CONFIG_DIR/near.toml") == entry ]]
[[ -s $RK_UNIT_FILE ]]
grep -q '^resume = true$' "$RK_CONFIG_DIR/near.toml"
grep -q '^carrier = "tcp"$' "$RK_CONFIG_DIR/near.toml"
grep -q 'carrier = "quicv2"' "$RK_CONFIG_DIR/near.toml"
grep -q '^control_socket = "/run/infowild-tunnel-near.sock"$' "$RK_CONFIG_DIR/near.toml"
[[ $(stat -c '%a' "$RK_CONFIG_DIR/near.toml") == 600 ]]

# The second node joins using only the setup link and a name.
printf 'far\n%s\n' "$link" | rk_join_tunnel
[[ $(rk_role "$RK_CONFIG_DIR/far.toml") == exit ]]
grep -q '^control_socket = "/run/infowild-tunnel-far.sock"$' "$RK_CONFIG_DIR/far.toml"
"$RK_BIN" check -c "$RK_CONFIG_DIR/far.toml" >/dev/null
grep -q 'enable --now infowild-tunnel@near.service' "$test_dir/systemctl.log"
grep -q 'enable --now infowild-tunnel@far.service' "$test_dir/systemctl.log"

# Start the actual pair created by the manager and send data end to end.
# Keep test status sockets inside the private scratch directory.
sed "s|/run/infowild-tunnel-near.sock|$test_dir/near.sock|" "$RK_CONFIG_DIR/near.toml" > "$test_dir/near.toml"
sed "s|/run/infowild-tunnel-far.sock|$test_dir/far.sock|" "$RK_CONFIG_DIR/far.toml" > "$test_dir/far.toml"
python3 - "$RK_BIN" "$test_dir/near.toml" "$test_dir/far.toml" <<'PY'
import os
import socket
import socketserver
import subprocess
import sys
import threading
import time

class Echo(socketserver.BaseRequestHandler):
    def handle(self):
        while data := self.request.recv(65536):
            self.request.sendall(data)

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

binary, entry, exit_config = sys.argv[1:]
with Server(("127.0.0.1", 17002), Echo) as backend:
    threading.Thread(target=backend.serve_forever, daemon=True).start()
    processes = []
    try:
        for config in (entry, exit_config):
            processes.append(subprocess.Popen(
                [binary, "run", "-c", config],
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            ))
        payload = os.urandom(65536)
        for attempt in range(50):
            try:
                with socket.create_connection(("127.0.0.1", 17001), timeout=0.5) as client:
                    client.sendall(payload)
                    received = bytearray()
                    while len(received) < len(payload):
                        chunk = client.recv(65536)
                        if not chunk:
                            break
                        received.extend(chunk)
                    if received == payload:
                        print("Manager-created tunnel carried 64 KiB byte-exact.")
                        break
            except OSError:
                pass
            if any(p.poll() is not None for p in processes):
                raise RuntimeError("Generated tunnel process exited early")
            time.sleep(0.1)
        else:
            raise RuntimeError("Generated tunnel did not pass loopback traffic")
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
PY

# Direct mode starts the exit listener first; join data is an entry with direct dial.
created=$(rk_create_tunnel <<'EOF'
direct-exit
2
127.0.0.1:17100
3
tcp
3
127.0.0.1:17101
EOF
)
direct_link=$(printf '%s\n' "$created" | grep '^infowild-tunnel://')
[[ $(rk_role "$RK_CONFIG_DIR/direct-exit.toml") == exit ]]
printf 'direct-entry\n%s\n' "$direct_link" | rk_join_tunnel
[[ $(rk_role "$RK_CONFIG_DIR/direct-entry.toml") == entry ]]
grep -q '^dial = "entry"$' "$RK_CONFIG_DIR/direct-entry.toml"
grep -q '^listen = "127.0.0.1:17101"$' "$RK_CONFIG_DIR/direct-entry.toml"

# One Iran entry can create several independent locations, each with multiple mappings.
multi=$(rk_create_locations <<'EOF'
127.0.0.1
de
17200
2
4
17201=127.0.0.1:17210
17202=127.0.0.1:17211/both

y
nl
17300
3
tcp
4
17301=127.0.0.1:17310
17302=127.0.0.1:17311/udp

n
EOF
)
mapfile -t multi_links < <(printf '%s\n' "$multi" | grep '^infowild-tunnel://')
[[ ${#multi_links[@]} -eq 2 ]]
printf 'de-exit\n%s\n' "${multi_links[0]}" | rk_join_tunnel
printf 'nl-exit\n%s\n' "${multi_links[1]}" | rk_join_tunnel
[[ $(rk_role "$RK_CONFIG_DIR/de.toml") == entry ]]
[[ $(rk_role "$RK_CONFIG_DIR/nl.toml") == entry ]]
[[ $(rk_role "$RK_CONFIG_DIR/de-exit.toml") == exit ]]
[[ $(rk_role "$RK_CONFIG_DIR/nl-exit.toml") == exit ]]
[[ $(grep -c '^\[\[forward\]\]' "$RK_CONFIG_DIR/de.toml") == 3 ]]
[[ $(grep -c '^\[\[forward\]\]' "$RK_CONFIG_DIR/nl.toml") == 2 ]]
grep -q 'tunnel_connect = "127.0.0.1:17200"' "$RK_CONFIG_DIR/de-exit.toml"
grep -q 'tunnel_connect = "127.0.0.1:17300"' "$RK_CONFIG_DIR/nl-exit.toml"
listing=$(rk_list)
grep -q 'de .*tcp 0.0.0.0:17201' <<< "$listing"
grep -q 'nl .*udp 0.0.0.0:17302' <<< "$listing"

# A direct-mode foreign listener can be joined on the same Iran entry alongside
# the reverse locations, with its own independent multi-port mappings.
direct_multi=$(rk_create_tunnel <<'EOF'
ca-exit
2
127.0.0.1:17450
3
tcp
4
17451=127.0.0.1:17460
17452=127.0.0.1:17461/udp

EOF
)
ca_link=$(printf '%s\n' "$direct_multi" | grep '^infowild-tunnel://')
printf 'ca\n%s\n' "$ca_link" | rk_join_tunnel
[[ $(rk_role "$RK_CONFIG_DIR/ca.toml") == entry ]]
grep -q '^dial = "entry"$' "$RK_CONFIG_DIR/ca.toml"
[[ $(grep -c '^\[\[forward\]\]' "$RK_CONFIG_DIR/ca.toml") == 2 ]]

python3 - "$RK_BIN" "$RK_CONFIG_DIR" "$test_dir" <<'PY'
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import socket
import socketserver
import subprocess
import sys
import threading
import time

class TaggedTCP(socketserver.BaseRequestHandler):
    def handle(self):
        payload = bytearray()
        while data := self.request.recv(65536):
            payload.extend(data)
        self.request.sendall(self.server.tag + payload)

class TCPServer(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

class TaggedUDP(socketserver.BaseRequestHandler):
    def handle(self):
        data, sock = self.request
        sock.sendto(self.server.tag + data, self.client_address)

binary, config_dir, scratch = sys.argv[1:]
config_dir = Path(config_dir)
scratch = Path(scratch)
# Each target emits a different prefix. A response from another location fails.
flows = [
    ("tcp", 17201, 17210, b"DE-PORT1:"),
    ("tcp", 17202, 17211, b"DE-PORT2-TCP:"),
    ("udp", 17202, 17211, b"DE-PORT2-UDP:"),
    ("tcp", 17301, 17310, b"NL-PORT1:"),
    ("udp", 17302, 17311, b"NL-PORT2-UDP:"),
    ("tcp", 17451, 17460, b"CA-DIRECT-TCP:"),
    ("udp", 17452, 17461, b"CA-DIRECT-UDP:"),
]
servers, processes = [], []

def verify(flow):
    proto, entry, _, tag = flow
    payload = os.urandom(256)
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        try:
            kind = socket.SOCK_STREAM if proto == "tcp" else socket.SOCK_DGRAM
            with socket.socket(socket.AF_INET, kind) as client:
                client.settimeout(1)
                client.connect(("127.0.0.1", entry))
                client.sendall(payload)
                if proto == "tcp":
                    client.shutdown(socket.SHUT_WR)
                    response = bytearray()
                    while len(response) < len(tag) + len(payload):
                        chunk = client.recv(65536)
                        if not chunk:
                            break
                        response.extend(chunk)
                else:
                    response = client.recv(65536)
                if response:
                    assert response == tag + payload, f"Misrouted or corrupted traffic on {proto}/{entry}"
                    return f"{proto}/{entry} -> {tag.decode()} PASS"
        except OSError:
            pass
        if any(process.poll() is not None for process in processes):
            raise RuntimeError("A multi-location peer exited early")
        time.sleep(0.1)
    raise RuntimeError(f"No response on {proto}/{entry}")

try:
    for proto, _, target, tag in flows:
        if proto == "tcp":
            server = TCPServer(("127.0.0.1", target), TaggedTCP)
        else:
            server = socketserver.UDPServer(("127.0.0.1", target), TaggedUDP)
        server.tag = tag
        servers.append(server)
        threading.Thread(target=server.serve_forever, daemon=True).start()

    for name in ("de", "nl", "ca", "de-exit", "nl-exit", "ca-exit"):
        config = scratch / f"multi-{name}.toml"
        text = (config_dir / f"{name}.toml").read_text()
        config.write_text(text.replace(f"/run/infowild-tunnel-{name}.sock", str(scratch / f"{name}.sock")))
        processes.append(subprocess.Popen([binary, "run", "-c", str(config)],
                                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL))
    with ThreadPoolExecutor(max_workers=len(flows)) as pool:
        for result in pool.map(verify, flows):
            print(result)
    retired = processes.pop(3)  # DE exit; the other entry and exit services remain running
    retired.terminate()
    retired.wait(timeout=5)
    for flow in flows:
        if flow[3].startswith((b"NL", b"CA")):
            print("DE exit stopped; " + verify(flow))
finally:
    for process in processes:
        process.terminate()
    for process in processes:
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
    for server in servers:
        server.shutdown()
        server.server_close()
PY

# A user port or a transport port cannot be reused by another managed location.
assert_fails rk_create_tunnel 127.0.0.1 <<'EOF'
conflict-forward
17400
3
tcp
1
17201
127.0.0.1:17410
EOF
[[ ! -e $RK_CONFIG_DIR/conflict-forward.toml ]]
assert_fails rk_create_tunnel 127.0.0.1 <<'EOF'
conflict-tunnel
17200
3
tcp
1
17401
127.0.0.1:17410
EOF
[[ ! -e $RK_CONFIG_DIR/conflict-tunnel.toml ]]
assert_fails rk_create_tunnel 127.0.0.1 <<'EOF'
conflict-inside
17400
3
tcp
4
17401=127.0.0.1:17410
17401=127.0.0.1:17411/tcp

EOF
[[ ! -e $RK_CONFIG_DIR/conflict-inside.toml ]]

# Direct creation must also reject duplicate user ports before sending a join
# link, even though the duplicate entry listeners would run on the other host.
assert_fails rk_create_tunnel <<'EOF'
conflict-direct
2
127.0.0.1:17400
3
tcp
4
17401=127.0.0.1:17410
17401=127.0.0.1:17411/tcp

EOF
[[ ! -e $RK_CONFIG_DIR/conflict-direct.toml ]]

# A non-core listener is rejected as well (the kernel socket inventory is mocked).
ss() {
    if [[ "$*" == "-H -ltn" ]]; then
        printf 'LISTEN 0 128 0.0.0.0:17401 0.0.0.0:*\n'
    fi
    return 0
}
assert_fails rk_create_tunnel 127.0.0.1 <<'EOF'
conflict-system
17400
3
tcp
1
17401
127.0.0.1:17410
EOF
unset -f ss
[[ ! -e $RK_CONFIG_DIR/conflict-system.toml ]]

# Reserved ports also protect stopped tunnels, because config files are checked
# before the systemctl start operation.
assert_fails rk_activate_config conflict-config "$RK_CONFIG_DIR/de.toml"
[[ ! -e $RK_CONFIG_DIR/conflict-config.toml ]]

# Invalid configs and duplicate names must not alter installed configurations.
cp "$RK_CONFIG_DIR/near.toml" "$test_dir/original.toml"
printf 'role = "entry"\n' > "$test_dir/bad.toml"
assert_fails rk_activate_config invalid "$test_dir/bad.toml"
[[ ! -e $RK_CONFIG_DIR/invalid.toml ]]
assert_fails rk_activate_config near "$test_dir/bad.toml"
cmp "$test_dir/original.toml" "$RK_CONFIG_DIR/near.toml"
assert_fails rk_activate_config '../escape' "$test_dir/original.toml"
assert_fails rk_join_tunnel <<'EOF'
bad-link
infowild-tunnel://not-valid!!!
EOF
[[ ! -e $RK_CONFIG_DIR/bad-link.toml ]]

# A service failure rolls back the newly created configuration.
sed -e 's/:17000/:17500/g' -e 's/:17001/:17501/g' -e 's/:17002/:17502/g' "$test_dir/original.toml" > "$test_dir/service-failure.toml"
FAIL_SERVICE=1
assert_fails rk_activate_config failed "$test_dir/service-failure.toml"
unset FAIL_SERVICE
[[ ! -e $RK_CONFIG_DIR/failed.toml ]]
grep -q 'disable --now infowild-tunnel@failed.service' "$test_dir/systemctl.log"

# Fail closed on a missing/mismatched checksum.
printf 'binary\n' > "$test_dir/asset"
assert_fails rk_verify_asset "$test_dir/asset"
( cd "$test_dir"; sha256sum asset > asset.sha256 )
rk_verify_asset "$test_dir/asset"
printf 'changed\n' > "$test_dir/asset"
assert_fails rk_verify_asset "$test_dir/asset"

# Verify installation and binary rollback without touching real system paths.
asset_dir=$(dirname -- "$binary")
arch=$(rk_arch)
if [[ -f $asset_dir/infowild-tunnel-control-linux-$arch.sha256 ]]; then
    mkdir -p "$test_dir/bin" "$test_dir/update"
    RK_BIN=$test_dir/bin/infowild-tunnel
    RK_CONTROL=$test_dir/bin/infowild-tunnel-control
    RK_CONFIG_DIR=$test_dir/install-config
    rk_install_binaries "$asset_dir"
    cmp "$RK_BIN" "$asset_dir/infowild-tunnel-linux-$arch"
    cmp "$RK_CONTROL" "$asset_dir/infowild-tunnel-control-linux-$arch"
    cp "$test_dir/original.toml" "$RK_CONFIG_DIR/upgrade.toml"
    for tool in infowild-tunnel infowild-tunnel-control; do
        candidate="$test_dir/update/$tool-linux-$arch"
        printf '#!/bin/sh\nprintf "candidate binary\\n"\n' > "$candidate"
        ( cd "$test_dir/update"; sha256sum "$tool-linux-$arch" > "$tool-linux-$arch.sha256" )
    done
    FAIL_RESTART=1
    assert_fails rk_install_binaries "$test_dir/update"
    unset FAIL_RESTART
    cmp "$RK_BIN" "$asset_dir/infowild-tunnel-linux-$arch"
    cmp "$RK_CONTROL" "$asset_dir/infowild-tunnel-control-linux-$arch"
fi

printf 'Manager tests passed (isolated systemctl; no services installed).\n'

