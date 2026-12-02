"""Start one managed local viewer per checkout without adopting an old server."""

from contextlib import contextmanager
import errno
import hashlib
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import secrets
import socket
import time

if os.name == "nt":
    import msvcrt
else:
    import fcntl


RESTART_PATH = "/api/_viewer/restart"
RESTART_HEADER = "X-RSS-Viewer-Token"


def instance_file(project):
    if os.name == "nt":
        cache = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local")
    else:
        cache = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache")
    directory = cache / "rss-trajectory-viewer"
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    key = hashlib.sha256(os.fsencode(os.path.normcase(project.resolve()))).hexdigest()[:24]
    return directory / f"{key}.json"


@contextmanager
def startup_lock(path):
    with path.open("a+b") as lock:
        if lock.tell() == 0:
            lock.write(b"\0")
            lock.flush()
        deadline = time.monotonic() + 4
        while True:
            lock.seek(0)
            try:
                if os.name == "nt":
                    msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
                else:
                    fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except OSError as error:
                if time.monotonic() >= deadline:
                    raise RuntimeError("另一个查看器正在启动，请稍后再运行。") from error
                time.sleep(0.05)
        try:
            yield
        finally:
            lock.seek(0)
            if os.name == "nt":
                msvcrt.locking(lock.fileno(), msvcrt.LK_UNLCK, 1)
            else:
                fcntl.flock(lock.fileno(), fcntl.LOCK_UN)


def stop_previous(state_path):
    try:
        state = json.loads(state_path.read_text(encoding="utf-8"))
        port, token = state["port"], state["token"]
        if type(port) is not int or not 1 <= port <= 65535 or not isinstance(token, str) or not token.isascii():
            return None
    except (KeyError, TypeError, ValueError, OSError):
        return None

    connection = HTTPConnection("127.0.0.1", port, timeout=0.6)
    try:
        connection.request("POST", RESTART_PATH, headers={RESTART_HEADER: token})
        with connection.getresponse() as response:
            return port if response.status == 204 else None
    except (OSError, HTTPException, ValueError):
        return None
    finally:
        connection.close()


def wait_for_shutdown(port):
    deadline = time.monotonic() + 0.8
    while time.monotonic() < deadline:
        try:
            with socket.create_connection(("127.0.0.1", port), timeout=0.12):
                pass
        except OSError:
            return
        time.sleep(0.05)


def free_listener(make_server, preferred, previous):
    if preferred == 0:
        return make_server(0)
    next_ports = range(preferred + 1, min(preferred + 8, 65536))
    candidates = dict.fromkeys([preferred, *([previous] if previous is not None else []), *next_ports])
    for port in candidates:
        try:
            return make_server(port)
        except OSError as error:
            if error.errno != errno.EADDRINUSE and getattr(error, "winerror", None) not in (10013, 10048):
                raise
    return make_server(0)


def managed_listener(project, make_server, preferred):
    state_path = instance_file(project)
    with startup_lock(state_path.with_suffix(".lock")):
        previous = stop_previous(state_path)
        if previous is not None:
            wait_for_shutdown(previous)
        listener = free_listener(make_server, preferred, previous)
        listener.restart_token = secrets.token_urlsafe(32)
        state = {"port": listener.server_port, "token": listener.restart_token}
        temp_path = state_path.with_suffix(".tmp")
        try:
            with os.fdopen(os.open(temp_path, os.O_CREAT | os.O_TRUNC | os.O_WRONLY, 0o600),
                           "w", encoding="utf-8") as stream:
                json.dump(state, stream)
            os.replace(temp_path, state_path)
        except OSError:
            listener.server_close()
            raise
        finally:
            temp_path.unlink(missing_ok=True)
    return listener, previous
