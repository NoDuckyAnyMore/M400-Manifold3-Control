"use strict";

const $ = (id) => document.getElementById(id);
const count = new Intl.NumberFormat("zh-CN");
const palette = ["440154", "482878", "3e4989", "31688e", "26828e", "1f9e89", "35b779", "6ece58", "b5de2b", "fde725"];
const rgb = palette.map((hex) => [0, 2, 4].map((index) => parseInt(hex.slice(index, index + 2), 16)));
const colors = Array.from({length: 256}, (_, index) => {
    const offset = index * 9 / 255;
    const segment = Math.min(8, Math.floor(offset));
    const fraction = offset - segment;
    return rgb[segment].map((value, c) => Math.round(value + (rgb[segment + 1][c] - value) * fraction));
});
const pointColors = colors.map((color) => "rgb(" + color.join(",") + ")");

function colorIndex(value, low, high) {
    return Math.round(Math.max(0, Math.min(1, (value - low) / (high - low))) * 255);
}

$("gradient").style.background = "linear-gradient(to right," + palette.map((hex) => "#" + hex).join(",") + ")";

// Antenna orientation shown for the TX0→TXA and TX1→TXB cabling assumption.
const TX_WIRING = [{name: "TXA", across: true}, {name: "TXB", across: false}];
const NORTH = {label: "正北", angle: 0};
const EAST = {label: "正东", angle: Math.PI / 2};
const RX_WIRING = new Map([
    ["engineering-north", [NORTH, EAST]],
    ["xinyuan", [EAST, NORTH]],
]);
const DEFAULT_RX_SITE = "engineering-north";
const receiverSite = $("receiver-site");
let catalog = null;
let overlay = null;
let bounds = null;
let overlayRequest;
let frame;
let lastFilters;
let prepared;
let interpolationRequest;
let interpolationTimer;
const grid = new MapGrid($("map-grid"), scheduleDraw, mapNote, openSample);
updateAntennaDirections();

function receiverSiteKey() {
    return "rss-trajectory.receiver-site:" + $("trajectory").value;
}

function restoreReceiverSite(suggested = DEFAULT_RX_SITE) {
    let saved;
    try { saved = localStorage.getItem(receiverSiteKey()); } catch {}
    receiverSite.value = RX_WIRING.has(saved) ? saved : (RX_WIRING.has(suggested) ? suggested : DEFAULT_RX_SITE);
}

function updateAntennaDirections() {
    const wiring = RX_WIRING.get(receiverSite.value) ?? RX_WIRING.get(DEFAULT_RX_SITE);
    $("receiver-mapping").textContent = wiring.map(({label}, rx) => "RF" + rx + " " + label).join(" · ");
    for (const panel of grid.panels) {
        const tx = grid.combined ? null : TX_WIRING[panel.tx];
        const rx = wiring[panel.rx];
        panel.caption.textContent = "RF" + panel.rx + " " + rx.label +
            (tx ? " · " + tx.name + (tx.across ? " 垂直航线" : " 平行航线") : "");
        drawAntennaDirections(panel, rx, prepared?.routeAxis ?? null, tx);
    }
}

function mapNote(message, mode) {
    if (mode) $("base-mode").value = mode;
    $("map-note").textContent = message;
    $("map-note").hidden = !message;
}

function mapMessage(message) {
    $("map-message").textContent = message;
    $("map-message").hidden = !message;
}

function signalChannel(channels, rx, tx) {
    const exact = channels.indexOf("rss_rx" + rx + "_tx" + tx + "_dbfs");
    return exact < 0 && rx === 0 ? channels.indexOf("rss_tx" + tx + "_dbfs") : exact;
}

function combinedChannel(channels, rx) {
    const index = channels.indexOf("rss_rx" + rx + "_combined_dbfs");
    return index < 0 && rx === 0 ? channels.indexOf("rss_combined_dbfs") : index;
}

