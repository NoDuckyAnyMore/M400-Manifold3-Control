"use strict";

const BASEMAPS = {
    standard: {
        url: "https://tile.openstreetmap.org/{z}/{x}/{y}.png",
        attribution: '<a href="https://www.openstreetmap.org/copyright">© OpenStreetMap contributors</a>',
    },
    gaode: {
        url: "https://webrd0{s}.is.autonavi.com/appmaptile?style=7&x={x}&y={y}&z={z}&lang=zh_cn&size=1&scale=1",
        subdomains: "1234", gcj: true,
        attribution: '<a href="https://www.amap.com/">© 高德地图</a>',
    },
    tencent: {
        url: "https://rt{s}.map.gtimg.com/tile?z={z}&x={x}&y={y}&type=vector&styleid=0",
        subdomains: "0123", gcj: true, tms: true,
        attribution: '<a href="https://map.qq.com/">© 腾讯地图</a>',
    },
};

function wgsToGcj([lat, lon]) {
    if (lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271) return [lat, lon];
    const x = lon - 105;
    const y = lat - 35;
    const pi = Math.PI;
    const common = (20 * Math.sin(6 * x * pi) + 20 * Math.sin(2 * x * pi)) * 2 / 3;
    const dLat = -100 + 2 * x + 3 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * Math.sqrt(Math.abs(x))
        + common + (20 * Math.sin(y * pi) + 40 * Math.sin(y * pi / 3)) * 2 / 3
        + (160 * Math.sin(y * pi / 12) + 320 * Math.sin(y * pi / 30)) * 2 / 3;
    const dLon = 300 + x + 2 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * Math.sqrt(Math.abs(x))
        + common + (20 * Math.sin(x * pi) + 40 * Math.sin(x * pi / 3)) * 2 / 3
        + (150 * Math.sin(x * pi / 12) + 300 * Math.sin(x * pi / 30)) * 2 / 3;
    const rad = lat * pi / 180;
    const a = 6378245;
    const e = 0.006693421622965943;
    const magic = 1 - e * Math.sin(rad) ** 2;
    const scale = Math.sqrt(magic);
    return [lat + dLat * 180 * magic * scale / (a * (1 - e) * pi),
        lon + dLon * 180 * scale / (a * Math.cos(rad) * pi)];
}

function gcjToWgs([lat, lon]) {
    let point = [lat, lon];
    for (let i = 0; i < 3; i++) {
        const shifted = wgsToGcj(point);
        point = [point[0] + lat - shifted[0], point[1] + lon - shifted[1]];
    }
    return point;
}

function syncMapViews(maps, source, settled = true) {
    const center = source.getCenter();
    const zoom = source.getZoom();
    for (const map of maps) {
        if (map === source) continue;
        if (map.getZoom() !== zoom) {
            map.setView(center, zoom, {animate: false, reset: true});
            continue;
        }
        const current = map.getCenter();
        if (current.equals(center, 1e-12)) continue;
        if (settled) {
            map.setView(center, zoom, {animate: false, reset: true});
        } else {
            const offset = map.project(center, zoom).subtract(map.project(current, zoom)).round();
            if (offset.x || offset.y) map.panBy(offset, {animate: false, noMoveStart: true});
        }
    }
}

function drawAxis(ctx, x, y, angle, length, color, both) {
    const dx = Math.sin(angle);
    const dy = -Math.cos(angle);
    function head(direction) {
        const endX = x + direction * dx * length;
        const endY = y + direction * dy * length;
        const tailX = endX - direction * dx * 5;
        const tailY = endY - direction * dy * 5;
        ctx.moveTo(tailX - dy * 3, tailY + dx * 3);
        ctx.lineTo(endX, endY);
        ctx.lineTo(tailX + dy * 3, tailY - dx * 3);
    }
    ctx.beginPath();
    const start = both ? 1 : 0.55;
    ctx.moveTo(x - start * dx * length, y - start * dy * length);
    ctx.lineTo(x + dx * length, y + dy * length);
    head(1);
    if (both) head(-1);
    ctx.strokeStyle = color;
    ctx.lineWidth = 2;
    ctx.lineJoin = "round";
    ctx.lineCap = "round";
    ctx.stroke();
}

function drawAntennaDirections(panel, rx, routeAxis, tx) {
    const ctx = panel.compass.getContext("2d");
    ctx.clearRect(0, 0, panel.compass.width, panel.compass.height);
    drawAxis(ctx, 16, 15, rx.angle, 10, "#25614e", false);
    let description = "绿 RF" + panel.rx + " 朝" + rx.label;
    if (tx && routeAxis !== null) {
        drawAxis(ctx, 48, 15, routeAxis + (tx.across ? Math.PI / 2 : 0), 11, "#c05f22", true);
    } else if (tx) {
        ctx.fillStyle = "#b9a28d";
        ctx.fillRect(45, 14, 6, 2);
    }
    if (tx) {
        description += " · 橙 " + tx.name + (tx.across ? " 垂直于航线" : " 平行于航线") +
            (routeAxis === null ? " · 暂无明确的航线主方向" : "");
    }
    panel.compass.title = description;
    panel.compass.setAttribute("aria-label", description);
}

