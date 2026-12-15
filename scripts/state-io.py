#!/usr/bin/env python3
"""Bounded, symlink-safe file reader and atomic exclusive-temp writer."""

import os
import stat
import sys
import tempfile


def is_safe_regular_file(path: str) -> bool:
    try:
        st = os.lstat(path)
    except OSError:
        return False
    return stat.S_ISREG(st.st_mode) and not stat.S_ISLNK(st.st_mode)


def cmd_read(path: str, max_bytes: int, required_dir: str = "") -> int:
    if max_bytes <= 0 or max_bytes > 2 * 1024 * 1024:
        return 2

    if required_dir:
        try:
            real_dir = os.path.realpath(required_dir)
            dir_st = os.lstat(real_dir)
            if not stat.S_ISDIR(dir_st.st_mode) or (dir_st.st_mode & 0o077) != 0:
                return 3
            if dir_st.st_uid != os.getuid():
                return 3
            expected_path = os.path.join(real_dir, os.path.basename(path))
            if os.path.realpath(path) != expected_path:
                return 3
        except OSError:
            return 3

    flags = os.O_RDONLY | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError:
        return 1

    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return 3
        if st.st_size > max_bytes:
            return 4
        with os.fdopen(fd, "rb") as f:
            data = f.read(max_bytes + 1)
        if len(data) > max_bytes:
            return 4
        sys.stdout.buffer.write(data)
        sys.stdout.buffer.flush()
        return 0
    except OSError:
        return 1


def cmd_write(target_path: str, max_bytes: int, payload_arg: str = None) -> int:
    if max_bytes <= 0 or max_bytes > 2 * 1024 * 1024:
        return 2

    parent = os.path.dirname(os.path.abspath(target_path))
    if not parent:
        return 2

    try:
        os.makedirs(parent, mode=0o700, exist_ok=True)
        # Refuse to replace a symlink at the destination path
        try:
            st = os.lstat(target_path)
            if stat.S_ISLNK(st.st_mode):
                return 3
        except FileNotFoundError:
            pass
    except OSError:
        return 1

    if payload_arg is not None:
        data = payload_arg.encode("utf-8")
    else:
        data = sys.stdin.buffer.read(max_bytes + 1)
    if len(data) > max_bytes:
        return 4

    tmp_path = ""
    try:
        # NamedTemporaryFile uses O_CREAT | O_EXCL with 0o600 permissions
        with tempfile.NamedTemporaryFile(
            mode="wb",
            dir=parent,
            prefix=".channeled-tv.",
            suffix=".tmp",
            delete=False,
        ) as tmp:
            tmp_path = tmp.name
            tmp.write(data)
            tmp.flush()
            os.fsync(tmp.fileno())
        os.replace(tmp_path, target_path)
        tmp_path = ""
        return 0
    except OSError:
        return 1
    finally:
        if tmp_path:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass


def main() -> int:
    if len(sys.argv) < 4:
        return 2
    action = sys.argv[1]
    path = sys.argv[2]
    try:
        max_bytes = int(sys.argv[3])
    except ValueError:
        return 2

    if action == "read":
        required_dir = sys.argv[4] if len(sys.argv) >= 5 else ""
        return cmd_read(path, max_bytes, required_dir)
    if action == "write":
        payload_arg = sys.argv[4] if len(sys.argv) >= 5 else None
        return cmd_write(path, max_bytes, payload_arg)
    return 2


if __name__ == "__main__":
    sys.exit(main())
