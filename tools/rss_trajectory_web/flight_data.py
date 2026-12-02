"""Read M3 and Master CSVs and align samples on the Master clock."""

from bisect import bisect_left
import csv
from datetime import datetime, timedelta, timezone
from functools import lru_cache
import math
from pathlib import Path

from flight_layers import MIN_LAYER_SECONDS, HeightSample, flight_heights, level_intervals


MASTER_ZONE = timezone(timedelta(hours=8))
MAX_MATCH_SECONDS = 0.10
RTK_FIX_TYPES = {16, 17, 32, 33, 34, 48, 49, 50}
IN_AIR = 2


class DataError(ValueError):
    """An input file cannot be used for the requested view."""


def finite(value):
    try:
        number = float(value)
        return number if math.isfinite(number) else None
    except (ValueError, TypeError):
        return None


def master_epoch(value):
    if value:
        try:
            stamp = datetime.fromisoformat(value)
            if stamp.tzinfo is None:
                stamp = stamp.replace(tzinfo=MASTER_ZONE)
            return stamp.timestamp()
        except ValueError:
            pass
    return None


def clock_rows(reader):
    offset = None
    for row in reader:
        host = finite(row.get("host_unix_time_s"))
        master = finite(row.get("master_unix_time_ns"))
        if master is not None and master > 0:
            corrected = master / 1e9
            if host is not None:
                offset = corrected - host
            yield row, host, corrected, False
        elif host is not None and offset is not None:
            yield row, host, host + offset, True
        else:
            yield row, host, None, False


def rtk_point(row):
    if finite(row.get("rtk_connected")) != 1 or finite(row.get("rtk_position_info")) not in RTK_FIX_TYPES:
        return None
    lat = finite(row.get("rtk_latitude_deg"))
    lon = finite(row.get("rtk_longitude_deg"))
    height = finite(row.get("rtk_hfsl_m"))
    if (lat is None or lon is None or height is None
            or abs(lat) > 90 or abs(lon) > 180 or (lat == 0 and lon == 0)):
        return None
    return lat, lon, height


def file_signature(path):
    stat = path.stat()
    return path, stat.st_mtime_ns, stat.st_size


@lru_cache(maxsize=256)
def file_info(path, modified, size, kind):
    first = last = None
    with path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        header = reader.fieldnames or ()
        if kind == "trajectory":
            if "master_unix_time_ns" not in header:
                return {"name": path.name, "start": None, "end": None, "issue": "缺少 Master 校时列"}
            times = (corrected for _, _, corrected, _ in clock_rows(reader))
        else:
            if "timestamp_local" not in header or not rss_channels(header):
                return {"name": path.name, "start": None, "end": None, "issue": "缺少时间或 RSS 列"}
            times = (master_epoch(row.get("timestamp_local")) for row in reader)
        for stamp in times:
            if stamp is not None:
                first = stamp if first is None else min(first, stamp)
                last = stamp if last is None else max(last, stamp)
    issue = None
    if first is None or first == last:
        issue = "缺少有效 M3–Master 校时区间" if kind == "trajectory" else "缺少有效 RSS 时间区间"
    return {"name": path.name, "start": first, "end": last, "issue": issue}


def rss_channels(header):
    return [name for name in header if name.startswith("rss_") and name.endswith("_dbfs")]


def catalog(data_dir):
    def scan(folder, kind):
        paths = (data_dir / folder).glob("*.csv")
        items = []
        for path in paths:
            try:
                items.append(file_info(*file_signature(path), kind))
            except (OSError, UnicodeError, csv.Error):
                items.append({"name": path.name, "start": None, "end": None, "issue": "CSV 读取失败"})
        return sorted(items, key=lambda item: item["name"], reverse=True)

    trajectories = scan("m3_trajectory_csv", "trajectory")
    rss = scan("rss_logs", "rss")
    pairs = {}
    for track in trajectories:
        if track["issue"]:
            continue
        ranked = []
        for signal in rss:
            if signal["issue"]:
                continue
            overlap = min(track["end"], signal["end"]) - max(track["start"], signal["start"])
            if overlap > 0:
                ranked.append((-overlap, abs(track["start"] - signal["start"]), signal["name"]))
        if ranked:
            pairs[track["name"]] = [name for _, _, name in sorted(ranked)]
    paired = [track for track in trajectories if track["name"] in pairs]
    default = max(paired, key=lambda track: track["start"])["name"] if paired else None
    return {"trajectories": trajectories, "rss": rss, "pairs": pairs, "default": default}