class MapGrid {
    constructor(grid, onViewChange, onBasemapState, onPointClick) {
        this.grid = grid;
        this.onViewChange = onViewChange;
        this.onBasemapState = onBasemapState;
        this.ready = false;
        this.combined = false;
        this.locked = false;
        this.mode = "standard";
        this.panels = Array.from(grid.querySelectorAll(".map-panel"), (element) => {
            const map = L.map(element.querySelector(".panel-map"), {
                zoomControl: false, zoomAnimation: false, maxZoom: 22, trackResize: false,
                inertia: false,
            });
            L.control.zoom({position: "bottomright"}).addTo(map);
            map.createPane("rssSurface").style.zIndex = "350";
            const panel = {
                element, map,
                rx: Number(element.dataset.rx),
                tx: Number(element.dataset.tx),
                heading: element.querySelector("h3"),
                compass: element.querySelector("canvas"),
                caption: element.querySelector(".panel-orientation"),
                badge: element.querySelector(".panel-badge"),
                channel: -1,
                screenPoints: [],
            };
            map.on("move zoom", () => this.queueView(map, false));
            map.on("moveend zoomend", () => this.queueView(map, true));
            map.on("click", (event) => onPointClick(panel, event));
            return panel;
        });
        this.rxPanels = this.panels.filter((panel) => panel.tx === 0);
        this.first = this.panels[0].map;
        L.control.scale({imperial: false}).addTo(this.first);
        this.resize();
        new ResizeObserver(() => this.resize()).observe(grid);
    }

    get activePanels() {
        return this.combined ? this.rxPanels : this.panels;
    }

    toDisplay(point) {
        const coordinates = Array.isArray(point) ? point : [point.lat, point.lng];
        return BASEMAPS[this.mode]?.gcj ? wgsToGcj(coordinates) : coordinates;
    }

    toWorld(point) {
        const coordinates = [point.lat, point.lng];
        return BASEMAPS[this.mode]?.gcj ? gcjToWgs(coordinates) : coordinates;
    }

    queueView(source, settled) {
        if (!this.ready || this.locked) return;
        this.settled = settled || (this.source === source && this.settled);
        this.source = source;
        if (this.viewFrame !== undefined) return;
        this.viewFrame = requestAnimationFrame(() => {
            this.viewFrame = undefined;
            const settled = this.settled;
            this.settled = false;
            this.locked = true;
            syncMapViews(this.activePanels.map((panel) => panel.map), this.source, settled);
            this.locked = false;
            if (settled) this.onViewChange();
        });
    }

    resize() {
        const gap = 6;
        const width = Math.floor((this.grid.clientWidth - gap) / 2);
        const height = this.combined ? this.grid.clientHeight : Math.floor((this.grid.clientHeight - gap) / 2);
        if (width <= 0 || height <= 0 || (width === this.width && height === this.height)) return;
        this.width = width;
        this.height = height;
        this.grid.style.setProperty("--panel-width", width + "px");
        this.grid.style.setProperty("--panel-height", height + "px");
        if (this.ready) this.resetView(this.first.getCenter(), this.first.getZoom());
    }

    cancelQueuedView() {
        if (this.viewFrame !== undefined) {
            cancelAnimationFrame(this.viewFrame);
            this.viewFrame = undefined;
        }
        this.settled = false;
    }

    resetView(center, zoom) {
        this.cancelQueuedView();
        this.locked = true;
        for (const {map} of this.activePanels) {
            map.invalidateSize({pan: false});
            map.setView(center, zoom, {animate: false, reset: true});
        }
        this.locked = false;
        this.onViewChange();
    }

    fit(bounds) {
        this.resize();
        this.cancelQueuedView();
        this.locked = true;
        const corners = [bounds.getSouthWest(), bounds.getNorthEast()].map((point) => this.toDisplay(point));
        this.first.fitBounds(corners, {maxZoom: 20, padding: [26, 26], animate: false});
        syncMapViews(this.activePanels.map((panel) => panel.map), this.first);
        this.locked = false;
        if (!this.ready) {
            for (const panel of this.panels) {
                panel.canvas = L.DomUtil.create("canvas", "flight-canvas leaflet-zoom-hide", panel.map.getPanes().overlayPane);
            }
            this.ready = true;
        }
        this.addBasemap();
        this.onViewChange();
    }

    setCombined(combined) {
        if (this.combined === combined) return;
        this.combined = combined;
        this.clearBasemap();
        this.grid.classList.toggle("combined", combined);
        for (const panel of this.panels) panel.element.hidden = combined && panel.tx !== 0;
        this.resize();
        this.addBasemap();
        this.onViewChange();
    }

    setBasemap(mode) {
        if (mode !== this.mode) {
            const center = this.ready ? this.toWorld(this.first.getCenter()) : null;
            this.clearBasemap();
            this.mode = mode;
            if (center) this.resetView(this.toDisplay(center), this.first.getZoom());
        }
        this.addBasemap();
    }

    addBasemap() {
        const source = BASEMAPS[this.mode];
        if (!this.ready || !source) return;
        for (const panel of this.activePanels) {
            if (panel.base) continue;
            const {url, attribution, tms, subdomains} = source;
            const layer = L.tileLayer(url, {
                maxNativeZoom: 19, maxZoom: 22, attribution,
                tms: Boolean(tms), subdomains: subdomains || "abc", updateWhenIdle: true,
            });
            layer.on("tileerror", () => {
                if (panel.base === layer) this.onBasemapState("底图加载失败，可切换供应商或关闭底图。");
            });
            layer.on("tileload", () => {
                if (panel.base === layer) this.onBasemapState("");
            });
            panel.base = layer;
            layer.addTo(panel.map);
        }
    }

    clearBasemap() {
        for (const panel of this.panels) {
            panel.base?.remove();
            panel.base = null;
        }
        this.onBasemapState("");
    }
}
