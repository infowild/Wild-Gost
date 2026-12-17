#!/usr/bin/env bash
# Bundle the Wild-Gost menu and a verified static core for offline installation.
set -euo pipefail

if [[ $# != 3 ]]; then
    echo "Usage: $0 BUILD_DIR amd64|arm64 OUTPUT_ARCHIVE" >&2
    exit 2
fi
build_dir=$(cd -- "$1" && pwd)
arch=$2
case $arch in amd64|arm64) ;; *) echo "Unsupported architecture: $arch" >&2; exit 2 ;; esac
output_dir=$(dirname -- "$3")
mkdir -p "$output_dir"
output_dir=$(cd -- "$output_dir" && pwd)
output="$output_dir/$(basename -- "$3")"
core_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo_dir=$(cd -- "$core_dir/../.." && pwd)

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
bundle=$work/wild-gost-rakhsh
mkdir -p "$bundle/cores/rakhsh" "$bundle/rakhsh-bin"
install -m 0755 "$repo_dir/gost.sh" "$bundle/gost.sh"
install -m 0644 "$repo_dir/LICENSE" "$bundle/LICENSE"
for file in manage.sh build.sh fixes.patch LICENSE README.md; do
    install -m 0644 "$core_dir/$file" "$bundle/cores/rakhsh/$file"
done
for lang in en fa; do
    sed 's#../../cores/rakhsh/README.md#cores/rakhsh/README.md#g' \
        "$repo_dir/docs/$lang/15-rakhsh-core.md" > "$bundle/README.$lang.md"
done
for asset in "wild-rakhsh-linux-$arch" "wild-rakhsh-control-linux-$arch" "wild-rakhsh-source-linux-$arch.tar.gz"; do
    ( cd "$build_dir"; sha256sum --strict -c "$asset.sha256" )
    install -m 0644 "$build_dir/$asset" "$build_dir/$asset.sha256" "$bundle/rakhsh-bin/"
done
tar -czf "$output" -C "$work" wild-gost-rakhsh
( cd "$output_dir"; sha256sum "$(basename -- "$output")" > "$(basename -- "$output").sha256" )
printf 'Offline archive: %s\n' "$output"

