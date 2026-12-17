#!/usr/bin/env bash
# Infowild Tunnel manager for Wild-Gost.

RK_MANAGER_VERSION=0.2.1
RK_BIN=/usr/local/bin/infowild-tunnel
RK_CONTROL=/usr/local/bin/infowild-tunnel-control
RK_CONFIG_DIR=/etc/wild-gost/infowild-tunnel
RK_UNIT_FILE=/etc/systemd/system/infowild-tunnel@.service
RK_RELEASE=https://github.com/infowild/Wild-Gost/releases/latest/download
RK_SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

rk_error() { printf 'Error: %s\n' "$*" >&2; return 1; }

rk_prompt() {
    local label=$1 default=$2
    REPLY=
    IFS= read -r -p "$label [$default] (0=Back): " REPLY || return 1
    [[ $REPLY != 0 ]] || return 1
    REPLY=${REPLY:-$default}
    [[ -n $REPLY ]]
}

rk_name_valid() {
    [[ $1 =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]{0,39}$ ]]
}

rk_port_valid() {
    [[ $1 =~ ^[0-9]{1,5}$ ]] && (( 10#$1 >= 1 && 10#$1 <= 65535 ))
}

rk_address_valid() {
    [[ $1 =~ ^([a-zA-Z0-9][a-zA-Z0-9._-]*|\[[0-9a-fA-F:.]+\]):[0-9]{1,5}$ ]] &&
        rk_port_valid "${1##*:}"
}

rk_role() {
    awk -F'"' '/^role[[:space:]]*=/ {print $2; exit}' "$1"
}

rk_unit() { printf 'infowild-tunnel@%s.service\n' "$1"; }

rk_setup_dir() {
    install -d -m 0700 "$RK_CONFIG_DIR"
}

rk_install_unit() {
    local staged
    staged=$(mktemp "${RK_UNIT_FILE}.XXXXXX") || return 1
    cat > "$staged" <<EOF
[Unit]
Description=Infowild Tunnel (%i)
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=$RK_BIN run -c $RK_CONFIG_DIR/%i.toml
Environment=RUST_LOG=info
Restart=on-failure
RestartSec=2
LimitNOFILE=1048576

[Install]
WantedBy=multi-user.target
EOF
    chmod 0644 "$staged" && mv -f -- "$staged" "$RK_UNIT_FILE" || {
        rm -f -- "$staged"
        return 1
    }
    systemctl daemon-reload
}

rk_verify_asset() {
    local file=$1 actual expected
    [[ -s $file && -s $file.sha256 ]] || { rk_error "Missing binary or checksum: $file"; return 1; }
    read -r expected _ < "$file.sha256" || return 1
    [[ $expected =~ ^[a-fA-F0-9]{64}$ ]] || { rk_error "Invalid SHA-256 file"; return 1; }
    actual=$(sha256sum "$file") || return 1
    [[ ${actual%% *} == "${expected,,}" ]] || { rk_error "Checksum mismatch for $file"; return 1; }
}

rk_arch() {
    case $(uname -m) in
        x86_64) echo amd64 ;;
        aarch64|arm64) echo arm64 ;;
        *) uname -m ;;
    esac
}

