"""Sibson natural-neighbor interpolation on a layer of measured RSS."""

from collections import defaultdict
from functools import lru_cache
import math

import numpy as np
from scipy.spatial import Delaunay, QhullError

from flight_data import DataError, aligned_data
from site_data import site_overlay


EARTH_RADIUS_M = 6378137
SAMPLE_CELL_M = 1.0
MAX_GRID_SIDE = 144


def circumcenter(a, b, c):
    bx, by = b[0] - a[0], b[1] - a[1]
    cx, cy = c[0] - a[0], c[1] - a[1]
    twice_cross = 2 * (bx * cy - by * cx)
    b2, c2 = bx * bx + by * by, cx * cx + cy * cy
    if abs(twice_cross) <= 1e-12 * max(b2, c2):
        return None
    return a[0] + (b2 * cy - c2 * by) / twice_cross, a[1] + (c2 * bx - b2 * cx) / twice_cross


def distance_squared(a, b):
    return (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2


def polygon_area(vertices):
    # The vertices lie on the boundary of a convex intersection.
    n = len(vertices)
    x = sum(p[0] for p in vertices) / n
    y = sum(p[1] for p in vertices) / n
    offsets = [(px - x, py - y) for px, py in vertices]
    offsets.sort(key=lambda p: math.atan2(p[1], p[0]))
    return abs(sum(a[0] * b[1] - a[1] * b[0] for a, b in zip(offsets, offsets[1:] + offsets[:1]))) / 2


def natural_neighbor_values(points, values, queries):
    triangulation = Delaunay(points)
    sites = [tuple(p) for p in points.tolist()]
    exact_sites = {site: index for index, site in enumerate(sites)}
    triangles = triangulation.simplices.tolist()
    neighbors = triangulation.neighbors.tolist()
    centers = [circumcenter(*(sites[index] for index in triangle)) for triangle in triangles]
    radii = [
        distance_squared(center, sites[triangle[0]]) if center is not None else 0
        for triangle, center in zip(triangles, centers)
    ]

    def estimate(query, starting_triangle):
        exact = exact_sites.get(query)
        if exact is not None:
            return values[exact]
        # Inserting the query removes exactly the connected triangles
        # whose circumcircles contain it. Their boundary gives its neighbors.
        pending = [starting_triangle]
        visited = {starting_triangle}
        cavity = set()
        while pending:
            triangle = pending.pop()
            center = centers[triangle]
            radius = radii[triangle]
            if center is None or distance_squared(query, center) > radius + max(1e-10, radius * 1e-12):
                continue
            cavity.add(triangle)
            for adjacent in neighbors[triangle]:
                if adjacent >= 0 and adjacent not in visited:
                    visited.add(adjacent)
                    pending.append(adjacent)

        stolen = defaultdict(list)
        boundary_sites = set()
        for triangle in cavity:
            for vertex in triangles[triangle]:
                stolen[vertex].append(centers[triangle])
            for opposite, adjacent in enumerate(neighbors[triangle]):
                if adjacent in cavity:
                    continue
                a = triangles[triangle][(opposite + 1) % 3]
                b = triangles[triangle][(opposite + 2) % 3]
                if distance_squared(query, sites[a]) < 1e-18:
                    return values[a]
                if distance_squared(query, sites[b]) < 1e-18:
                    return values[b]
                center = circumcenter(query, sites[a], sites[b])
                if center is None:
                    if adjacent < 0:
                        # On a hull edge, Sibson coordinates reduce to the
                        # linear weights of the edge's two sample sites.
                        ax, ay = sites[a]
                        bx, by = sites[b]
                        fraction = ((query[0] - ax) * (bx - ax) + (query[1] - ay) * (by - ay)) / distance_squared(sites[a], sites[b])
                        if -1e-9 <= fraction <= 1 + 1e-9:
                            return values[a] + min(1, max(0, fraction)) * (values[b] - values[a])
                    return None
                boundary_sites.update((a, b))
                stolen[a].append(center)
                stolen[b].append(center)

        area = weighted = 0.0
        for site in sorted(boundary_sites):
            subarea = polygon_area(stolen[site])
            area += subarea
            weighted += subarea * values[site]
        return weighted / area if area > 0 else None

    containing = triangulation.find_simplex(queries)
    return [
        estimate(tuple(query), int(triangle)) if triangle >= 0 else None
        for query, triangle in zip(queries.tolist(), containing)
    ]


def mercator_y(lat):
    return math.asinh(math.tan(math.radians(lat)))


def projected_samples(samples):
    latitudes = [lat for lat, _, _ in samples]
    lat0 = (min(latitudes) + max(latitudes)) / 2
    lon0 = samples[0][1]
    y0 = mercator_y(lat0)
    scale = EARTH_RADIUS_M * math.cos(math.radians(lat0))

    # Consolidate repeated passes and dense clusters into one support point
    # per metre cell while preserving the sample centroid.
    cells = {}
    for lat, lon, power in samples:
        x = scale * math.radians(lon - lon0)
        y = scale * (mercator_y(lat) - y0)
        key = math.floor(x / SAMPLE_CELL_M), math.floor(y / SAMPLE_CELL_M)
        aggregate = cells.setdefault(key, [0.0, 0.0, 0.0, 0])
        aggregate[0] += x
        aggregate[1] += y
        aggregate[2] += power
        aggregate[3] += 1
    means = np.array([[x / n, y / n, power / n] for x, y, power, n in cells.values()])

    def coordinates(x, y):
        return [math.degrees(math.atan(math.sinh(y0 + y / scale))), lon0 + math.degrees(x / scale)]

    return means[:, :2], means[:, 2], coordinates


@lru_cache(maxsize=24)
def interpolated_grid(track_signature, rss_signature, layer, channel):
    data = site_overlay(track_signature) if rss_signature is None else aligned_data(track_signature, rss_signature)
    if not 0 <= layer < len(data["layers"]) or not 0 <= channel < len(data["channels"]):
        raise DataError("请选择一个已识别的高度层和 RSS 通道。")
    samples = []
    for point in data["points"]:
        track = data["track"][point[0]]
        power = point[channel + 1]
        if track[4] == layer and power is not None and abs(track[0]) < 85:
            samples.append((track[0], track[1], power))
    if len(samples) < 3:
        raise DataError("本层此通道的实测点太少，无法生成二维插值。")

    points, powers, coordinates = projected_samples(samples)
    if len(points) < 3:
        raise DataError("本层实测点集中在同一小片区域，无法生成二维插值。")
    west, south = points.min(axis=0)
    east, north = points.max(axis=0)
    span_x, span_y = east - west, north - south
    if min(span_x, span_y) < 1e-6:
        raise DataError("本层实测点接近一条直线，无法生成二维插值。")

    step = max(0.75, max(span_x, span_y) / MAX_GRID_SIDE)
    width = min(MAX_GRID_SIDE, math.ceil(span_x / step))
    height = min(MAX_GRID_SIDE, math.ceil(span_y / step))
    grid_x = west + (np.arange(width) + 0.5) * span_x / width
    grid_y = north - (np.arange(height) + 0.5) * span_y / height
    x, y = np.meshgrid(grid_x, grid_y)
    try:
        estimates = natural_neighbor_values(points, powers, np.column_stack((x.ravel(), y.ravel())))
    except QhullError as error:
        raise DataError("本层实测点接近一条直线，无法生成二维插值。") from error
    values = [round(float(value), 2) if value is not None and math.isfinite(value) else None for value in estimates]
    if all(value is None for value in values):
        raise DataError("本层可插值区域过窄，无法生成二维热图。")
    return {
        "width": width,
        "height": height,
        "bounds": [coordinates(west, south), coordinates(east, north)],
        "values": values,
        "supportPoints": len(points),
    }
