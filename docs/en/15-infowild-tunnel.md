# Infowild Tunnel

Wild-Gost can manage the independent Infowild Tunnel network core on Linux with systemd. The GOST and Infowild Tunnel services have independent configurations and can run on the same host if their ports do not overlap.

## 1. Install on both servers

If you have the offline bundle, transfer it to each server and run:

```bash
tar -xzf infowild-tunnel-offline-linux-amd64.tar.gz
cd infowild-tunnel
sudo bash gost.sh tunnel
```

Choose Create, Join or Multi-location. The local installer detects the included binaries and checksums automatically; accept the default installation method and directory. Use the ARM64 bundle on ARM64 servers.

Open the current Wild-Gost menu with `sudo wild gost` or run `sudo bash gost.sh` from a checkout that contains the new core files.

Choose **10 → 7**. The default install method downloads the checksummed Wild-Gost release binaries for x86-64 or ARM64. To build locally, choose **2 — Build patched core from source** with Git, a current Rust/Cargo toolchain and a C compiler on the build server. You can also build once and copy both binaries and their SHA-256 files to the other server.

```bash
bash cores/infowild-tunnel/build.sh /tmp/infowild-tunnel-build
```

Transfer the output directory to the other host, then select local installation (**3**) and enter its path. Source builds pin the reviewed Rakhsh and Shabdiz commits and apply the fixes in `cores/infowild-tunnel/fixes.patch`.

## 2. Create on the listening server

Choose **10 → 1** and enter a tunnel name.

- Reverse (default): run Create on the entry in Iran. The foreign exit connects back to this server.
- Direct: run Create on the foreign exit. The entry connects to it.

Enter the public address, for example `203.0.113.10:7000`. Select a transport. WSS + QUICv2 uses TCP and UDP on the same port and automatically falls back; TCP + QUICv2 and individual stream carriers are available.

Select TCP forwarding, UDP forwarding or SOCKS5/HTTP proxy. For a forward, enter the user-facing port on the entry and the destination on the exit, for example `8443` and `127.0.0.1:443`. For a proxy choose a listen address. A non-loopback proxy receives generated credentials. Select tunnel use **4** for several forwards to the same exit. Enter one mapping per line with an optional TCP, UDP or both suffix.

The wizard generates both identities, uses four lanes, enables full encryption and TCP stream resumption, validates both configs and starts the local service. Copy the private `infowild-tunnel://` setup link.

## 3. Join on the other server

Choose **10 → 2**, enter a local name and paste the setup link. The manager validates the link and starts the other peer. Keep the link private because it contains the peer's keys and settings.

Allow the tunnel TCP/UDP ports you selected on the listening server, and the user-facing port on the entry. The tunnel and entry forward cannot share a port and protocol on the same host.

Choose **10 → 4** on both machines and check that lanes are connected. The same option can perform a speed test from the entry. **10 → 5** shows recent logs or starts, stops and restarts a tunnel. **10 → 3** lists instances.

## 4. One Iran entry, multiple foreign locations

Open **10 → 10** (Multi-location) on the Iran server, or run `sudo wild gost tunnel multi` with the updated manager (release v0.2.1 or newer). For an older installation, extract the latest offline bundle and run `sudo bash gost.sh tunnel multi`. Enter its public IP or domain once. For each foreign location, provide a name, a dedicated tunnel port, a transport and the desired forwarding rules. Select use **4** to assign several ports. For example:

| Location | Tunnel port on Iran | User-facing ports on Iran | Target on that exit |
| --- | --- | --- | --- |
| Germany | 7000 | 8443 TCP, 8444 TCP+UDP | 127.0.0.1:443, 127.0.0.1:8444 |
| Netherlands | 7001 | 9443 TCP, 51820 UDP | 127.0.0.1:443, 127.0.0.1:51820 |

For Germany, enter these mapping lines:

```text
8443=127.0.0.1:443
8444=127.0.0.1:8444/both
```

Press Enter on an empty line, then answer yes to create another location. For the Netherlands, use:

```text
9443=127.0.0.1:443
51820=127.0.0.1:51820/udp
```

Copy each location's private setup link and use Join on its own foreign server. Each location has independent keys, lanes, service and data destinations. Stopping one foreign exit leaves the other location available. The manager checks duplicate port/protocol bindings across managed configurations and active sockets where `ss` is available. TCP and UDP may share a port number.

Allow the selected carrier protocols on ports 7000 and 7001 of Iran and allow the user-facing ports there. Use **10 → 3** to see local listener assignments for each tunnel. Direct mode is also available by creating each pair on its foreign listening server and joining each independently on Iran.

## Advanced and removal

For rules, TUN, DNS and specialist/raw carriers, use the supported TOML configuration syntax and choose **10 → 6** to import a trusted configuration. Each instance uses `/etc/wild-gost/infowild-tunnel/NAME.toml`, service `infowild-tunnel@NAME.service` and socket `/run/infowild-tunnel-NAME.sock`. Files are private and each instance has an independent status socket.

Use **10 → 8** to remove a tunnel. After removing all tunnels, **10 → 9** uninstalls the Infowild Tunnel binaries and template. GOST has its own uninstall option. The optional Infowild Tunnel Control binary is installed with the core and can be configured separately.

The upstream Rakhsh and Shabdiz sources and the Rakhsh patch are covered by their respective licenses. The Wild-Gost integration remains separate. See [core source and license](../../cores/infowild-tunnel/README.md).

