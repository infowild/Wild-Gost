#!/usr/bin/env bash
# Builds the separately licensed Infowild Tunnel from the exact reviewed source.
set -euo pipefail

CORE_REV=c65495ab3ef363a7ff3aa58a39dabb82b86fc0fc
SHABDIZ_REV=c4438844fa6bd6ea96474292b14518a0e14633aa
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)

if [[ $# -lt 1 || $# -gt 2 || ( $# -eq 2 && "$2" != --test ) ]]; then
    echo "Usage: $0 OUTPUT_DIR [--test]" >&2
    exit 2
fi
mkdir -p -- "$1"
output=$(cd -- "$1" && pwd)
if ! command -v cargo >/dev/null 2>&1; then
    if [[ -r "${HOME}/.cargo/env" ]]; then
        # shellcheck disable=SC1091
        source "${HOME}/.cargo/env"
    fi
fi
for command in git cargo sha256sum python3; do
    command -v "$command" >/dev/null 2>&1 || { echo "Missing build tool: $command" >&2; exit 1; }
done

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

checkout() {
    local url=$1 rev=$2 path=$3
    git init -q "$path"
    git -C "$path" remote add origin "$url"
    git -C "$path" fetch --depth 1 origin "$rev"
    git -C "$path" checkout -q --detach FETCH_HEAD
    [[ $(git -C "$path" rev-parse HEAD) == "$rev" ]]
}

checkout https://github.com/CluvexStudio/rakhsh.git "$CORE_REV" "$work/rakhsh"
checkout https://github.com/CluvexStudio/shabdiz.git "$SHABDIZ_REV" "$work/shabdiz"
git -C "$work/rakhsh" apply --check "$script_dir/fixes.patch"
git -C "$work/rakhsh" apply "$script_dir/fixes.patch"
python3 "$script_dir/brand.py" "$work/rakhsh"

cd "$work/rakhsh"
export CARGO_TARGET_DIR="$work/target"
target=${INFOWILD_TUNNEL_TARGET:-}
if [[ -n $target ]]; then
    cargo zigbuild --locked --release --workspace --target "$target"
    binary_dir="$CARGO_TARGET_DIR/$target/release"
else
    cargo build --locked --release --workspace
    binary_dir="$CARGO_TARGET_DIR/release"
fi

if [[ "${2:-}" == --test ]]; then
    [[ -z $target ]] || { echo "Run integration tests in a native build." >&2; exit 2; }
    cargo test --locked --workspace
    for carrier in tcp tls ws wss quic quicv2 kcp; do
        python3 scripts/integrity_test.py "$CARGO_TARGET_DIR/release/infowild-tunnel" "$carrier" 3 4
    done
    python3 scripts/dns_test.py "$CARGO_TARGET_DIR/release/infowild-tunnel"
    python3 scripts/limits_test.py "$CARGO_TARGET_DIR/release/infowild-tunnel"
    python3 scripts/fallback_test.py "$CARGO_TARGET_DIR/release/infowild-tunnel"
    python3 scripts/resume_test.py "$CARGO_TARGET_DIR/release/infowild-tunnel"
fi

case ${target:-$(uname -m)} in
    x86_64*) arch=amd64 ;;
    aarch64*|arm64) arch=arm64 ;;
    *) arch=$(uname -m) ;;
esac
for tool in infowild-tunnel infowild-tunnel-control; do
    asset="$tool-linux-$arch"
    install -m 0755 "$binary_dir/$tool" "$output/$asset"
    ( cd "$output"; sha256sum "$asset" > "$asset.sha256" )
done
if [[ -n $target ]]; then
    # Release the matching source alongside the AGPL binaries.
    install -m 0644 "$script_dir/build.sh" "$script_dir/fixes.patch" "$script_dir/brand.py" "$work/"
    archive="infowild-tunnel-source-linux-$arch.tar.gz"
    tar -czf "$output/$archive" --exclude=.git -C "$work" rakhsh shabdiz build.sh fixes.patch brand.py
    ( cd "$output"; sha256sum "$archive" > "$archive.sha256" )
fi
echo "Infowild Tunnel and control binaries built in $output"

