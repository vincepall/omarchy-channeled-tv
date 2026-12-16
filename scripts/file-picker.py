#!/usr/bin/env python3
"""Native file picker via xdg-desktop-portal (with zenity fallback).

Exit codes:
  0 - File selected; absolute path printed to stdout
  1 - User cancelled
  2 - Picker unavailable or error
"""

import os
import secrets
import shutil
import subprocess
import sys
import urllib.parse


def uri_to_local_path(uri: str) -> str:
    if not isinstance(uri, str) or not uri.startswith("file://"):
        return ""
    parsed = urllib.parse.urlparse(uri)
    if parsed.netloc not in ("", "localhost"):
        return ""
    path = urllib.parse.unquote(parsed.path)
    if not path.startswith("/") or "\x00" in path or "\n" in path or "\r" in path:
        return ""
    return path


def pick_via_portal(mode: str, title: str, default_dir: str, suggested_name: str) -> int:
    try:
        from gi.repository import Gio, GLib
    except Exception:
        return -1

    try:
        bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    except Exception:
        return -1

    unique_name = bus.get_unique_name()
    if not unique_name:
        return -1
    sender = unique_name.lstrip(":").replace(".", "_")
    token = f"channeled_tv_{secrets.token_hex(8)}"
    request_path = f"/org/freedesktop/portal/desktop/request/{sender}/{token}"

    loop = GLib.MainLoop()
    result = {"code": 2, "path": ""}

    def on_response(_conn, _sender_name, _obj_path, _iface, _sig, params):
        try:
            response_code, results = params.unpack()
            if response_code == 0:
                uris = results.get("uris") or []
                if uris:
                    local_path = uri_to_local_path(uris[0])
                    if local_path:
                        result["code"] = 0
                        result["path"] = local_path
            elif response_code == 1:
                result["code"] = 1
            else:
                result["code"] = 2
        finally:
            loop.quit()

    sub_id = bus.signal_subscribe(
        "org.freedesktop.portal.Desktop",
        "org.freedesktop.portal.Request",
        "Response",
        request_path,
        None,
        Gio.DBusSignalFlags.NO_MATCH_RULE,
        on_response,
    )

    options = {
        "handle_token": GLib.Variant("s", token),
        "filters": GLib.Variant(
            "a(sa(us))",
            [
                ("JSON files", [(0, "*.json")]),
                ("All files", [(0, "*")]),
            ],
        ),
    }
    if default_dir and os.path.isdir(default_dir):
        options["current_folder"] = GLib.Variant("ay", os.fsencode(default_dir) + b"\x00")
    if mode == "save" and suggested_name:
        options["current_name"] = GLib.Variant("s", suggested_name)

    method = "SaveFile" if mode == "save" else "OpenFile"
    try:
        bus.call_sync(
            "org.freedesktop.portal.Desktop",
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.FileChooser",
            method,
            GLib.Variant("(ssa{sv})", ("", title, options)),
            None,
            Gio.DBusCallFlags.NONE,
            5000,
            None,
        )
    except Exception:
        bus.signal_unsubscribe(sub_id)
        return -1

    def on_timeout():
        result["code"] = 1
        loop.quit()
        return False

    timeout_id = GLib.timeout_add_seconds(300, on_timeout)
    try:
        loop.run()
    finally:
        GLib.source_remove(timeout_id)
        bus.signal_unsubscribe(sub_id)

    if result["code"] == 0 and result["path"]:
        sys.stdout.write(result["path"] + "\n")
        sys.stdout.flush()
    return result["code"]


def pick_via_zenity(mode: str, title: str, default_dir: str, suggested_name: str) -> int:
    zenity = shutil.which("zenity")
    if not zenity:
        return 2
    cmd = [zenity, "--file-selection", f"--title={title}", "--file-filter=JSON files | *.json", "--file-filter=All files | *"]
    if mode == "save":
        cmd.append("--save")
        if default_dir and os.path.isdir(default_dir) and suggested_name:
            cmd.append(f"--filename={os.path.join(default_dir, suggested_name)}")
        elif suggested_name:
            cmd.append(f"--filename={suggested_name}")
    else:
        if default_dir and os.path.isdir(default_dir):
            cmd.append(f"--filename={default_dir.rstrip('/')}/")

    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, timeout=300)
    except Exception:
        return 2
    if proc.returncode == 0:
        chosen = proc.stdout.strip()
        if chosen and chosen.startswith("/") and "\n" not in chosen:
            sys.stdout.write(chosen + "\n")
            sys.stdout.flush()
            return 0
        return 2
    if proc.returncode == 1:
        return 1
    return 2


def main() -> int:
    if len(sys.argv) < 3:
        return 2
    mode = sys.argv[1]
    if mode not in ("open", "save"):
        return 2
    title = sys.argv[2]
    default_dir = sys.argv[3] if len(sys.argv) >= 4 else ""
    suggested_name = sys.argv[4] if len(sys.argv) >= 5 else ""

    code = pick_via_portal(mode, title, default_dir, suggested_name)
    if code >= 0:
        return code
    return pick_via_zenity(mode, title, default_dir, suggested_name)


if __name__ == "__main__":
    sys.exit(main())
