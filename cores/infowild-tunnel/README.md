# Wild-Gost Infowild Tunnel

Infowild Tunnel is a modified distribution of upstream [Rakhsh](https://github.com/CluvexStudio/rakhsh) 0.2.0. The build checks out Rakhsh at `c65495ab3ef363a7ff3aa58a39dabb82b86fc0fc` and its [Shabdiz](https://github.com/CluvexStudio/shabdiz) dependency at `c4438844fa6bd6ea96474292b14518a0e14633aa`, the exact pair used by the reviewed upstream CI.

- `fixes.patch` replaces the panel's time-derived random fallback with the OS CSPRNG, increases token entropy, caps and expires sessions, rate-limits failed logins per client, requires passwords on non-loopback panel listeners, writes newly created panel configs privately, requires an asset checksum, validates generated/imported installer configs before replacement, and fixes Windows path and logging assumptions in integration tests.
- `brand.py` brands the CLI, panel and default paths while preserving protocol compatibility and upstream attribution.
- `build.sh` applies the patch and builds both binaries with the pinned lock file. Tagged Wild-Gost releases build static Linux amd64/arm64 assets, SHA-256 files and matching source archives.
- `package.sh` creates a self-contained offline installation bundle for each static release architecture.
- `manage.sh` integrates the independent core with Wild-Gost, creates or joins tunnels from one private setup link, validates configs before starting, isolates systemd units and sockets, supports multiple exit locations with independent TCP/UDP forwards, checks conflicting local listeners, and manages install/update/rollback and removals.
- `test-manager.sh` tests generation, setup-link join, real loopback traffic across three independent exits (reverse and direct) and seven TCP/UDP routes, failure isolation, port conflict detection, error rollback and checksum enforcement with a real Infowild Tunnel binary and simulated systemctl.
- `test-control.py` tests the patched panel login, token, private config and rate-limit behavior via local HTTPS.
- `test-datagram.py` tests both socket-based Shabdiz carriers with UDP echo traffic.

Native build and tests:

```bash
bash cores/infowild-tunnel/build.sh /tmp/infowild-tunnel-build --test
bash cores/infowild-tunnel/test-manager.sh /tmp/infowild-tunnel-build/infowild-tunnel-linux-amd64
python3 cores/infowild-tunnel/test-control.py /tmp/infowild-tunnel-build/infowild-tunnel-control-linux-amd64
python3 cores/infowild-tunnel/test-datagram.py /tmp/infowild-tunnel-build/infowild-tunnel-linux-amd64
```

The Infowild Tunnel and its derivative patch are AGPL-3.0-only. See [LICENSE](LICENSE). Shabdiz retains its upstream license. Corresponding source is available through the pinned upstream repositories and this patch/build script, and the release workflow includes a matching source archive. The Bash management integration is part of Wild-Gost.

The basic manager handles the seven stream carriers. Advanced configurations (including raw and Shabdiz datagram transports) can be imported with the same installed core. Cross-border network availability and performance depend on the actual route.