function configureChannels() {
    const control = $("combined-view");
    const channels = overlay?.channels ?? [];
    const totals = [0, 1].map((rx) => combinedChannel(channels, rx));
    control.disabled = !overlay?.track.length || totals.every((index) => index < 0);
    if (control.disabled) control.checked = false;
    const combined = control.checked;
    grid.setCombined(combined);
    $("map-title").textContent = combined ? "按 RX 合并" : "四路 RSS 对照";
    for (const panel of grid.panels) {
        panel.channel = combined ? (panel.tx === 0 ? totals[panel.rx] : -1)
            : signalChannel(channels, panel.rx, panel.tx);
        panel.heading.textContent = "RX" + panel.rx + (combined ? " · TX0 + TX1" : " · TX" + panel.tx);
        panel.element.setAttribute("aria-label", panel.heading.textContent);
        panel.badge.hidden = panel.channel >= 0 || !channels.length;
    }
    prepared = null;
    updateAntennaDirections();
}

function surfaceOpacity() {
    return 1 - Number($("opacity-setting").value) / 100;
}

function closePopups() {
    for (const panel of grid.panels) panel.map.closePopup();
}

function fillSelect(select, items, value, placeholder) {
    const prompt = new Option(placeholder, "");
    prompt.disabled = true;
    select.replaceChildren(prompt);
    for (const [id, label] of items) select.add(new Option(label, id));
    select.value = items.some(([id]) => id === value) ? value : "";
    select.disabled = items.length === 0;
}

async function json(url, signal) {
    const response = await fetch(url, {signal});
    const payload = await response.json();
    if (!response.ok) throw new Error(payload.error || "本地服务器读取失败。");
    return payload;
}

function selectedSite() {
    const value = $("trajectory").value;
    return value.startsWith("site:") ? value.slice(5) : "";
}

function pairLabel() {
    $("rss").title = $("rss").value;
    if (selectedSite()) return "已选场地汇总，轨迹与 RSS 已对齐。";
    const name = $("trajectory").value;
    const record = catalog.trajectories.find((item) => item.name === name);
    if (!record) return "请选择一份妙算轨迹 CSV。";
    if (record.issue) return record.issue;
    const suggested = catalog.pairs[name] || [];
    if (suggested[0] === $("rss").value && suggested.length) return "已按实际采集时间自动配对。";
    if (!$("rss").value) return suggested.length ? "仅显示轨迹。" : "未找到时间重叠的 RSS 文件。";
    return "已手动选择 RSS 文件。";
}

function selectRss(preferred) {
    if (selectedSite()) {
        fillSelect($("rss"), [], "", "场地汇总已含 RSS");
        $("pair-status").textContent = pairLabel();
        return;
    }
    const suggested = catalog.pairs[$("trajectory").value] || [];
    const records = new Map(catalog.rss.map((item) => [item.name, item]));
    const order = [...suggested, ...catalog.rss.map((item) => item.name).filter((name) => !suggested.includes(name))];
    const items = order.map((name) => {
        const issue = records.get(name).issue;
        return [name, name.replace(/^laptop_master_rss_/, "") + (issue ? "（" + issue + "）" : "")];
    });
    fillSelect($("rss"), items, preferred ?? suggested[0], "仅查看轨迹");
    $("rss").options[0].disabled = false;
    $("pair-status").textContent = pairLabel();
}

async function refresh() {
    $("refresh").disabled = true;
    $("pair-status").textContent = "正在扫描 CSV…";
    try {
        const priorTrack = $("trajectory").value;
        const priorRss = $("rss").value;
        catalog = await json("/api/catalog");
        const sites = (catalog.sites ?? []).map(({name, label}) => ["site:" + name, "场地汇总 · " + label]);
        const tracks = [...sites, ...catalog.trajectories.map(({name, issue}) =>
            [name, name + (issue ? "（" + issue + "）" : "")])];
        const keepTrack = tracks.some(([name]) => name === priorTrack);
        fillSelect($("trajectory"), tracks, keepTrack ? priorTrack : (catalog.default ?? sites[0]?.[0]), "选择轨迹或场地");
        const keepRss = keepTrack && (!priorRss || catalog.rss.some((item) => item.name === priorRss));
        selectRss(keepRss ? priorRss : undefined);
        await loadOverlay();
    } catch (error) {
        mapMessage(error.message);
        $("pair-status").textContent = "CSV 列表读取失败。";
    } finally {
        $("refresh").disabled = false;
    }
}

