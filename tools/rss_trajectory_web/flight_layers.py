"""Choose a flight height reference and find sustained level-flight intervals."""

from collections import namedtuple
from itertools import groupby
from statistics import median


HeightSample = namedtuple("HeightSample", "time airborne vertical_speed vo rtk fused")
# Five consecutive one-second medians suppress both sensor noise and brief pauses.
HALF_WINDOW = 2
MIN_SEED_SECONDS = 6
MIN_LAYER_SECONDS = 120
WINDOW_SPAN_M = 0.45
WINDOW_CHANGE_M = 0.20
MAX_MONOTONIC_STEP_M = 0.015
MAX_VERTICAL_SPEED = 0.25
MERGE_DISTANCE_M = 0.65
POINT_TOLERANCE_M = 0.65


def flight_heights(samples):
    first_air = next((i for i, sample in enumerate(samples) if sample.airborne), None)
    reference_time = samples[first_air].time if first_air is not None else None
    preflight = frozenset(
        i for i, sample in enumerate(samples[:first_air])
        if reference_time is not None and sample.time is not None
        and not sample.airborne and 0 <= reference_time - sample.time <= 5
    )
    coverage_samples = [i for i, sample in enumerate(samples) if sample.airborne] or range(len(samples))
    candidates = {}
    for field, relative, absolute in (
        ("vo", "VO 相对起飞点高度", "VO 本地高度"),
        ("rtk", "RTK 相对起飞点高度", "RTK 海拔"),
        ("fused", "融合位置相对起飞点高度", "融合位置椭球高"),
    ):
        values = [getattr(sample, field) for sample in samples]
        coverage = sum(values[i] is not None for i in coverage_samples) / max(1, len(coverage_samples))
        ground = [values[i] for i in preflight if values[i] is not None]
        baseline = median(ground) if len(ground) >= 3 else None
        candidates[field] = (values, relative, absolute, coverage, baseline)

    for values, relative, _, coverage, baseline in candidates.values():
        if coverage >= 0.9 and baseline is not None:
            return [None if height is None else height - baseline for height in values], relative
    fallback = [candidates[field] for field in ("rtk", "vo", "fused")]
    for values, _, absolute, coverage, _ in fallback:
        if coverage >= 0.9:
            return values, absolute
    values, _, absolute, coverage, _ = max(fallback, key=lambda candidate: candidate[3])
    return values, absolute if coverage else "无可用高度"


def level_intervals(samples, heights):
    bins = []
    for tick, rows in groupby(
        range(len(samples)),
        key=lambda i: None if samples[i].time is None else int(samples[i].time),
    ):
        indices = [i for i in rows if samples[i].airborne and heights[i] is not None]
        if tick is not None and indices:
            speeds = [abs(samples[i].vertical_speed) for i in indices if samples[i].vertical_speed is not None]
            bins.append((tick, median(heights[i] for i in indices), median(speeds) if speeds else 0, indices))

    runs = []
    for center in range(HALF_WINDOW, len(bins) - HALF_WINDOW):
        window = bins[center - HALF_WINDOW:center + HALF_WINDOW + 1]
        base_tick = window[0][0]
        if any(b[0] != base_tick + i for i, b in enumerate(window)):
            continue
        levels = [b[1] for b in window]
        if max(levels) - min(levels) > WINDOW_SPAN_M or abs(levels[-1] - levels[0]) > WINDOW_CHANGE_M:
            continue
        steps = [b - a for a, b in zip(levels, levels[1:])]
        if min(steps) > MAX_MONOTONIC_STEP_M or max(steps) < -MAX_MONOTONIC_STEP_M:
            continue
        if bins[center][2] > MAX_VERTICAL_SPEED:
            continue
        if (not runs or runs[-1][-1] != center - 1
                or abs(bins[center][1] - bins[runs[-1][0]][1]) > WINDOW_SPAN_M):
            runs.append([])
        runs[-1].append(center)

    intervals = level_dwell_intervals(bins, runs, samples)
    intervals.sort(key=lambda interval: interval[0])
    groups = []
    for height, run in intervals:
        if not groups or height - groups[-1][0] > MERGE_DISTANCE_M:
            groups.append((height, set()))
        groups[-1][1].update(run)

    labels = [-1] * len(samples)
    layers = []
    for _, indices in groups:
        center = median(bins[i][1] for i in indices)
        included = [index for i in sorted(indices) for index in bins[i][3] if abs(heights[index] - center) <= POINT_TOLERANCE_M]
        if not included:
            continue
        for index in included:
            labels[index] = len(layers)
        layers.append({
            "height": round(center, 2),
            "low": round(min(heights[index] for index in included), 3),
            "high": round(max(heights[index] for index in included), 3),
            "seconds": len(indices),
        })
    return layers, labels


def level_dwell_intervals(bins, runs, samples):
    intervals = {}
    for run in runs:
        if len(run) < MIN_SEED_SECONDS:
            continue
        edge = max(1, len(run) // 4)
        start = median(bins[i][1] for i in run[:edge])
        end = median(bins[i][1] for i in run[-edge:])
        if abs(end - start) > WINDOW_CHANGE_M:
            continue
        center = median(bins[i][1] for i in run)

        # Extend across brief detector misses while height and vertical speed
        # still support one continuous flight level.
        def stays_level(index, adjacent):
            _, height, vertical_speed, _ = bins[index]
            return (bins[index][0] - bins[adjacent][0] == index - adjacent
                    and abs(height - center) <= POINT_TOLERANCE_M
                    and vertical_speed <= MAX_VERTICAL_SPEED)

        first, last = run[0], run[-1]
        while first > 0 and stays_level(first - 1, first):
            first -= 1
        while last + 1 < len(bins) and stays_level(last + 1, last):
            last += 1

        start_time = samples[bins[first][3][0]].time
        end_time = samples[bins[last][3][-1]].time
        if end_time - start_time >= MIN_LAYER_SECONDS and (first, last) not in intervals:
            dwell = range(first, last + 1)
            intervals[first, last] = median(bins[i][1] for i in dwell), dwell
    return list(intervals.values())
