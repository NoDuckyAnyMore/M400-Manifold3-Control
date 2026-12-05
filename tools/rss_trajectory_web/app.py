"""Serve the local RSS trajectory viewer with Python's standard library."""

import argparse
import csv
import gzip
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import socket
from threading import Timer
from urllib.parse import parse_qs, urlsplit
import webbrowser

from flight_data import DataError, aligned_data, catalog, csv_path, file_signature, trajectory_data
from site_data import SITE_DIR, site_catalog, site_overlay
from viewer_runtime import RESTART_HEADER, RESTART_PATH, managed_listener


PROJECT = Path(__file__).resolve().parent
STATIC = {
    "/": ("index.html", "text/html; charset=utf-8"),
    "/app.css": ("app.css", "text/css; charset=utf-8"),
    "/app.js": ("app.js", "text/javascript; charset=utf-8"),
    "/map-grid.js": ("map-grid.js", "text/javascript; charset=utf-8"),
    "/leaflet.css": ("leaflet/leaflet.css", "text/css; charset=utf-8"),
    "/leaflet.js": ("leaflet/leaflet.js", "text/javascript; charset=utf-8"),
}


class ViewerServer(ThreadingHTTPServer):
    # Windows SO_REUSEADDR can let a second server bind the same port.
    allow_reuse_address = not hasattr(socket, "SO_EXCLUSIVEADDRUSE")

    def server_bind(self):
        if hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()


class ViewerHandler(BaseHTTPRequestHandler):
    def local_host_requested(self):
        port = self.server.server_port
        return self.headers.get("Host") in {f"127.0.0.1:{port}", f"localhost:{port}"}

    def do_POST(self):
        if not self.local_host_requested():
            self.send_error(403)
            return
        if self.path != RESTART_PATH:
            self.send_error(404)
            return
        token = self.headers.get(RESTART_HEADER, "").encode()
        expected = getattr(self.server, "restart_token", "").encode()
        if self.headers.get("Origin") is not None or not expected or not hmac.compare_digest(token, expected):
            self.send_error(403)
            return
        try:
            self.send_response(204)
            self.end_headers()
        finally:
            self.server.shutdown()

    def do_GET(self):
        if not self.local_host_requested():
            self.send_error(403)
            return
        request = urlsplit(self.path)
        try:
            if request.path in STATIC:
                filename, content_type = STATIC[request.path]
                self.send_payload((PROJECT / "static" / filename).read_bytes(), content_type)
            elif request.path == "/api/catalog":
                data_dir = self.server.data_dir
                self.send_json({**catalog(data_dir), "sites": site_catalog(data_dir)})
            elif request.path == "/api/trajectory":
                args = parse_qs(request.query, max_num_fields=1)
                track = csv_path(self.server.data_dir, "m3_trajectory_csv", args.get("track", [""])[0])
                payload, _, _ = trajectory_data(file_signature(track))
                self.send_json(payload)
            elif request.path in ("/api/overlay", "/api/interpolation"):
                interpolate = request.path == "/api/interpolation"
                args = parse_qs(request.query, max_num_fields=4 if interpolate else 2)
                if site := args.get("site", [""])[0]:
                    track = csv_path(self.server.data_dir, SITE_DIR, site)
                    rss_signature = None
                else:
                    track = csv_path(self.server.data_dir, "m3_trajectory_csv", args.get("track", [""])[0])
                    rss = csv_path(self.server.data_dir, "rss_logs", args.get("rss", [""])[0])
                    rss_signature = file_signature(rss)
                track_signature = file_signature(track)
                if interpolate:
                    try:
                        layer = int(args.get("layer", [""])[0])
                        channel = int(args.get("channel", [""])[0])
                    except ValueError as error:
                        raise DataError("请选择一个已识别的高度层和 RSS 通道。") from error
                    try:
                        from rss_interpolation import interpolated_grid
                    except ImportError as error:
                        raise DataError("在网页目录运行 python -m pip install -r requirements-interpolation.txt 安装插值依赖。") from error
                    self.send_json(interpolated_grid(track_signature, rss_signature, layer, channel))
                elif rss_signature is not None:
                    self.send_json(aligned_data(track_signature, rss_signature))
                else:
                    self.send_json(site_overlay(track_signature))
            else:
                self.send_error(404)
        except DataError as error:
            self.send_json({"error": str(error)}, 422)
        except ConnectionError:
            pass
        except (OSError, csv.Error, UnicodeError, ValueError) as error:
            self.log_error("%s", error)
            self.send_json({"error": "读取失败，请确认 CSV 已同步到本机并可读取。"}, 400)

    def send_json(self, payload, status=200):
        data = json.dumps(payload, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        self.send_payload(data.encode("utf-8"), "application/json; charset=utf-8", status)

    def send_payload(self, data, content_type, status=200):
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Cache-Control", "no-cache")
        if len(data) >= 8192 and "gzip" in self.headers.get("Accept-Encoding", "").split(", "):
            data = gzip.compress(data, compresslevel=2)
            self.send_header("Content-Encoding", "gzip")
        self.send_header("Vary", "Accept-Encoding")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def default_data_dir():
    candidates = [PROJECT.parent, PROJECT.parent.parent]
    if os.name == "nt":
        one_drive_roots = [
            Path(value) for key in ("OneDrive", "OneDriveConsumer", "OneDriveCommercial")
            if (value := os.environ.get(key))
        ]
        one_drive_roots.append(Path.home() / "OneDrive")
        candidates.extend(root / "王课题组" / "RID信道地图" / "UAV_Tx_Pi4" for root in one_drive_roots)
    return next(
        (path for path in candidates
         if (path / "rss_logs").is_dir() and (path / "m3_trajectory_csv").is_dir()),
        PROJECT.parent,
    )


def main():
    parser = argparse.ArgumentParser(description="妙算轨迹与 Master RSS 本地叠加")
    parser.add_argument("--data-dir", type=Path, help="包含两类 CSV 目录的路径")
    parser.add_argument("--port", type=int, default=8765, help="首选端口，0 由系统分配")
    parser.add_argument("--no-browser", action="store_true")
    args = parser.parse_args()
    data_dir = args.data_dir if args.data_dir is not None else default_data_dir()
    if not 0 <= args.port <= 65535:
        parser.error("端口必须在 0 到 65535 之间。")
    for subdir in ("m3_trajectory_csv", "rss_logs"):
        if not (data_dir / subdir).is_dir():
            parser.error(f"数据目录缺少 {subdir}：{data_dir}")

    try:
        listener, previous = managed_listener(
            PROJECT, lambda port: ViewerServer(("127.0.0.1", port), ViewerHandler), args.port
        )
    except (RuntimeError, OSError) as error:
        parser.exit(1, f"本地查看器启动失败：{error}\n")

    if previous is not None:
        print(f"已请求停止 {previous} 端口上的上一实例。", flush=True)
    if args.port and listener.server_port != args.port:
        print(f"首选端口 {args.port} 暂不可用，改用 {listener.server_port}。", flush=True)

    with listener as server:
        server.data_dir = data_dir.resolve()
        url = f"http://127.0.0.1:{server.server_port}/"
        print(f"RSS 轨迹叠加  {url}\n数据  {server.data_dir}\n按 Ctrl+C 退出。", flush=True)
        if not args.no_browser:
            launch = Timer(0.3, webbrowser.open, args=(url,))
            launch.daemon = True
            launch.start()
        try:
            server.serve_forever(poll_interval=0.1)
        except KeyboardInterrupt:
            pass


if __name__ == "__main__":
    main()
