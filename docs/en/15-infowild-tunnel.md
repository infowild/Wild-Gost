# Infowild Tunnel

Wild-Gost can manage the independent Infowild Tunnel network core on Linux with systemd. The GOST and Infowild Tunnel services have independent configurations and can run on the same host if their ports do not overlap.

## 1. Install on both servers

If you have the offline bundle, transfer it to each server and run:

```bash
tar -xzf infowild-tunnel-offline-linux-amd64.tar.gz
cd infowild-tunnel
sudo bash gost.sh tunnel
```

Choose Create or Join. The local installer detects the included binaries and checksums automatically; accept the default installation method and directory. Use the ARM64 bundle on ARM64 servers.

Open the current Wild-Gost menu with `sudo wild gost` or run `sudo bash gost.sh` from a checkout that contains the new core files.

Choose **10 → 7**. The default install method downloads the checksummed Wild-Gost release binaries for x86-64 or ARM64 when a release containing the core is available. Before the first such release, choose **2 — Build patched core from source** with Git, a current Rust/Cargo toolchain and a C compiler on the build server. You can also build once and copy both binaries and their SHA-256 files to the other server.

```bash
bash cores/infowild-tunnel/build.sh /tmp/infowild-tunnel-build
```

Transfer the output directory to the other host, then select local installation (**3**) and enter its path. Source builds pin the reviewed Rakhsh and Shabdiz commits and apply the fixes in `cores/infowild-tunnel/fixes.patch`.

## 2. Create on the listening server

Choose **10 → 1** and enter a tunnel name.

- Reverse (default): run Create on the entry in Iran. The foreign exit connects back to this server.
- Direct: run Create on the foreign exit. The entry connects to it.

Enter the public address, for example `203.0.113.10:7000`. Select a transport. WSS + QUICv2 uses TCP and UDP on the same port and automatically falls back; TCP + QUICv2 and individual stream carriers are available.

Select TCP forwarding, UDP forwarding or SOCKS5/HTTP proxy. For a forward, enter the user-facing port on the entry and the destination on the exit, for example `8443` and `127.0.0.1:443`. For a proxy choose a listen address. A non-loopback proxy receives generated credentials.

The wizard generates both identities, uses four lanes, enables full encryption and TCP stream resumption, validates both configs and starts the local service. Copy the private `infowild-tunnel://` setup link.

## 3. Join on the other server

Choose **10 → 2**, enter a local name and paste the setup link. The manager validates the link and starts the other peer. Keep the link private because it contains the peer's keys and settings.

Allow the tunnel TCP/UDP ports you selected on the listening server, and the user-facing port on the entry. The tunnel and entry forward cannot share a port and protocol on the same host.

Choose **10 → 4** on both machines and check that lanes are connected. The same option can perform a speed test from the entry. **10 → 5** shows recent logs or starts, stops and restarts a tunnel. **10 → 3** lists instances.

## Advanced and removal

For multiple forwards, rules, TUN, DNS and specialist/raw carriers, use the supported TOML configuration syntax and choose **10 → 6** to import a trusted configuration. Each instance uses `/etc/wild-gost/infowild-tunnel/NAME.toml`, service `infowild-tunnel@NAME.service` and socket `/run/infowild-tunnel-NAME.sock`. Files are private and each instance has an independent status socket.

Use **10 → 8** to remove a tunnel. After removing all tunnels, **10 → 9** uninstalls the Infowild Tunnel binaries and template. GOST has its own uninstall option. The optional Infowild Tunnel Control binary is installed with the core and can be configured separately.

The upstream Rakhsh and Shabdiz sources and the Rakhsh patch are covered by their respective licenses. The Wild-Gost integration remains separate. See [core source and license](../../cores/infowild-tunnel/README.md).

