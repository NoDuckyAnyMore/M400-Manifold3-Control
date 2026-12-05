"""Display previously aligned RSS and trajectory CSVs grouped by experiment site."""

from collections import defaultdict
import csv
from functools import lru_cache
from statistics import median

from flight_data import DataError, finite, master_epoch, rss_channels
from flight_layers import MERGE_DISTANCE_M, MIN_LAYER_SECONDS


SITE_DIR = "按场地汇总"
REQUIRED = {"flight_id", "latitude_deg", "longitude_deg", "timestamp_local",
            "height_above_takeoff_m", "height_layer_m"}
RECEIVER_WIRING = {("N", "E"): "engineering-north", ("E", "N"): "xinyuan"}


def site_catalog(data_dir):
    return [{"name": path.name, "label": path.stem.removesuffix("_全高度_RSS轨迹")}
            for path in sorted((data_dir / SITE_DIR).glob("*.csv")) if path.is_file()]


def layer_groups(heights):
    groups = []
    for height in sorted(heights):
        if not groups or height - groups[-1][0] > MERGE_DISTANCE_M:
            groups.append([])
        groups[-1].append(height)
    return groups


@lru_cache(maxsize=2)
def site_overlay(signature):
    flights = defaultdict(list)
    level_heights = set()
    wiring = set()
    held_clock = 0
    with signature[0].open(encoding="utf-8-sig", newline="") as stream:
        reader = csv.DictReader(stream)
        header = reader.fieldnames or ()
        channels = rss_channels(header)
        if not REQUIRED.issubset(header) or not channels:
            raise DataError("汇总 CSV 缺少轨迹、高度层或 RSS 列。")
        for row in reader:
            flight = row.get("flight_id")
            stamp = master_epoch(row.get("timestamp_local"))
            lat = finite(row.get("latitude_deg"))
            lon = finite(row.get("longitude_deg"))
            height = finite(row.get("height_above_takeoff_m"))
            if (not flight or stamp is None or height is None or lat is None or lon is None
                    or abs(lat) > 90 or abs(lon) > 180 or (lat == 0 and lon == 0)):
                continue
            level = finite(row.get("height_layer_m"))
            if level is not None:
                level_heights.add(level)
            powers = [finite(row.get(channel)) for channel in channels]
            flights[flight].append((stamp, lat, lon, height, level, powers))
            wiring.add((row.get("rf0_direction"), row.get("rf1_direction")))
            held_clock += row.get("m3_clock_source") == "held_offset"

    if not flights:
        raise DataError("汇总 CSV 没有可用的 RSS 轨迹点。")

    groups = layer_groups(level_heights)
    labels = {height: index for index, group in enumerate(groups) for height in group}
    layers = [{"height": round(median(group), 2), "low": float("inf"),
               "high": -float("inf"), "seconds": 0.0} for group in groups]
    track, points, transfers = [], [], []
    for rows in flights.values():
        previous_time, previous_layer, last_level = None, -1, None
        for stamp, lat, lon, height, level, powers in sorted(rows, key=lambda row: row[0]):
            gap = stamp - previous_time if previous_time is not None else None
            starts_segment = gap is None or gap > 1
            layer = labels.get(level, -1)
            index = len(track)
            track.append([lat, lon, height, starts_segment, layer])
            if any(power is not None for power in powers):
                points.append([index, *powers])
            if starts_segment:
                last_level = None
            if layer >= 0:
                info = layers[layer]
                info["low"] = min(info["low"], height)
                info["high"] = max(info["high"], height)
                if not starts_segment and layer == previous_layer:
                    info["seconds"] += gap
                if last_level is not None and last_level[1] != layer:
                    first, origin = last_level
                    transfers.append({"first": first, "last": index, "from": origin, "to": layer})
                last_level = (index, layer)
            previous_time, previous_layer = stamp, layer
    for layer in layers:
        layer["seconds"] = round(layer["seconds"])

    return {"track": track, "points": points, "channels": channels, "layers": layers,
            "minLayerSeconds": MIN_LAYER_SECONDS, "transfers": transfers,
            "heightRef": "相对各轮起飞点高度", "flightCount": len(flights),
            "matched": len(track), "heldClock": held_clock, "validRtk": len(track),
            "receiverSite": RECEIVER_WIRING.get(next(iter(wiring))) if len(wiring) == 1 else None}