const heightControls = ["height-min", "height-max"];
const colorControls = ["color-min", "color-max", "in-range", "auto-color"];
const layerControls = ["height-layer", "previous-layer", "next-layer", "reset-height"];
function measureLimits() {
    const channels = grid.panels.map((panel) => panel.channel + 1).filter((channel) => channel > 0);
    const power = [];
    for (const point of overlay.points) {
        for (const channel of channels) {
            if (point[channel] !== null) power.push(point[channel]);
        }
    }
    power.sort((a, b) => a - b);
    if (!power.length) return [-90, -10];
    const low = Math.floor(power[Math.floor((power.length - 1) * 0.02)]);
    const high = Math.ceil(power[Math.ceil((power.length - 1) * 0.98)]);
    return [low, Math.max(low + 1, high)];
}

function resetColors() {
    const [low, high] = measureLimits();
    $("color-min").value = low;
    $("color-max").value = high;
    scheduleDraw();
}

function interpolationStatus(message, failed = false) {
    const status = $("interpolation-status");
    status.textContent = message;
    status.hidden = !message;
    status.classList.toggle("error", failed);
}

function updateInterpolation() {
    clearTimeout(interpolationTimer);
    interpolationRequest?.abort();
    for (const panel of grid.panels) {
        panel.raster = null;
        panel.image?.remove();
        panel.image = null;
        panel.rasterStyle = null;
    }
    const control = $("interpolate");
    const layer = $("height-layer").value;
    const panels = grid.panels.filter((panel) => panel.channel >= 0);
    const available = overlay?.layers.length && panels.length && overlay.track.length;
    control.disabled = !available || !overlay.layers[layer];
    $("opacity-setting").disabled = control.disabled || !control.checked;
    if (control.disabled || !control.checked) {
        interpolationStatus(control.disabled && available ? "选定一个高度层后可插值。" : "");
        return;
    }

    const request = new AbortController();
    interpolationRequest = request;
    interpolationStatus("正在计算各路自然邻域插值…");
    const site = selectedSite();
    const params = site ? {site, layer} : {track: $("trajectory").value, rss: $("rss").value, layer};
    interpolationTimer = setTimeout(async () => {
        const results = await Promise.allSettled(panels.map(async (panel) => {
            const query = new URLSearchParams({...params, channel: panel.channel});
            const raster = await json("/api/interpolation?" + query, request.signal);
            if (!request.signal.aborted) {
                panel.raster = {...raster, layer: Number(layer)};
                scheduleDraw();
            }
        }));
        if (request.signal.aborted) return;
        const failed = results.filter((result) => result.status === "rejected");
        const complete = results.length - failed.length;
        const warning = failed[0]?.reason.message ?? "";
        interpolationStatus(complete ? "已叠加 " + complete + " 路热图" + (warning ? " · " + warning : "。") : warning, Boolean(warning));
    }, 120);
}

function renderInterpolation(panel, limits, restrict) {
    const raster = panel.raster;
    if (!raster || raster.layer !== limits.layer) return;
    if (panel.image && panel.rasterMode !== grid.mode) {
        panel.image.setBounds(raster.bounds.map((point) => grid.toDisplay(point)));
        panel.rasterMode = grid.mode;
    }
    const {powerLow, powerHigh} = limits;
    const style = [powerLow, powerHigh, restrict].join(",");
    if (style === panel.rasterStyle) return;

    const canvas = document.createElement("canvas");
    canvas.width = raster.width;
    canvas.height = raster.height;
    const ctx = canvas.getContext("2d");
    const image = ctx.createImageData(raster.width, raster.height);
    for (const [i, power] of raster.values.entries()) {
        if (power === null || (restrict && (power < powerLow || power > powerHigh))) continue;
        const offset = i * 4;
        const [r, g, b] = colors[colorIndex(power, powerLow, powerHigh)];
        image.data[offset] = r;
        image.data[offset + 1] = g;
        image.data[offset + 2] = b;
        image.data[offset + 3] = 255;
    }
    ctx.putImageData(image, 0, 0);
    const url = canvas.toDataURL("image/png");
    if (panel.image) {
        panel.image.setUrl(url);
    } else {
        panel.image = L.imageOverlay(url, raster.bounds.map((point) => grid.toDisplay(point)), {
            pane: "rssSurface",
            opacity: surfaceOpacity(),
            alt: grid.combined ? "RX" + panel.rx + " 合并自然邻域热图"
                : "RF" + panel.rx + " · " + TX_WIRING[panel.tx].name + " 自然邻域热图",
        }).addTo(panel.map);
    }
    panel.rasterStyle = style;
    panel.rasterMode = grid.mode;
}