def csv_path(data_dir, subdir, filename):
    if not filename or Path(filename).name != filename or Path(filename).suffix.lower() != ".csv":
        raise DataError("请选择列表中的 CSV。")
    path = data_dir / subdir / filename
    if not path.is_file():
        raise DataError(f"文件已移走或尚未下载到本机：{filename}")
    return path


@lru_cache(maxsize=4)
def trajectory_data(track_signature):
    track = []
    clocks = []
    samples = []
    samples_metadata = []
    with track_signature[0].open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        for row, host, corrected, estimated in clock_rows(reader):
            point = rtk_point(row)
            vo_z = finite(row.get("vo_z_m")) if finite(row.get("vo_z_health")) == 1 else None
            samples.append(HeightSample(
                host,
                finite(row.get("flight_status")) == IN_AIR,
                finite(row.get("velocity_z_mps")),
                -vo_z if vo_z is not None else None,
                point[2] if point is not None else None,
                finite(row.get("fused_altitude_m")),
            ))
            samples_metadata.append((point, corrected, estimated))

    heights, height_ref = flight_heights(samples)
    layers, labels = level_intervals(samples, heights)
    last_host = None
    last_level_point = None
    transfers = []
    for sample, (point, corrected, estimated), height, layer in zip(samples, samples_metadata, heights, labels):
        host = sample.time
        starts_segment = last_host is None or host is None or not 0 <= host - last_host <= 1
        point_index = None
        if not sample.airborne:
            last_level_point = None
        if point is not None and height is not None:
            point_index = len(track)
            track.append([round(point[0], 9), round(point[1], 9), round(height, 3), starts_segment, layer])
            if layer >= 0:
                if last_level_point is not None and last_level_point[1] != layer:
                    departure, origin_layer = last_level_point
                    transfers.append({"first": departure, "last": point_index,
                                      "from": origin_layer, "to": layer})
                last_level_point = (point_index, layer)
        last_host = host if point_index is not None else None
        if corrected is not None:
            clocks.append((corrected, estimated, point_index))

    clocks.sort(key=lambda record: record[:2])
    times, sources = [], []
    for stamp, estimated, index in clocks:
        if not times or times[-1] != stamp:
            times.append(stamp)
            sources.append((estimated, index))
    payload = {
        "track": track, "heightRef": height_ref, "layers": layers,
        "minLayerSeconds": MIN_LAYER_SECONDS, "transfers": transfers,
    }
    return payload, times, sources


@lru_cache(maxsize=3)
def aligned_data(track_signature, rss_signature):
    trajectory, times, sources = trajectory_data(track_signature)
    if len(times) < 2:
        raise DataError("该轨迹缺少有效的 M3–Master 校时区间。")
    rss_path = rss_signature[0]

    points = []
    matched = held = valid_rtk = 0
    with rss_path.open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        channels = rss_channels(reader.fieldnames or ())
        if not channels or "timestamp_local" not in (reader.fieldnames or ()):
            raise DataError("该接收文件缺少时间戳或 RSS 列。")
        for row in reader:
            stamp = master_epoch(row.get("timestamp_local"))
            if stamp is None or not times[0] <= stamp <= times[-1]:
                continue
            near = bisect_left(times, stamp)
            if near > 0 and stamp - times[near - 1] < times[near] - stamp:
                near -= 1
            if abs(stamp - times[near]) > MAX_MATCH_SECONDS:
                continue
            estimated, index = sources[near]
            matched += 1
            held += estimated
            if index is None:
                continue
            valid_rtk += 1
            powers = [finite(row.get(channel)) for channel in channels]
            if any(power is not None for power in powers):
                points.append([index, *powers])
    if not matched:
        raise DataError("两份 CSV 没有可对齐的时间段。请确认它们来自同一轮采集。")

    return {
        **trajectory, "points": points, "channels": channels,
        "matched": matched, "heldClock": held, "validRtk": valid_rtk,
    }
