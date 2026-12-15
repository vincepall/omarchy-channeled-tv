#!/usr/bin/env python3
"""Bounded, non-blocking, symlink-safe file reader and atomic exclusive-temp writer."""

import os
import stat
import sys
import tempfile


def open_private_dir_fd(dir_path: str) -> int:
    flags = os.O_RDONLY | getattr(os, "O_DIRECTORY", 0) | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(dir_path, flags)
    try:
        st = os.fstat(fd)
        if not stat.S_ISDIR(st.st_mode):
            os.close(fd)
            return -1
        if st.st_uid != os.getuid():
            os.close(fd)
            return -1
        if (st.st_mode & 0o077) != 0:
            os.close(fd)
            return -1
        return fd
    except OSError:
        os.close(fd)
        return -1


def cmd_read(path: str, max_bytes: int, required_dir: str = "") -> int:
    if max_bytes <= 0 or max_bytes > 2 * 1024 * 1024:
        return 2

    open_flags = os.O_RDONLY | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0)
    dir_fd = -1
    fd = -1
    try:
        if required_dir:
            base = os.path.basename(path)
            if not base or base in (".", "..") or os.path.dirname(path) != required_dir.rstrip("/"):
                return 3
            dir_fd = open_private_dir_fd(required_dir)
            if dir_fd < 0:
                return 3
            fd = os.open(base, open_flags, dir_fd=dir_fd)
        else:
            fd = os.open(path, open_flags)
    except OSError:
        return 1
    finally:
        if dir_fd >= 0:
            os.close(dir_fd)

    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return 3
        if required_dir and st.st_uid != os.getuid():
            return 3
        if st.st_size > max_bytes:
            return 4

        chunks = []
        total = 0
        while total <= max_bytes:
            chunk = os.read(fd, min(65536, max_bytes - total + 1))
            if not chunk:
                break
            chunks.append(chunk)
            total += len(chunk)

        if total > max_bytes:
            return 4

        sys.stdout.buffer.write(b"".join(chunks))
        sys.stdout.buffer.flush()
        return 0
    except OSError:
        return 1
    finally:
        os.close(fd)


def cmd_write(target_path: str, max_bytes: int, payload_arg: str = None) -> int:
    if max_bytes <= 0 or max_bytes > 2 * 1024 * 1024:
        return 2

    parent = os.path.dirname(os.path.abspath(target_path))
    if not parent:
        return 2

    try:
        os.makedirs(parent, mode=0o700, exist_ok=True)
        parent_st = os.lstat(parent)
        if not stat.S_ISDIR(parent_st.st_mode) or stat.S_ISLNK(parent_st.st_mode):
            return 3
        # Refuse to replace a symlink, FIFO, directory, or special file
        try:
            st = os.lstat(target_path)
            if not stat.S_ISREG(st.st_mode) or stat.S_ISLNK(st.st_mode):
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