rk_install_binaries() (
    set -e
    local work=$1 arch bin control cfg unit old_bin old_control installed_bin installed_control
    local -a active=()
    arch=$(rk_arch)
    bin=$work/infowild-tunnel-linux-$arch
    control=$work/infowild-tunnel-control-linux-$arch
    rk_verify_asset "$bin" || exit 1
    rk_verify_asset "$control" || exit 1

    # Stage the executable beside its final destination so renames are atomic.
    installed_bin=
    installed_control=
    old_bin=
    old_control=
    trap 'rm -f -- "$installed_bin" "$installed_control" "$old_bin" "$old_control"' EXIT
    installed_bin=$(mktemp "${RK_BIN}.XXXXXX") || exit 1
    installed_control=$(mktemp "${RK_CONTROL}.XXXXXX") || exit 1
    old_bin=$(mktemp "${RK_BIN}.backup.XXXXXX") || exit 1
    old_control=$(mktemp "${RK_CONTROL}.backup.XXXXXX") || exit 1
    install -m 0755 "$bin" "$installed_bin" || exit 1
    install -m 0755 "$control" "$installed_control" || exit 1
    "$installed_bin" --version || exit 1
    "$installed_control" --version || exit 1
    rk_setup_dir || exit 1
    # Serialize installs, tunnel creation, and removal across menu sessions.
    exec 9>"$RK_CONFIG_DIR/.lock" || exit 1
    flock -x 9 || exit 1
    for cfg in "$RK_CONFIG_DIR"/*.toml; do
        [[ -f $cfg ]] || continue
        "$installed_bin" check -c "$cfg" >/dev/null || exit 1
        unit=$(rk_unit "$(basename "$cfg" .toml)")
        if systemctl is-active --quiet "$unit"; then active+=("$unit"); fi
    done
    rk_install_unit || exit 1
    if [[ -x $RK_BIN ]]; then cp -p -- "$RK_BIN" "$old_bin" || exit 1; fi
    if [[ -x $RK_CONTROL ]]; then cp -p -- "$RK_CONTROL" "$old_control" || exit 1; fi
    mv -f -- "$installed_bin" "$RK_BIN" || exit 1
    if ! mv -f -- "$installed_control" "$RK_CONTROL"; then
        if [[ -s $old_bin ]]; then mv -f -- "$old_bin" "$RK_BIN"; else rm -f -- "$RK_BIN"; fi
        exit 1
    fi
    if (( ${#active[@]} )); then
        local restart_ok=1
        systemctl restart "${active[@]}" || restart_ok=0
        sleep 1
        for unit in "${active[@]}"; do
            systemctl is-active --quiet "$unit" || restart_ok=0
        done
        if (( ! restart_ok )); then
            echo "Update failed; restoring prior binaries." >&2
            if [[ -s $old_bin ]]; then mv -f -- "$old_bin" "$RK_BIN"; else rm -f -- "$RK_BIN"; fi
            if [[ -s $old_control ]]; then mv -f -- "$old_control" "$RK_CONTROL"; else rm -f -- "$RK_CONTROL"; fi
            systemctl restart "${active[@]}" || true
            exit 1
        fi
    fi
    printf 'Infowild Tunnel installed (%s).\n' "$arch"
)

rk_install_core() (
    umask 077
    local choice folder arch asset file
    local default_method=1 default_directory=/tmp/infowild-tunnel-build
    local bundled_dir="$RK_SCRIPT_DIR/../../tunnel-bin"
    arch=$(rk_arch)
    if [[ -s "$bundled_dir/infowild-tunnel-linux-$arch" && -s "$bundled_dir/infowild-tunnel-control-linux-$arch" ]]; then
        default_directory=$(cd -- "$bundled_dir" && pwd) || return 1
        default_method=3
        echo "Local core bundle detected."
    fi
    echo "1) Download patched Wild-Gost release"
    echo "2) Build patched core from source (requires Rust/Cargo and a C compiler)"
    echo "3) Install from local build directory"
    rk_prompt "Install method" "$default_method" || return 0
    choice=$REPLY
    folder=$(mktemp -d) || return 1
    trap 'rm -rf -- "$folder"' EXIT
    case $choice in
        1)
            arch=$(rk_arch)
            case $arch in amd64|arm64) ;; *) rk_error "No prebuilt asset for $arch. Choose source build."; return 1;; esac
            for asset in "infowild-tunnel-linux-$arch" "infowild-tunnel-control-linux-$arch"; do
                for file in "$asset" "$asset.sha256"; do
                    curl -fL --proto '=https' --proto-redir '=https' --connect-timeout 15 \
                        "$RK_RELEASE/$file" -o "$folder/$file" || {
                        rk_error "Patched release asset unavailable. Choose source build or local binaries."
                        return 1
                    }
                done
            done
            rk_install_binaries "$folder"
            ;;
        2)
            bash "$RK_SCRIPT_DIR/build.sh" "$folder" && rk_install_binaries "$folder"
            ;;
        3)
            rk_prompt "Directory containing both binaries and checksums" "$default_directory" || return 0
            rk_install_binaries "$REPLY"
            ;;
        *) rk_error "Invalid install method" ;;
    esac
)

rk_require_core() {
    [[ -x $RK_BIN ]] && return 0
    echo "Install the patched Infowild Tunnel first."
    rk_install_core && [[ -x $RK_BIN ]]
}

# Bind each instance's status socket to its own unique name. The link can be used
# on a server with a different instance name.
rk_prepare_config() {
    local name=$1 source=$2 output=$3
    rk_name_valid "$name" || return 1
    {
        printf 'control_socket = "/run/infowild-tunnel-%s.sock"\n' "$name"
        awk '/^[[:space:]]*\[/ {in_table=1} !in_table && /^[[:space:]]*control_socket[[:space:]]*=/ {next} {print}' "$source"
    } > "$output" || return 1
    chmod 0600 "$output" || return 1
    "$RK_BIN" check -c "$output" >/dev/null
}

# Extract local stream listeners from the core's validated config summary.
# Inbound/DNS and socket-based Shabdiz addresses use the corresponding TOML
# tables because the 0.2.0 summary does not print all of those addresses.
rk_config_bindings() {
    local summary
    summary=$("$RK_BIN" check -c "$1") || return 1
    awk '
        /^role / { role=$2; sub(/,$/, "", role) }
        /^forward (tcp|udp) / && role == "entry" { print $2, $3 }
        /^listens on / { listening=1; next }
        /^dials / { listening=0 }
        listening && $1 ~ /^[0-9]+\.$/ {
            if ($2 ~ /^(tcp|tls|ws|wss)$/) print "tcp", $3
            if ($2 ~ /^(quic|quicv2|kcp)$/) print "udp", $3
            next
        }
        { if (listening) listening=0 }
    ' <<< "$summary"
    awk '
        function string_value(line, value, quote, parts) {
            value=line
            sub(/^[^=]*=[[:space:]]*/, "", value)
            quote=substr(value,1,1)
            if (quote != "\"" && quote != sprintf("%c",39)) return ""
            split(value,parts,quote)
            return parts[2]
        }
        /^[[:space:]]*\[\[[[:space:]]*inbound[[:space:]]*\]\]/ { table="inbound"; next }
        /^[[:space:]]*\[[[:space:]]*dns[[:space:]]*\]/ { table="dns"; next }
        /^[[:space:]]*\[/ { table="other"; next }
        table == "" && /^[[:space:]]*carrier[[:space:]]*=/ { carrier=string_value($0) }
        table == "" && /^[[:space:]]*tunnel_listen[[:space:]]*=/ { tunnel=string_value($0) }
        (table == "inbound" || table == "dns") && /^[[:space:]]*listen[[:space:]]*=/ {
            addr=string_value($0)
            if (addr != "") {
                print "tcp", addr
                if (table == "dns") print "udp", addr
            }
        }
        END {
            if (tunnel != "" && carrier == "shabdiz-tcp") print "tcp", tunnel
            if (tunnel != "" && carrier == "shabdiz-udp") print "udp", tunnel
        }
    ' "$1"
}

