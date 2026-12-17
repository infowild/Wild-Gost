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
FAIL_SERVICE=1
assert_fails rk_activate_config failed "$test_dir/original.toml"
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