function showHeight(mode) {
    const select = $("height-layer");
    select.value = mode;
    const layer = overlay.layers[mode];
    if (mode !== "custom") {
        const low = layer?.low ?? overlay.heightLow;
        const high = layer?.high ?? overlay.heightHigh;
        $("height-min").value = Number.isFinite(low) ? low : "";
        $("height-max").value = Number.isFinite(high) ? high : "";
    }
    const total = overlay.layers.length;
    $("previous-layer").disabled = total === 0 || mode === "all";
    $("next-layer").disabled = total === 0 || mode === String(total - 1);
    $("layer-status").textContent = layer
        ? "第 " + (Number(mode) + 1) + " / " + total + " 层 · 平飞 " + count.format(layer.seconds) + " 秒"
        : total ? "自动识别 " + total + " 个平飞层。" : "未识别到连续平飞 " + (overlay.minLayerSeconds ?? 120) + " 秒的高度层。";
    closePopups();
    updateInterpolation();
    scheduleDraw();
}

function stepHeight(direction) {
    if (!overlay?.layers.length) return;
    const current = $("height-layer").value;
    if (current === "all" || current === "custom") {
        if (direction > 0) showHeight("0");
        else if (current === "custom") showHeight("all");
        return;
    }
    const next = Number(current) + direction;
    if (next < 0) showHeight("all");
    else if (next < overlay.layers.length) showHeight(String(next));
}

function configureHeight() {
    $("height-reference").textContent = overlay.heightRef;
    const select = $("height-layer");
    const custom = new Option("自定义高度范围", "custom");
    custom.disabled = !overlay.track.length;
    select.replaceChildren(new Option("全部高度", "all"), ...overlay.layers.map((layer, index) =>
        new Option("第 " + (index + 1) + " 层 · " + layer.height.toFixed(1) + " m", String(index))), custom);
    select.disabled = !overlay.layers.length && !overlay.track.length;
    $("reset-height").disabled = select.disabled;
    heightControls.forEach((id) => $(id).disabled = !overlay.track.length);
    showHeight("all");
}

function fitTrack() {
    if (bounds) grid.fit(bounds);
}

function clearOverlay() {
    overlay = bounds = prepared = lastFilters = null;
    for (const panel of grid.panels) {
        panel.channel = -1;
        panel.screenPoints = [];
        panel.badge.hidden = true;
    }
    updateAntennaDirections();
    updateInterpolation();
    grid.clearBasemap();
    mapNote("");
    closePopups();
    for (const id of [...heightControls, ...colorControls, ...layerControls]) $(id).disabled = true;
    $("height-layer").replaceChildren(new Option("全部高度", "all"));
    $("layer-status").textContent = "";
    $("filter-error").hidden = true;
    $("combined-view").disabled = true;
    $("transfer-note").hidden = true;
    for (const id of ["matched", "held", "shown"]) $(id).textContent = "–";
    $("height-reference").textContent = "选择文件后显示";
    $("fit").disabled = true;
    $("legend").hidden = true;
    scheduleDraw();
}

