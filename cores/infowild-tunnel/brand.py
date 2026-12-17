#!/usr/bin/env python3
"""Brand the pinned patched upstream user interfaces, leaving its protocol and license intact."""
from pathlib import Path
import sys

root = Path(sys.argv[1])

def update(path, replace):
    file = root / path
    old = file.read_text(encoding="utf-8")
    new = replace(old)
    if new == old:
        raise RuntimeError(f"Expected branding strings in {path}")
    file.write_text(new, encoding="utf-8", newline="\n")

def machine_name(text):
    return text.replace("rakhsh", "infowild-tunnel")

def ui_name(text):
    text = text.replace("rakhsh-theme", "infowild-tunnel-theme")
    text = text.replace("rakhsh-configs-", "infowild-tunnel-configs-")
    return text.replace("rakhsh", "Infowild Tunnel")

# Keep the upstream package/crate names and tracing filter. They are part of
# the build graph and protocol implementation, not the product's CLI name.
update("Cargo.toml", lambda s: s.replace('[[bin]]\nname = "rakhsh"', '[[bin]]\nname = "infowild-tunnel"'))
update("control/Cargo.toml", lambda s: s.replace('[[bin]]\nname = "rakhsh-control"', '[[bin]]\nname = "infowild-tunnel-control"'))
update("src/cli.rs", lambda s: machine_name(s).replace(
    '"infowild-tunnel=warn"', '"rakhsh=warn"').replace('"infowild-tunnel=info"', '"rakhsh=info"')
    .replace("tracing_subscriber::fmt()", "tracing_subscriber::fmt().with_target(false)"))
for path in ("src/acme.rs", "src/config.rs", "src/deploy.rs", "src/dgram.rs",
             "src/engine.rs", "src/fleet.rs", "src/l3.rs", "src/limits.rs",
             "src/openvpn.rs", "src/proxy.rs", "src/status.rs", "src/xui.rs",
             "control/src/fetch.rs", "control/control.sample.toml"):
    update(path, machine_name)
# Raw packet namespaces and wire/KDF constants retain upstream compatibility.
update("src/raw.rs", lambda s: s.replace("rakhsh optimize", "infowild-tunnel optimize"))
update("src/mac_raw.rs", lambda s: s.replace("run rakhsh with sudo", "run infowild-tunnel with sudo"))
update("src/win_raw.rs", lambda s: s.replace("rakhsh.exe", "infowild-tunnel.exe")
       .replace("run rakhsh as Administrator", "run infowild-tunnel as Administrator"))
update("src/doctor.rs", lambda s: s.replace("rakhsh spoof-test", "infowild-tunnel spoof-test")
       .replace("carrier rakhsh has", "carrier Infowild Tunnel has")
       .replace("older rakhsh", "older Infowild Tunnel")
       .replace("same rakhsh version", "same Infowild Tunnel version")
       .replace("rakhsh status", "infowild-tunnel status"))
update("control/src/main.rs", lambda s: machine_name(s).replace(
    "infowild-tunnel Control Center", "Infowild Tunnel Control Center")
    .replace("Description=infowild-tunnel control center", "Description=Infowild Tunnel control center")
    .replace("tracing_subscriber::fmt()", "tracing_subscriber::fmt().with_target(false)"))
update("control/src/bot.rs", ui_name)
for path in ("control/panel-ui/index.html", "control/panel-ui/src/components/app.tsx",
             "control/panel-ui/src/views.tsx", "control/panel-ui/src/lib/api.ts",
             "control/assets/panel.html"):
    update(path, ui_name)
