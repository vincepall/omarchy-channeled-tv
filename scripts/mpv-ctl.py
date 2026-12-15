#!/usr/bin/env python3
"""Minimal, safe UNIX-socket IPC helper for mpv."""

import json
import os
import socket
import sys
import time


def send_cmd(sock_path: str, payload: dict) -> int:
    if not sock_path or not os.path.exists(sock_path):
        return 1
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.settimeout(2.0)
            s.connect(sock_path)
            s.sendall((json.dumps(payload) + "\n").encode("utf-8"))
        return 0
    except OSError:
        return 1


def observe(sock_path: str) -> int:
    # Wait up to 10s for mpv to create its IPC socket
    deadline = time.monotonic() + 10.0
    while not os.path.exists(sock_path):
        if time.monotonic() >= deadline:
            return 0
        time.sleep(0.1)

    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
            s.connect(sock_path)
            s.sendall(b'{"command":["observe_property",1,"pause"]}\n')
            s.sendall(b'{"command":["observe_property",2,"playlist-pos"]}\n')
            buf = b""
            while True:
                chunk = s.recv(4096)
                if not chunk:
                    break
                buf += chunk
                while b"\n" in buf:
                    line, buf = buf.split(b"\n", 1)
                    try:
                        msg = json.loads(line.decode("utf-8", errors="replace"))
                    except ValueError:
                        continue
                    if msg.get("event") != "property-change":
                        continue
                    name = msg.get("name")
                    data = msg.get("data")
                    if name == "pause" and isinstance(data, bool):
                        sys.stdout.write(f"STATE:PAUSED:{1 if data else 0}\n")
                        sys.stdout.flush()
                    elif name == "playlist-pos" and isinstance(data, int):
                        sys.stdout.write(f"STATE:POS:{data}\n")
                        sys.stdout.flush()
    except OSError:
        return 0
    return 0


def main() -> int:
    if len(sys.argv) < 3:
        return 2
    sock_path = sys.argv[1]
    action = sys.argv[2]

    if action == "prev":
        return send_cmd(sock_path, {"command": ["playlist-prev", "weak"]})
    if action == "next":
        return send_cmd(sock_path, {"command": ["playlist-next", "weak"]})
    if action == "toggle":
        return send_cmd(sock_path, {"command": ["cycle", "pause"]})
    if action == "jump" and len(sys.argv) >= 4:
        try:
            idx = int(sys.argv[3])
        except ValueError:
            return 2
        if idx < 0 or idx > 5000:
            return 2
        return send_cmd(sock_path, {"command": ["set_property", "playlist-pos", idx]})
    if action == "observe":
        return observe(sock_path)
    return 2


if __name__ == "__main__":
    sys.exit(main())