async function loadOverlay() {
    overlayRequest?.abort();
    restoreReceiverSite();
    clearOverlay();
    $("pair-status").textContent = pairLabel();
    const track = $("trajectory").value;
    const rss = $("rss").value;
    const site = selectedSite();
    if (!track) {
        mapMessage($("pair-status").textContent);
        return;
    }
    const request = new AbortController();
    overlayRequest = request;
    mapMessage(site ? "正在读取场地汇总…" : "正在识别高度层" + (rss ? "并对齐 RSS…" : "…"));
    try {
        let data;
        if (site) {
            data = await json("/api/overlay?" + new URLSearchParams({site}), request.signal);
        } else if (rss) {
            try {
                const query = new URLSearchParams({track, rss});
                data = await json("/api/overlay?" + query, request.signal);
            } catch (error) {
                if (request.signal.aborted) return;
                $("pair-status").textContent = error.message + " 仅显示轨迹。";
            }
        }
        if (!data) {
            const query = new URLSearchParams({track});
            const trajectory = await json("/api/trajectory?" + query, request.signal);
            data = {...trajectory, points: [], channels: []};
        }
        if (request.signal.aborted) return;
        if (site) {
            restoreReceiverSite(data.receiverSite);
            $("pair-status").textContent = "场地汇总 · " + data.flightCount + " 轮采集";
        }
        $("matched").textContent = data.matched === undefined ? "–" : count.format(data.matched);
        $("held").textContent = data.heldClock === undefined ? "–" : count.format(data.heldClock);
        overlay = data;
        configureChannels();
        overlay.heightLow = Infinity;
        overlay.heightHigh = -Infinity;
        bounds = L.latLngBounds();
        for (const [lat, lon, height] of overlay.track) {
            bounds.extend([lat, lon]);
            overlay.heightLow = Math.min(overlay.heightLow, height);
            overlay.heightHigh = Math.max(overlay.heightHigh, height);
        }
        configureHeight();
        if (!data.track.length) {
            $("shown").textContent = "0";
            mapMessage("这份轨迹暂无有效 RTK 地图坐标。");
            bounds = null;
            return;
        }
        if (grid.panels.some((panel) => panel.channel >= 0)) {
            colorControls.forEach((id) => $(id).disabled = false);
            $("in-range").checked = false;
            resetColors();
        }
        $("fit").disabled = false;
        mapMessage("");
        grid.setBasemap($("base-mode").value);
        fitTrack();
        scheduleDraw();
    } catch (error) {
        if (error.name !== "AbortError") mapMessage(error.message);
    }
}

function scheduleDraw() {
    if (frame === undefined) {
        frame = requestAnimationFrame(() => {
            frame = undefined;
            draw();
        });
    }
}

function readFilters() {
    const heightLow = $("height-min").valueAsNumber;
    const heightHigh = $("height-max").valueAsNumber;
    const hasSignal = grid.panels.some((panel) => panel.channel >= 0);
    const powerLow = hasSignal ? $("color-min").valueAsNumber : -90;
    const powerHigh = hasSignal ? $("color-max").valueAsNumber : -10;
    const mode = $("height-layer").value;
    const layer = mode === "all" || mode === "custom" ? null : Number(mode);
    let issue = "";
    if (!Number.isFinite(heightLow) || !Number.isFinite(heightHigh) || heightLow > heightHigh) {
        issue = "请填写有效的高度上下限，最低高度须小于或等于最高高度。";
    } else if (!Number.isFinite(powerLow) || !Number.isFinite(powerHigh) || powerLow >= powerHigh) {
        issue = "RSS 下限须小于上限。";
    }
    $("filter-error").textContent = issue;
    $("filter-error").hidden = !issue;
    if (!issue) {
        lastFilters = {heightLow, heightHigh, powerLow, powerHigh, layer};
    }
    return lastFilters;
}

function estimateRouteAxis(track, visible) {
    let northSouth = 0;
    let diagonal = 0;
    let distance = 0;
    let previous = null;
    for (const [i, point] of track.entries()) {
        if (!visible[i]) {
            previous = null;
            continue;
        }
        if (previous && !point[3]) {
            const n = (point[0] - previous[0]) * 111195;
            const e = (point[1] - previous[1]) * 111195 * Math.cos(point[0] * Math.PI / 180);
            const step = Math.hypot(n, e);
            if (step >= 0.05 && step <= 20) {
                northSouth += (n * n - e * e) / step;
                diagonal += 2 * n * e / step;
                distance += step;
            }
        }
        previous = point;
    }
    if (distance < 5 || Math.hypot(northSouth, diagonal) < distance * 0.35) return null;
    return Math.atan2(diagonal, northSouth) / 2;
}

