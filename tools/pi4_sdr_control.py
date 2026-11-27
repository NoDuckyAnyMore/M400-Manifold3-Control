"""Start the existing LibreSDR launcher in response to the Pilot RID switch."""

import argparse
import os
from pathlib import Path
import signal
import subprocess
import threading
import time

from m400_pi4_client import DEFAULT_PORT, TxStatus, WifiStatus, read_sdr_state, supports_sdr_state


POLL_INTERVAL = 1.0
LINK_TIMEOUT = 5.0
WIFI_OPERSTATE = Path("/sys/class/net/wlan0/operstate")
TX_STARTED_LINE = "Continuous two-channel transmission started."


def wifi_status() -> WifiStatus:
    try:
        state = WIFI_OPERSTATE.read_text(encoding="ascii").strip()
    except OSError:
        return WifiStatus.UNKNOWN
    if state == "up":
        return WifiStatus.UP
    if state in ("down", "lowerlayerdown", "dormant", "notpresent"):
        return WifiStatus.DOWN
    return WifiStatus.UNKNOWN


def forward_tx_output(process: subprocess.Popen, ready: threading.Event) -> None:
    with process.stdout as output:
        for line in output:
            if line.startswith(TX_STARTED_LINE):
                ready.set()
            print(line, end="", flush=True)


def stop_transmitter(process: subprocess.Popen) -> None:
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGINT)
    except ProcessLookupError:
        process.wait()
        return
    try:
        process.wait(timeout=3)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()


def run(host: str, port: int, launcher: Path, stop: threading.Event) -> None:
    process = None
    attempted_session = None
    last_reply = time.monotonic()
    status = TxStatus.STOPPED
    ready = threading.Event()
    protocol_ready = False
    reported_unsupported = False
    try:
        while not stop.is_set():
            if process is not None:
                if process.poll() is not None:
                    print(f"SDR exited ({process.returncode}); toggle RID to retry", flush=True)
                    status = TxStatus.ERROR
                    process = None
                elif ready.is_set():
                    status = TxStatus.ACTIVE
            try:
                if not protocol_ready:
                    if not supports_sdr_state(host, port):
                        if not reported_unsupported:
                            print("Waiting for an M3 application with RID control support", flush=True)
                            reported_unsupported = True
                        raise ConnectionError("M3 RID control unavailable")
                    protocol_ready = True
                    reported_unsupported = False
                state, session = read_sdr_state(host, port, status=(status, wifi_status()))
            except OSError:
                protocol_ready = False
                if process is not None and time.monotonic() - last_reply >= LINK_TIMEOUT:
                    stop_transmitter(process)
                    process = None
                    status = TxStatus.ERROR
                    print("SDR stopped: M3 link lost; toggle RID to retry", flush=True)
                stop.wait(POLL_INTERVAL)
                continue

            last_reply = time.monotonic()
            if stop.is_set():
                break
            if state == "OFF" or session != attempted_session:
                if process is not None:
                    stop_transmitter(process)
                    process = None
                    status = TxStatus.STOPPED

            if state == "OFF":
                status = TxStatus.STOPPED
            elif session != attempted_session:
                attempted_session = session
                try:
                    process = subprocess.Popen([str(launcher)], cwd=launcher.parent,
                                               start_new_session=True, stdout=subprocess.PIPE,
                                               stderr=subprocess.STDOUT, text=True, errors="replace",
                                               env={**os.environ, "PYTHONUNBUFFERED": "1"})
                    ready = threading.Event()
                    threading.Thread(target=forward_tx_output, args=(process, ready), daemon=True).start()
                    status = TxStatus.STARTING
                except OSError as error:
                    status = TxStatus.ERROR
                    print(f"SDR launch failed: {error.strerror}; toggle RID to retry", flush=True)
            stop.wait(POLL_INTERVAL)
    finally:
        if process is not None:
            stop_transmitter(process)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("host", help="M3 Ethernet address")
    parser.add_argument("launcher", type=Path, help="start_libresdr_tx.sh path")
    parser.add_argument("--port", type=int, default=DEFAULT_PORT)
    args = parser.parse_args()
    stop = threading.Event()
    signal.signal(signal.SIGINT, lambda *_: stop.set())
    signal.signal(signal.SIGTERM, lambda *_: stop.set())
    run(args.host, args.port, args.launcher.resolve(), stop)


if __name__ == "__main__":
    main()