rk_binding_conflicts() {
    local first_proto=$1 first_addr=$2 second_proto=$3 second_addr=$4
    [[ $first_proto == "$second_proto" ]] || return 1
    local first_port=${first_addr##*:} second_port=${second_addr##*:}
    rk_port_valid "$first_port" && rk_port_valid "$second_port" || return 1
    (( 10#$first_port == 10#$second_port )) || return 1
    local first_host=${first_addr%:*} second_host=${second_addr%:*}
    [[ $first_host == "$second_host" ||
       $first_host == 0.0.0.0 || $first_host == '[::]' || $first_host == '::' || $first_host == '*' ||
       $second_host == 0.0.0.0 || $second_host == '[::]' || $second_host == '::' || $second_host == '*' ]]
}

rk_validate_binding_plan() {
    local plan=$1 line proto addr other_proto other_addr
    local -a bindings=()
    while read -r proto addr; do
        [[ -n $proto && -n $addr ]] || continue
        for line in "${bindings[@]}"; do
            read -r other_proto other_addr <<< "$line"
            if rk_binding_conflicts "$proto" "$addr" "$other_proto" "$other_addr"; then
                rk_error "Duplicate local listener: $proto $addr conflicts with $other_proto $other_addr"
                return 1
            fi
        done
        bindings+=("$proto $addr")
    done <<< "$plan"
    return 0
}

rk_check_bindings() {
    local candidate=$1 plan line proto addr other_proto other_addr config existing socket_plan
    local -a bindings=()
    plan=$(rk_config_bindings "$candidate") || return 1
    rk_validate_binding_plan "$plan" || return 1
    mapfile -t bindings < <(awk 'NF >= 2' <<< "$plan")
    for config in "$RK_CONFIG_DIR"/*.toml; do
        [[ -f $config ]] || continue
        existing=$(rk_config_bindings "$config") || {
            rk_error "Unable to validate existing tunnel $(basename "$config" .toml)"
            return 1
        }
        while read -r other_proto other_addr; do
            [[ -n $other_proto && -n $other_addr ]] || continue
            for line in "${bindings[@]}"; do
                read -r proto addr <<< "$line"
                if rk_binding_conflicts "$proto" "$addr" "$other_proto" "$other_addr"; then
                    rk_error "$proto $addr is already reserved by tunnel $(basename "$config" .toml)"
                    return 1
                fi
            done
        done <<< "$existing"
    done
    # Also catch currently listening non-core processes (including GOST).
    if command -v ss >/dev/null 2>&1; then
        for proto in tcp udp; do
            if [[ $proto == tcp ]]; then
                socket_plan=$(ss -H -ltn) || continue
            else
                socket_plan=$(ss -H -lun) || continue
            fi
            while read -r other_addr; do
                [[ -n $other_addr ]] || continue
                for line in "${bindings[@]}"; do
                    read -r other_proto addr <<< "$line"
                    if rk_binding_conflicts "$other_proto" "$addr" "$proto" "$other_addr"; then
                        rk_error "$other_proto $addr conflicts with an active socket at $other_addr"
                        return 1
                    fi
                done
            done < <(awk '{print $4}' <<< "$socket_plan")
        done
    fi
    return 0
}

rk_activate_config() (
    set -e
    umask 077
    local name=$1 source=$2 config unit staged
    rk_name_valid "$name" || { rk_error "Invalid tunnel name"; exit 1; }
    rk_setup_dir || exit 1
    exec 9>"$RK_CONFIG_DIR/.lock" || exit 1
    flock -x 9 || exit 1
    config="$RK_CONFIG_DIR/$name.toml"
    unit=$(rk_unit "$name")
    [[ ! -e $config ]] || { rk_error "A tunnel named '$name' already exists. Choose another name."; exit 1; }
    staged=$(mktemp "$RK_CONFIG_DIR/.config.XXXXXX") || exit 1
    trap 'rm -f -- "$staged"' EXIT
    rk_prepare_config "$name" "$source" "$staged" || exit 1
    rk_check_bindings "$staged" || exit 1
    rk_install_unit || exit 1
    mv -- "$staged" "$config" || exit 1
    local started=1
    systemctl enable --now "$unit" || started=0
    sleep 1
    if (( ! started )) || ! systemctl is-active --quiet "$unit"; then
        systemctl disable --now "$unit" >/dev/null 2>&1 || true
        rm -f -- "$config"
        rk_error "Service failed to start. Inspect journalctl -u $unit"
        exit 1
    fi
    printf 'Service started: %s\n' "$unit"
)

rk_pick_name() {
    rk_prompt "Tunnel name (letters, numbers, dash, underscore)" tunnel || return 1
    rk_name_valid "$REPLY" || { rk_error "Invalid tunnel name"; return 1; }
}

rk_print_proxy() {
    grep -E '^(username|password)[[:space:]]*=' "$1" || true
}

rk_create_tunnel() (
    umask 077
    rk_require_core || return 1
    local name addr carrier direction local_role listen_port target type port work link mapping protocol
    local entry_plan exit_plan mapping_count=0
    local shared_host=${1:-}
    local -a args=() fallback=()
    rk_pick_name || return 0
    name=$REPLY
    [[ ! -e $RK_CONFIG_DIR/$name.toml ]] || { rk_error "Tunnel already exists"; return 1; }

    if [[ -n $shared_host ]]; then
        local_role=entry
        rk_prompt "Dedicated tunnel port for $name" "" || return 0
        addr="$shared_host:$REPLY"
    else
        echo "1) Reverse: create here on the entry (Iran); exit connects back"
        echo "2) Direct: create here on the exit; entry connects here"
        rk_prompt "Direction" 1 || return 0
        direction=$REPLY
        case $direction in
            1) local_role=entry ;;
            2) local_role="exit"; args+=(--direct) ;;
            *) rk_error "Invalid direction"; return 1 ;;
        esac
        rk_prompt "Public address of this server (IP or domain:port)" "" || return 0
        addr=$REPLY
    fi
    rk_address_valid "$addr" || { rk_error "Use a valid host:port or [IPv6]:port"; return 1; }
    port=$((10#${addr##*:}))
    echo "1) WSS + QUICv2 fallback (same TCP and UDP port)"
    echo "2) TCP + QUICv2 fallback (same TCP and UDP port)"
    echo "3) Single stream carrier (TCP/TLS/WS/WSS/QUIC/QUICv2/KCP)"
    rk_prompt "Transport" 1 || return 0
    case $REPLY in
        1) carrier=wss; fallback=(--link quicv2) ;;
        2) carrier=tcp; fallback=(--link quicv2) ;;
        3)
            rk_prompt "Carrier" tcp || return 0
            carrier=$REPLY
            case $carrier in tcp|tls|ws|wss|quic|quicv2|kcp) ;; *) rk_error "Unknown carrier"; return 1;; esac
            ;;
        *) rk_error "Invalid transport"; return 1 ;;
    esac
    echo "1) TCP port forwarding"
    echo "2) UDP port forwarding"
    echo "3) SOCKS5 + HTTP proxy"
    echo "4) Multiple port forwards (TCP, UDP, or both)"
    rk_prompt "Tunnel use" 1 || return 0
    type=$REPLY
    case $type in
        4)
            echo "Add one mapping per line: ENTRY_PORT=EXIT_HOST:PORT[/tcp|/udp|/both]"
            echo "Examples: 8443=127.0.0.1:443, 51820=127.0.0.1:51820/udp, 8444=127.0.0.1:8444/both"
            echo "Press Enter on an empty line to finish; enter 0 to cancel."
            while true; do
                IFS= read -r -p "Port mapping: " mapping || return 0
                [[ $mapping != 0 ]] || return 0
                [[ -n $mapping ]] || break
                if [[ $mapping != *=* ]]; then rk_error "Use ENTRY_PORT=EXIT_HOST:PORT"; continue; fi
                listen_port=${mapping%%=*}
                target=${mapping#*=}
                protocol=tcp
                case $target in
                    */tcp|*/udp|*/both) protocol=${target##*/}; target=${target%/*} ;;
                esac
                if ! rk_port_valid "$listen_port" || ! rk_address_valid "$target"; then
                    rk_error "Invalid mapping: use a valid entry port and exit host:port"
                    continue
                fi
                listen_port=$((10#$listen_port))
                mapping_count=$((mapping_count + 1))
                if [[ $protocol == tcp || $protocol == both ]]; then
                    args+=(--forward "0.0.0.0:$listen_port=$target")
                fi
                if [[ $protocol == udp || $protocol == both ]]; then
                    args+=(--forward "0.0.0.0:$listen_port=$target/udp")
                fi
            done
            if (( mapping_count == 0 )); then
                rk_error "At least one port mapping is required"
                return 1
            fi
            ;;
        1|2)
            rk_prompt "Port users connect to on the entry" 8443 || return 0
            listen_port=$REPLY
            rk_port_valid "$listen_port" || { rk_error "Invalid port"; return 1; }
            if [[ $local_role == entry && $((10#$listen_port)) == $((10#$port)) ]]; then
                if [[ $type == 1 && ( $carrier == tcp || $carrier == tls || $carrier == ws || $carrier == wss ) ]] ||
                   [[ $type == 2 && ( $carrier == quic || $carrier == quicv2 || $carrier == kcp || ${#fallback[@]} -gt 0 ) ]]; then
                    rk_error "Entry forward and tunnel cannot share the same port and protocol."
                    return 1
                fi
            fi
            rk_prompt "Destination address on the exit" "127.0.0.1:$listen_port" || return 0
            target=$REPLY
            rk_address_valid "$target" || { rk_error "Invalid destination"; return 1; }
            if [[ $type == 2 ]]; then target+=/udp; fi
            args+=(--forward "0.0.0.0:$listen_port=$target")
            ;;
        3)
            rk_prompt "Proxy listen (127.0.0.1 for local use, 0.0.0.0 for authenticated public proxy)" "127.0.0.1:1080" || return 0
            target=$REPLY
            rk_address_valid "$target" || { rk_error "Invalid proxy listen"; return 1; }
            if [[ $local_role == entry && $((10#${target##*:})) == $((10#$port)) && ( $carrier == tcp || $carrier == tls || $carrier == ws || $carrier == wss ) ]]; then
                rk_error "Proxy and tunnel cannot share the same TCP port on the entry."
                return 1
            fi
            args+=(--proxy "$target")
            ;;
        *) rk_error "Invalid tunnel use"; return 1 ;;
    esac
    work=$(mktemp -d) || return 1
    trap 'rm -rf -- "$work"' EXIT
    "$RK_BIN" init --tunnel-addr "$addr" --carrier "$carrier" --lanes 4 --resume \
        --encryption full "${fallback[@]}" "${args[@]}" > "$work/pair" || return 1
    awk -v dir="$work" '/^########## entry\.toml/ {role="entry";next} /^########## exit\.toml/ {role="exit";next} role {print > (dir "/" role ".toml")}' "$work/pair" || return 1
    [[ -s $work/entry.toml && -s $work/exit.toml ]] || { rk_error "Could not split generated configuration"; return 1; }
    entry_plan=$(rk_config_bindings "$work/entry.toml") || return 1
    exit_plan=$(rk_config_bindings "$work/exit.toml") || return 1
    rk_validate_binding_plan "$entry_plan" && rk_validate_binding_plan "$exit_plan" || return 1
    rk_activate_config "$name" "$work/$local_role.toml" || return 1
    if [[ $local_role == entry ]]; then
        rk_print_proxy "$work/entry.toml"
        link=$(base64 -w0 < "$work/exit.toml") || return 1
    else
        link=$(base64 -w0 < "$work/entry.toml") || return 1
    fi
    printf '\nLocation %s: on its peer server open Wild-Gost > Infowild Tunnel > Join tunnel.\n' "$name"
    printf 'Paste this private setup link (it contains the peer key and configuration):\n\ninfowild-tunnel://%s\n\n' "$link"
    printf 'Allow the selected tunnel protocol(s) on port %s of this server and the user-facing port on the entry.\n' "$port"
)

rk_create_locations() {
    rk_require_core || return 1
    echo "One Iran entry, several independent foreign exits."
    echo "Give each location its own tunnel port and non-overlapping user ports."
    rk_prompt "Public IP or domain of the Iran entry (without port)" "" || return 0
    local host=$REPLY
    rk_address_valid "$host:1" || { rk_error "Use an IP or domain without port (IPv6 in brackets)"; return 1; }
    while true; do
        rk_create_tunnel "$host" || echo "Location was not created. Existing tunnels are available."
        rk_prompt "Create another foreign location? (y/N)" n || return 0
        case $REPLY in y|Y|yes|YES) ;; *) return 0 ;; esac
    done
}

rk_join_tunnel() (
    umask 077
    rk_require_core || return 1
    local name link work role
    rk_pick_name || return 0
    name=$REPLY
    IFS= read -r -s -p "Paste the private setup link (0=Back): " link || return 1
    echo
    [[ $link != 0 ]] || return 0
    case $link in
        infowild-tunnel://*) link=${link#infowild-tunnel://} ;;
        wild-rakhsh://*) link=${link#wild-rakhsh://} ;;
        rakhsh://*) link=${link#rakhsh://} ;;
        *) rk_error "Invalid setup link"; return 1 ;;
    esac
    [[ -n $link && ${#link} -le 131072 && $link =~ ^[A-Za-z0-9+/=]+$ ]] || {
        rk_error "Invalid setup link payload"; return 1;
    }
    work=$(mktemp -d) || return 1
    trap 'rm -rf -- "$work"' EXIT
    printf '%s' "$link" | base64 -d > "$work/peer.toml" || { rk_error "Invalid base64"; return 1; }
    role=$(rk_role "$work/peer.toml")
    [[ $role == entry || $role == exit ]] || { rk_error "Link does not contain a tunnel peer"; return 1; }
    rk_activate_config "$name" "$work/peer.toml" || return 1
    if [[ $role == entry ]]; then rk_print_proxy "$work/peer.toml"; fi
    printf 'Joined as %s. Use Status to confirm lanes are connected.\n' "$role"
)

rk_import_config() {
    rk_require_core || return 1
    local name file
    rk_pick_name || return 0
    name=$REPLY
    rk_prompt "Path to trusted tunnel TOML file" "" || return 0
    file=$REPLY
    [[ -f $file ]] || { rk_error "File not found"; return 1; }
    rk_activate_config "$name" "$file"
}

rk_list() {
    local config name status listeners
    printf '%-24s %-8s %-12s %s\n' TUNNEL ROLE STATUS LOCAL_LISTENERS
    for config in "$RK_CONFIG_DIR"/*.toml; do
        [[ -f $config ]] || continue
        name=$(basename "$config" .toml)
        status=$(systemctl is-active "$(rk_unit "$name")" 2>/dev/null) || true
        listeners=$(rk_config_bindings "$config" 2>/dev/null | paste -sd, -) || listeners=""
        printf '%-24s %-8s %-12s %s\n' "$name" "$(rk_role "$config")" "${status:-unknown}" "${listeners:-none}"
    done
}

rk_select_existing() {
    rk_list
    rk_prompt "Tunnel name" "" || return 1
    rk_name_valid "$REPLY" && [[ -f $RK_CONFIG_DIR/$REPLY.toml ]] || {
        rk_error "Tunnel not found"; return 1;
    }
}

rk_remove() (
    local name unit confirm
    rk_select_existing || return 0
    name=$REPLY
    unit=$(rk_unit "$name")
    rk_prompt "Remove $name and delete its private configuration? Type yes" no || return 0
    confirm=$REPLY
    [[ $confirm == yes ]] || return 0
    rk_setup_dir || return 1
    exec 9>"$RK_CONFIG_DIR/.lock" || return 1
    flock -x 9 || return 1
    systemctl disable --now "$unit" || return 1
    rm -- "$RK_CONFIG_DIR/$name.toml"
)

rk_uninstall_core() (
    local config
    rk_setup_dir || return 1
    exec 9>"$RK_CONFIG_DIR/.lock" || return 1
    flock -x 9 || return 1
    for config in "$RK_CONFIG_DIR"/*.toml; do
        if [[ -f $config ]]; then
            rk_error "Remove the configured tunnels before uninstalling the core."
            return 1
        fi
    done
    rk_prompt "Uninstall Infowild Tunnel binaries and template service? Type yes" no || return 0
    [[ $REPLY == yes ]] || return 0
    rm -f -- "$RK_BIN" "$RK_CONTROL" "$RK_UNIT_FILE" || return 1
    systemctl daemon-reload
)

rk_menu() {
    local choice name unit
    while true; do
        printf '\n--- Infowild Tunnel (manager %s) ---\n' "$RK_MANAGER_VERSION"
        if [[ -x $RK_BIN ]]; then "$RK_BIN" --version; else echo "Infowild Tunnel not installed"; fi
        echo "1) Create tunnel"
        echo "2) Join tunnel (paste setup link)"
        echo "3) List tunnels"
        echo "4) Live status / speed test"
        echo "5) Start / stop / restart / logs"
        echo "6) Import advanced TOML configuration"
        echo "7) Install / update patched core"
        echo "8) Remove tunnel"
        echo "9) Uninstall patched core"
        echo "10) Multi-location (Iran -> multiple foreign exits)"
        echo "0) Back"
        IFS= read -r -p "Choice: " choice || return 0
        case $choice in
            1) rk_create_tunnel ;;
            2) rk_join_tunnel ;;
            3) rk_list ;;
            4)
                if rk_select_existing; then
                    name=$REPLY
                    "$RK_BIN" status -c "$RK_CONFIG_DIR/$name.toml"
                    if rk_prompt "Run in-tunnel speed test? (y/N)" n && [[ $REPLY == y ]]; then
                        "$RK_BIN" speedtest -c "$RK_CONFIG_DIR/$name.toml"
                    fi
                fi
                ;;
            5)
                if rk_select_existing; then
                    unit=$(rk_unit "$REPLY")
                    echo "1) Start  2) Stop  3) Restart  4) Recent logs"
                    if rk_prompt "Action" 1; then
                        case $REPLY in
                            1) systemctl start "$unit" ;;
                            2) systemctl stop "$unit" ;;
                            3) systemctl restart "$unit" ;;
                            4) journalctl -u "$unit" -n 80 --no-pager ;;
                            *) rk_error "Unknown action" ;;
                        esac
                    fi
                fi
                ;;
            6) rk_import_config ;;
            7) rk_install_core ;;
            8) rk_remove ;;
            9) rk_uninstall_core ;;
            10) rk_create_locations ;;
            0|q|Q|b|B) return 0 ;;
            *) rk_error "Invalid choice" ;;
        esac
    done
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    if (( EUID != 0 )); then rk_error "Run as root"; exit 1; fi
    case ${1:-} in
        "") rk_menu ;;
        join) rk_join_tunnel ;;
        create) rk_create_tunnel ;;
        multi) rk_create_locations ;;
        *) echo "Usage: $0 [create|join|multi]" >&2; exit 2 ;;
    esac
fi