function preparePlot(limits, restrict) {
    const {heightLow, heightHigh, powerLow, powerHigh, layer} = limits;
    const key = [heightLow, heightHigh, powerLow, powerHigh, layer, restrict].join(",");
    if (prepared?.key === key) return prepared;
    const visible = overlay.track.map((point) =>
        point[2] >= heightLow && point[2] <= heightHigh && (layer === null || point[4] === layer));
    const transfer = new Uint8Array(overlay.track.length);
    let segments = 0;
    for (const motion of overlay.transfers ?? []) {
        if (layer !== null && motion.from !== layer && motion.to !== layer) continue;
        for (let i = motion.first; i <= motion.last; i++) {
            if (layer !== null || visible[i]) {
                transfer[i] = 1;
                segments++;
            }
        }
    }
    $("transfer-note").hidden = segments === 0;
    const panels = grid.activePanels;
    const samples = panels.map(() => []);
    let shown = 0;
    for (const row of overlay.points) {
        const index = row[0];
        if (!visible[index]) continue;
        let shownInPanel = false;
        for (const [i, panel] of panels.entries()) {
            if (panel.channel < 0) continue;
            const power = row[panel.channel + 1];
            if (power === null || (restrict && (power < powerLow || power > powerHigh))) continue;
            samples[i].push([index, power, colorIndex(power, powerLow, powerHigh)]);
            shownInPanel = true;
        }
        if (shownInPanel) shown++;
    }

    const routeAxis = estimateRouteAxis(overlay.track, visible);
    prepared = {key, visible, transfer, samples, shown, routeAxis};
    updateAntennaDirections();
    return prepared;
}

function prepareCanvas(panel, size, ratio) {
    const canvas = panel.canvas;
    const width = Math.round(size.x * ratio);
    const height = Math.round(size.y * ratio);
    if (canvas.width !== width || canvas.height !== height || !canvas.style.width) {
        canvas.width = width;
        canvas.height = height;
        canvas.style.width = size.x + "px";
        canvas.style.height = size.y + "px";
    }
    L.DomUtil.setPosition(canvas, panel.map.containerPointToLayerPoint([0, 0]));
    const ctx = canvas.getContext("2d");
    ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
    ctx.clearRect(0, 0, size.x, size.y);
    return ctx;
}

function draw() {
    if (!grid.ready) return;
    const size = grid.first.getSize();
    const ratio = window.devicePixelRatio || 1;
    const contexts = grid.activePanels.map((panel) => prepareCanvas(panel, size, ratio));
    if (!overlay?.track.length) return;
    const limits = readFilters();
    if (!limits) return;
    const restrict = $("in-range").checked;
    const plot = preparePlot(limits, restrict);
    const {visible, transfer, samples, shown} = plot;
    const zoom = grid.first.getZoom();
    if (plot.zoom !== zoom || plot.mode !== grid.mode) {
        plot.zoom = zoom;
        plot.mode = grid.mode;
        plot.projected = overlay.track.map(([lat, lon], i) =>
            visible[i] || transfer[i] ? grid.first.project(grid.toDisplay([lat, lon]), zoom).round() : null);
    }
    const origin = grid.first.getPixelOrigin().add(grid.first.containerPointToLayerPoint([0, 0]));
    const pixels = new Array(visible.length);
    let previous = null;
    let previousTransfer = null;
    let pathPoints = 0;
    const path = new Path2D();
    const transferPath = new Path2D();
    for (const [i, projected] of plot.projected.entries()) {
        const point = projected?.subtract(origin);
        const breaks = overlay.track[i][3];
        if (visible[i] && point) {
            pixels[i] = point;
            pathPoints++;
            if (!previous || breaks) path.moveTo(point.x, point.y);
            else if (!point.equals(previous)) path.lineTo(point.x, point.y);
            previous = point;
        } else previous = null;
        if (transfer[i] && point) {
            if (!previousTransfer || breaks) transferPath.moveTo(point.x, point.y);
            else if (!point.equals(previousTransfer)) transferPath.lineTo(point.x, point.y);
            previousTransfer = point;
        } else previousTransfer = null;
    }
    for (const [i, panel] of grid.activePanels.entries()) {
        renderInterpolation(panel, limits, restrict);
        const ctx = contexts[i];
        ctx.strokeStyle = "#3c514a";
        ctx.lineWidth = 1.15;
        ctx.lineJoin = "round";
        ctx.stroke(path);
        const cells = new Map();
        for (const sample of samples[i]) {
            const {x, y} = pixels[sample[0]];
            if (x < 0 || x >= size.x || y < 0 || y >= size.y) continue;
            cells.set(Math.round(y) * (size.x + 1) + Math.round(x), sample);
        }
        panel.screenPoints = [];
        for (const [index, power, color] of cells.values()) {
            const {x, y} = pixels[index];
            ctx.fillStyle = pointColors[color];
            ctx.fillRect(x - 1.5, y - 1.5, 3, 3);
            panel.screenPoints.push({x, y, power, height: overlay.track[index][2]});
        }
        ctx.strokeStyle = "#b95822";
        ctx.lineWidth = 1.8;
        ctx.setLineDash([5, 3]);
        ctx.stroke(transferPath);
        ctx.setLineDash([]);
    }
    const hasSignal = grid.panels.some((panel) => panel.channel >= 0);
    $("shown").textContent = hasSignal ? count.format(shown) : "–";
    mapMessage(pathPoints === 0 ? "当前高度范围内没有轨迹。" : "");
    $("legend").hidden = !hasSignal;
    if (!hasSignal) return;
    const {powerLow, powerHigh} = limits;
    $("legend-min").textContent = (restrict ? "" : "≤ ") + powerLow;
    $("legend-mid").textContent = ((powerLow + powerHigh) / 2).toLocaleString("zh-CN", {maximumFractionDigits: 2});
    $("legend-max").textContent = (restrict ? "" : "≥ ") + powerHigh;
}

function openSample(panel, event) {
    let closest;
    let best = 9 ** 2;
    for (const point of panel.screenPoints) {
        const distance = (point.x - event.containerPoint.x) ** 2 + (point.y - event.containerPoint.y) ** 2;
        if (distance < best) {
            best = distance;
            closest = point;
        }
    }
    if (closest) {
        const contents = document.createElement("div");
        contents.textContent = closest.power.toFixed(2) + " dBFS · " + overlay.heightRef + " " + closest.height.toFixed(2) + " m";
        L.popup({autoPan: false}).setLatLng(event.latlng).setContent(contents).openOn(panel.map);
    }
}

async function toggleFullscreen() {
    try {
        if (document.fullscreenElement) {
            await document.exitFullscreen();
        } else {
            await document.documentElement.requestFullscreen();
        }
    } catch {
        mapNote("网页全屏不可用，可按 F11 切换浏览器全屏。");
    }
}

$("fullscreen").addEventListener("click", toggleFullscreen);
document.addEventListener("fullscreenchange", () => {
    const active = Boolean(document.fullscreenElement);
    $("fullscreen").textContent = active ? "退出全屏" : "全屏";
    $("fullscreen").setAttribute("aria-pressed", String(active));
});
$("refresh").addEventListener("click", refresh);
$("trajectory").addEventListener("change", () => { selectRss(); loadOverlay(); });
$("rss").addEventListener("change", loadOverlay);
receiverSite.addEventListener("change", () => {
    try { localStorage.setItem(receiverSiteKey(), receiverSite.value); } catch {}
    updateAntennaDirections();
});
$("fit").addEventListener("click", fitTrack);
$("base-mode").addEventListener("change", (event) => {
    if (overlay?.track.length) grid.setBasemap(event.target.value);
});
$("interpolate").addEventListener("change", () => { updateInterpolation(); scheduleDraw(); });
$("opacity-setting").addEventListener("input", (event) => {
    $("opacity-value").value = event.target.value + "%";
    for (const panel of grid.activePanels) panel.image?.setOpacity(surfaceOpacity());
});
$("combined-view").addEventListener("change", () => {
    closePopups();
    configureChannels();
    updateInterpolation();
    scheduleDraw();
});
$("height-layer").addEventListener("change", (event) => showHeight(event.target.value));
$("reset-height").addEventListener("click", () => showHeight("all"));
$("previous-layer").addEventListener("click", () => stepHeight(-1));
$("next-layer").addEventListener("click", () => stepHeight(1));
$("auto-color").addEventListener("click", resetColors);
for (const id of heightControls) {
    $(id).addEventListener("input", () => showHeight("custom"));
}
for (const id of ["color-min", "color-max", "in-range"]) {
    $(id).addEventListener("input", () => { closePopups(); scheduleDraw(); });
}
document.addEventListener("keydown", (event) => {
    if (!overlay?.layers.length || (event.key !== "ArrowLeft" && event.key !== "ArrowRight")) return;
    if (event.defaultPrevented || event.altKey || event.ctrlKey || event.metaKey || event.shiftKey) return;
    if (event.target.closest?.("input, textarea, select, [contenteditable], .leaflet-container")) return;
    event.preventDefault();
    stepHeight(event.key === "ArrowLeft" ? -1 : 1);
});
refresh();
