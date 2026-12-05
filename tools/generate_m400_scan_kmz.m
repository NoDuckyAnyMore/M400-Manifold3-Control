function result = generate_m400_scan_kmz(cfg)
%GENERATE_M400_SCAN_KMZ 多高度层区域扫描 -> DJI WPML KMZ (DJI Pilot 2 导入).
%
% 用法：编辑下面「用户配置」，然后在 MATLAB 中运行：
%   addpath('D:\M400-Manifold3-Control\tools')
%   result = generate_m400_scan_kmz;
%
% 也可用 cfg 结构体覆盖默认值，便于自动化测试。
% result.routeDistanceM 为航点间三维总距离，estimatedFlightTimeS 按扫描速度粗估。
% 本程序只生成文件，不连接/控制飞机。首次必须填写 NaN/[] 参数。
% 经纬度输入顺序为 [纬度, 经度]；WPML 写出顺序为 经度,纬度。
% WPML: https://developer.dji.com/doc/cloud-api-tutorial/cn/api-reference/dji-wpml/

% =========================== 用户配置 ===========================
defaults.updateRegion = false;       % true 编辑后另存 MAT；false 选择已保存的 MAT
defaults.regionVertexCount = [];     % [] 使用已有顶点数，无区域时默认 4
defaults.regionSquareSideM = 256;    % 固定正方形的边长，米
defaults.regionLatLon = [];          % 可直接填 N×2 [纬度 经度]
defaults.regionFile = '';            % 可指定要读取的 MAT；留空按 updateRegion 打开编辑或选择文件
defaults.mapCenterLatLon = [22.60255, 113.99172]; % 编辑地图的初始中心；变更后从新中心选区
defaults.mapRadiusM = [];             % 地图初始显示半径，米；[] 沿用原来的自动取景
defaults.mapSpanDeg = [0.01, 0.01];  % 地图视野 [纬度跨度 经度跨度]
defaults.mapBasemap = 'satellite';   % 在线卫星底图；离线可改为 'none'

defaults.heightsM = [];              % 必填，如 [20 30 40]；相对起飞点高度，按给定顺序飞
defaults.scanSpacingM = NaN;         % 必填，平行扫描线间距，米
defaults.directionDeg = NaN;         % 必填，扫描线航向：0=南北，90=东西，顺时针自北
defaults.flightSpeedMps = NaN;       % 必填，航线速度，WPML 范围 1~15 m/s
defaults.rotationSpacingM = 0;       % 0=普通扫描；正数=每层沿路径定距停下旋转 360 度
defaults.waypointTurnMode = 'coordinateTurn'; % coordinateTurn | toPointAndStopWithDiscontinuityCurvature
defaults.turnDampingM = 2;           % 协调转弯截距上限，米
defaults.globalTransitionalSpeedMps = 10; % 飞往首航点等航线过渡速度，m/s；与扫描速度分开
defaults.takeoffSecurityHeightM = 40; % 安全起飞高度，相对起飞点，米
defaults.rthHeightM = 50;           % 返航高度，相对起飞点，米
defaults.edgeInsetM = 2;            % 区域边界内缩，米；不需内缩可设 0
defaults.finishAction = 'goHome';    % goHome | noAction | autoLand | gotoFirstWaypoint
defaults.rcLostAction = 'goBack';    % goBack | landing | hover；失控即退出任务
defaults.author = 'M400 Research';
defaults.payloadEnumValue = [];     % 无负载、无负载动作：不写 payloadInfo
defaults.payloadPositionIndex = 0;  % 仅在设置 payloadEnumValue 时使用
defaults.wpmlNamespace = 'http://www.dji.com/wpmz/1.0.6';
defaults.outputName = 'm400_multilayer_scan'; % 不覆盖同名文件，改名或移走旧文件再生成
defaults.outputDir = fullfile(fileparts(mfilename('fullpath')), 'waypoint_output');
defaults.showPreview = true;        % 显示二维地图叠加和三维航线
defaults.savePreviewImages = true;  % 将两张预览图保存为 PNG；showPreview=false 时不生成
defaults.showOsmBuildings = false;  % true 时叠加 OSM 建筑到三维航线
defaults.osmPaddingM = 50;
defaults.osmEndpoint = 'https://overpass.openstreetmap.fr/api/interpreter';
% ================================================================

if nargin < 1 || isempty(cfg)
    cfg = defaults;
else
    keys = fieldnames(defaults);
    for k = 1:numel(keys)
        if ~isfield(cfg, keys{k}), cfg.(keys{k}) = defaults.(keys{k}); end
    end
end

if cfg.updateRegion
    validateattributes(cfg.mapCenterLatLon,{'numeric'},{'real','finite','numel',2}, ...
        mfilename,'mapCenterLatLon');
    cfg.mapCenterLatLon = double(cfg.mapCenterLatLon(:).');
end

toolDir = fileparts(mfilename('fullpath'));
regionDir = fullfile(toolDir, 'scan_regions');
regionLatLon = cfg.regionLatLon;
regionShape = 'polygon';
regionFile = '';
if isempty(regionLatLon)
    regionFile = char(cfg.regionFile);
    if ~cfg.updateRegion && isempty(regionFile)
        browseDir = regionDir;
        if ~isfolder(browseDir), browseDir = toolDir; end
        [name,folder] = uigetfile(fullfile(browseDir,'*.mat'),'选择已保存的地图选区');
        if isequal(name,0)
            result = [];
            return;
        end
        regionFile = fullfile(folder,name);
    end
end
if ~isempty(regionFile)
    saved = load(regionFile,'-mat');
    if ~isfield(saved,'regionLatLon') || isempty(saved.regionLatLon)
        error('地图文件 %s 缺少有效的 regionLatLon。',regionFile);
    end
    regionLatLon = saved.regionLatLon;
    if isfield(saved,'regionShape'), regionShape = saved.regionShape; end
    previousCenter = defaults.mapCenterLatLon;
    if isfield(saved,'mapCenterLatLon'), previousCenter = saved.mapCenterLatLon; end
    if cfg.updateRegion && ~isequal(cfg.mapCenterLatLon, double(previousCenter(:).'))
        regionLatLon = [];
    end
end
if cfg.updateRegion
    [regionLatLon,regionShape] = edit_m400_scan_region(cfg,regionLatLon,regionShape, ...
        @validateRegion,@squareCorners);
    if isempty(regionLatLon)
        result = [];
        return;
    end
end

validateConfig(cfg, regionLatLon);
[polygonENU, geo] = llToENU(regionLatLon);
if cfg.edgeInsetM > 0
    insetShape = polybuffer(polyshape(polygonENU(:,1), polygonENU(:,2)), -cfg.edgeInsetM);
    if area(insetShape) <= 0 || numel(regions(insetShape)) ~= 1
        error('边界内缩后区域为空或分裂；请减小 edgeInsetM。');
    end
    [px, py] = boundary(insetShape);
    if any(~isfinite(px)) || any(~isfinite(py))
        error('当前仅支持无洞、单个闭合区域；请调整区域或内缩距离。');
    end
    polygonENU = [px(:), py(:)];
end
if max(vecnorm(polygonENU,2,2)) > 5000
    error('区域距中心超过 5 km；当前局部 WGS84 平面近似不适用。');
end

basePath = buildScanPath(polygonENU, cfg.scanSpacingM, cfg.directionDeg);
if size(basePath,1) < 2, error('无法在该区域生成至少两个航点。'); end
pathENU = zeros(0,2);
pathHeight = zeros(0,1);
layerIndex = zeros(0,1);
rotationFlags = false(0,1);
for layer = 1:numel(cfg.heightsM)
    layerPath = basePath;
    if mod(layer,2) == 0, layerPath = flipud(layerPath); end
    layerRotationFlags = false(size(layerPath,1),1);
    if cfg.rotationSpacingM > 0
        [layerPath,layerRotationFlags] = insertRotationStops(layerPath,cfg.rotationSpacingM);
    end
    pathENU = [pathENU; layerPath]; %#ok<AGROW>
    pathHeight = [pathHeight; repmat(cfg.heightsM(layer),size(layerPath,1),1)]; %#ok<AGROW>
    layerIndex = [layerIndex; repmat(layer,size(layerPath,1),1)]; %#ok<AGROW>
    rotationFlags = [rotationFlags; layerRotationFlags]; %#ok<AGROW>
end
if size(pathENU,1) > 65535, error('总航点数超过 WPML 的 65535 上限。'); end
if cfg.rotationSpacingM > 0 && ~any(rotationFlags)
    error('航线短于停转间距，未生成停转点；请减小 rotationSpacingM。');
end
turnDampingM = zeros(size(rotationFlags));
if strcmp(cfg.waypointTurnMode,'coordinateTurn')
    turnDampingM = coordinatedTurnDamping(pathENU,polygonENU,rotationFlags,cfg.turnDampingM);
end
segmentLengthsM = vecnorm(diff([pathENU pathHeight],1,1),2,2);
routeDistanceM = sum(segmentLengthsM);
estimatedFlightTimeS = routeDistanceM / cfg.flightSpeedMps;
pathLatLon = enuToLL(pathENU, geo);
rotationHeadingsDeg = zeros(size(rotationFlags));
for i = find(rotationFlags(:))'
    previous = i-1;
    while previous > 1 && norm(pathENU(i,:)-pathENU(previous,:)) < 1e-6
        previous = previous-1;
    end
    stepEN = pathENU(i,:) - pathENU(previous,:);
    if norm(stepEN) < 1e-6, error('停转点前缺少可确定航向的航段。'); end
    rotationHeadingsDeg(i) = atan2d(stepEN(1),stepEN(2));
end

if ~isfolder(cfg.outputDir), mkdir(cfg.outputDir); end
kmzPath = fullfile(cfg.outputDir, [cfg.outputName '.kmz']);
if isfile(kmzPath), error('目标 KMZ 已存在，避免覆盖：%s', kmzPath); end
previewPaths = struct('map2D','','route3D','');
if cfg.showPreview && cfg.savePreviewImages
    previewPaths.map2D = fullfile(cfg.outputDir,[cfg.outputName '_map2d.png']);
    previewPaths.route3D = fullfile(cfg.outputDir,[cfg.outputName '_route3d.png']);
    if isfile(previewPaths.map2D) || isfile(previewPaths.route3D)
        error('预览图片已存在；请修改 outputName 或移走旧图片。');
    end
end

if cfg.updateRegion
    if ~isfolder(regionDir), mkdir(regionDir); end
    suggestedName = ['scan_region_' char(datetime('now','Format','yyyyMMdd_HHmmss_SSS')) '.mat'];
    [name,folder] = uiputfile('*.mat','另存地图选区',fullfile(regionDir,suggestedName));
    if isequal(name,0)
        result = [];
        return;
    end
    regionFile = fullfile(folder,name);
end

stageRoot = tempname;
mkdir(fullfile(stageRoot, 'wpmz'));
stageCleanup = onCleanup(@() removeStage(stageRoot));
templatePath = fullfile(stageRoot, 'wpmz', 'template.kml');
waylinesPath = fullfile(stageRoot, 'wpmz', 'waylines.wpml');
writeWpml(templatePath, cfg, pathLatLon, pathHeight, turnDampingM, rotationFlags, rotationHeadingsDeg, false);
writeWpml(waylinesPath, cfg, pathLatLon, pathHeight, turnDampingM, rotationFlags, rotationHeadingsDeg, true);
zipPath = fullfile(stageRoot, [cfg.outputName '.zip']);
zip(zipPath, {'wpmz/template.kml','wpmz/waylines.wpml'}, stageRoot);
movefile(zipPath, kmzPath);
clear stageCleanup;
if cfg.updateRegion
    mapCenterLatLon = cfg.mapCenterLatLon;
    save(regionFile, 'regionLatLon', 'regionShape', 'mapCenterLatLon');
end
if ~isempty(regionFile), fprintf('地图选区：%s\n',regionFile); end
fprintf('已生成 %s：%d 个航点，%d 个高度层。先在 Pilot 2 导入预览，勿直接起飞。\n', ...
    kmzPath, size(pathLatLon,1), numel(cfg.heightsM));
fprintf('航线距离 %.1f m，按 %.3g m/s 估计飞行时间 %.1f s（%.2f min）。\n', ...
    routeDistanceM, cfg.flightSpeedMps, estimatedFlightTimeS, estimatedFlightTimeS/60);

if cfg.showPreview
    try
        [fig2D,fig3D] = previewRoute(regionLatLon, pathLatLon, pathENU, pathHeight, ...
            layerIndex, rotationFlags, geo, cfg);
        if cfg.savePreviewImages
            exportgraphics(fig2D,previewPaths.map2D,'Resolution',200);
            exportgraphics(fig3D,previewPaths.route3D,'Resolution',200);
        end
    catch err
        warning('M400:PreviewUnavailable','KMZ 已保存，预览生成失败：%s',err.message);
        if ~isfile(previewPaths.map2D), previewPaths.map2D = ''; end
        if ~isfile(previewPaths.route3D), previewPaths.route3D = ''; end
    end
end

result = struct('kmzPath',kmzPath,'waypointCount',size(pathLatLon,1), ...
    'routeDistanceM',routeDistanceM,'estimatedFlightTimeS',estimatedFlightTimeS, ...
    'layerCount',numel(cfg.heightsM),'regionLatLon',regionLatLon,'regionFile',regionFile, ...
    'waypointLatLon',pathLatLon,'waypointHeightM',pathHeight, ...
    'layerIndex',layerIndex,'rotationIndices',find(rotationFlags), ...
    'rotationLatLon',pathLatLon(rotationFlags,:),'rotationHeightM',pathHeight(rotationFlags), ...
    'previewPaths',previewPaths);
end

function validateConfig(c, ll)
validateRegion(ll);
if ~isnumeric(c.heightsM) || isempty(c.heightsM) || ...
        any(~isfinite(c.heightsM(:))) || any(c.heightsM(:) <= 0)
    error('请填写正数数组 heightsM（相对起飞点高度，米）。');
end
checkScalar(c.scanSpacingM,'scanSpacingM',0,Inf);
checkScalar(c.directionDeg,'directionDeg',0,360);
checkScalar(c.flightSpeedMps,'flightSpeedMps',1,15);
checkScalar(c.globalTransitionalSpeedMps,'globalTransitionalSpeedMps',1,15);
checkScalar(c.takeoffSecurityHeightM,'takeoffSecurityHeightM',1.2,1500);
checkScalar(c.rthHeightM,'rthHeightM',1.2,1500);
checkScalar(c.edgeInsetM,'edgeInsetM',0,Inf);
checkScalar(c.rotationSpacingM,'rotationSpacingM',0,Inf);
if ~ismember(c.waypointTurnMode,{'coordinateTurn','toPointAndStopWithDiscontinuityCurvature'})
    error('waypointTurnMode 必须为 coordinateTurn 或 toPointAndStopWithDiscontinuityCurvature。');
end
if strcmp(c.waypointTurnMode,'coordinateTurn')
    validateattributes(c.turnDampingM,{'numeric'},{'scalar','real','finite','positive'}, ...
        mfilename,'turnDampingM');
end
if ~ismember(c.finishAction,{'goHome','noAction','autoLand','gotoFirstWaypoint'})
    error('finishAction 不属于 WPML 允许值。');
end
if ~ismember(c.rcLostAction,{'goBack','landing','hover'})
    error('rcLostAction 不属于 WPML 允许值。');
end
if isempty(regexp(c.outputName,'^[A-Za-z0-9_-]+$','once'))
    error('outputName 只能由英文、数字、下划线和连字符组成。');
end
if ~isempty(c.payloadEnumValue)
    checkScalar(c.payloadEnumValue,'payloadEnumValue',1,65535);
    checkScalar(c.payloadPositionIndex,'payloadPositionIndex',0,7);
end
end

function validateRegion(ll)
if ~isnumeric(ll) || size(ll,2) ~= 2 || size(ll,1) < 3 || ...
        any(~isfinite(ll(:))) || any(abs(ll(:,1)) > 90) || any(abs(ll(:,2)) > 180)
    error('regionLatLon 必须为至少 3 行的 [纬度 经度] 有效数值矩阵。');
end
[xy,~] = llToENU(ll);
pg = polyshape(xy(:,1),xy(:,2));
if area(pg) < 1 || numel(regions(pg)) ~= 1
    error('区域无效、自交或面积小于 1 m^2；请重新选点。');
end
if size(pg.Vertices,1) ~= size(xy,1)
    error('区域可能自交/重复顶点；请给出简单闭合多边形。');
end
end

function checkScalar(value,name,lo,hi)
if ~isnumeric(value) || ~isscalar(value) || ~isfinite(value) || value<lo || value>hi
    error('%s 必须是 [%g,%g] 范围内的有限标量。',name,lo,hi);
end
end

function [en, geo] = llToENU(ll)
if size(ll,1)>3 && norm(ll(1,:)-ll(end,:))<1e-10, ll(end,:)=[]; end
geo.lat0 = mean(ll(:,1));
geo.lon0 = mean(ll(:,2));
a=6378137; e2=6.69437999014e-3; phi=deg2rad(geo.lat0);
geo.eastPerDeg = (pi/180)*a*cos(phi)/sqrt(1-e2*sin(phi)^2);
geo.northPerDeg = (pi/180)*a*(1-e2)/(1-e2*sin(phi)^2)^(3/2);
en = [(ll(:,2)-geo.lon0)*geo.eastPerDeg, ...
      (ll(:,1)-geo.lat0)*geo.northPerDeg];
end

function ll = enuToLL(en,geo)
ll = [geo.lat0+en(:,2)/geo.northPerDeg, ...
      geo.lon0+en(:,1)/geo.eastPerDeg];
end

function ll = squareCorners(center,sideM)
% 东北局部平面中的四角，按与航线相同的 WGS84 比例换算成经纬度。
[~,geo] = llToENU(center);
ll = enuToLL((sideM/2)*[-1 -1; -1 1; 1 1; 1 -1],geo);
if any(abs(ll(:,1)) >= 90 | abs(ll(:,2)) > 180), ll = []; end
end

function path = buildScanPath(poly, spacing, bearing)
theta=deg2rad(bearing);
u=[sin(theta),cos(theta)]; v=[cos(theta),-sin(theta)];
s=poly*u'; t=poly*v';
t0=min(t); t1=max(t);
levels=(t0+spacing/2):spacing:t1;
if isempty(levels), levels=(t0+t1)/2; end
path=zeros(0,2);
for row=1:numel(levels)
    tv=levels(row);
    cuts=[];
    for j=1:size(poly,1)
        k=mod(j,size(poly,1))+1;
        if (t(j)<=tv && t(k)>tv) || (t(k)<=tv && t(j)>tv)
            cuts(end+1)=s(j)+(tv-t(j))*(s(k)-s(j))/(t(k)-t(j)); %#ok<AGROW>
        end
    end
    cuts=sort(cuts);
    if mod(numel(cuts),2)~=0, error('扫描线与多边形交点数异常；请检查区域形状。'); end
    pairs=zeros(0,2);
    for j=1:2:numel(cuts)
        mid=(cuts(j)+cuts(j+1))/2;
        p=mid*u+tv*v;
        [inside,on]=inpolygon(p(1),p(2),poly(:,1),poly(:,2));
        if (inside||on) && cuts(j+1)-cuts(j)>0.05
            pairs(end+1,:)=[cuts(j),cuts(j+1)]; %#ok<AGROW>
        end
    end
    if mod(row,2)==0, pairs=flipud(pairs); end
    for j=1:size(pairs,1)
        if mod(row,2)==1, a=pairs(j,1); b=pairs(j,2);
        else, a=pairs(j,2); b=pairs(j,1); end
        first=a*u+tv*v; last=b*u+tv*v;
        if isempty(path)
            path=[first;last];
        else
            connector=insideConnector(path(end,:),first,poly);
            path=[path;connector(2:end,:);last]; %#ok<AGROW>
        end
    end
end
if isempty(path), error('扫描间距过大或区域过窄，未生成航线。'); end
end

function [expanded,stopFlags] = insertRotationStops(path,spacingM)
% 每层按累计水平航程插点；层间爬升不计入停转间距。
segmentM = vecnorm(diff(path),2,2);
totalM = sum(segmentM);
if floor(totalM/spacingM) > 65535
    error('停转间距过小，航点数将超过 WPML 上限。');
end
expanded = path(1,:);
stopFlags = false(1,1);
targetM = spacingM;
travelledM = 0;
for i = 1:numel(segmentM)
    nextM = travelledM + segmentM(i);
    while targetM < nextM-1e-6 && targetM < totalM-1e-6
        fraction = (targetM-travelledM)/segmentM(i);
        expanded(end+1,:) = path(i,:) + fraction*(path(i+1,:)-path(i,:)); %#ok<AGROW>
        stopFlags(end+1,1) = true; %#ok<AGROW>
        targetM = targetM + spacingM;
    end
    expanded(end+1,:) = path(i+1,:); %#ok<AGROW>
    stopFlags(end+1,1) = false; %#ok<AGROW>
    if abs(targetM-nextM) <= 1e-6 && targetM < totalM-1e-6
        stopFlags(end) = true;
        targetM = targetM + spacingM;
    end
    travelledM = nextM;
end
end

function damping = coordinatedTurnDamping(path,poly,stopFlags,maxDamping)
damping = zeros(size(stopFlags));
segmentM = vecnorm(diff(path,1,1),2,2);
for i = 2:size(path,1)-1
    if stopFlags(i), continue; end
    neighboringM = segmentM(i-1:i);
    % 相邻转弯合计最多占用一段的三分之二。层间垂直航段的水平长度为零。
    distance = floor(1e8*min(double(maxDamping),min(neighboringM)/3))/1e8;
    if distance <= 0, continue; end
    p = path(i,:);
    entry = p + (path(i-1,:)-p)*(distance/neighboringM(1));
    exit = p + (path(i+1,:)-p)*(distance/neighboringM(2));
    % 在凹角处保留到点停，避免切角连线穿出选定区域。
    if segmentInside(entry,exit,poly), damping(i) = distance; end
end
end

function route = insideConnector(p,q,poly)
if norm(p-q)<0.01, route=[p;q]; return; end
if segmentInside(p,q,poly), route=[p;q]; return; end
nodes=[p;q;poly];
n=size(nodes,1);
cost=inf(n); cost(1:n+1:end)=0;
for i=1:n
    for j=i+1:n
        if segmentInside(nodes(i,:),nodes(j,:),poly)
            cost(i,j)=norm(nodes(i,:)-nodes(j,:)); cost(j,i)=cost(i,j);
        end
    end
end
dist=inf(n,1); prev=zeros(n,1); used=false(n,1); dist(1)=0;
for iter=1:n
    remaining=dist; remaining(used)=inf;
    [best,i]=min(remaining);
    if ~isfinite(best) || i==2, break; end
    used(i)=true;
    for j=1:n
        alt=dist(i)+cost(i,j);
        if ~used(j) && alt<dist(j), dist(j)=alt; prev(j)=i; end
    end
end
if ~isfinite(dist(2)), error('凹区域内无法连接扫描段；请修改区域或边界内缩量。'); end
idx=2;
while idx(1)~=1, idx=[prev(idx(1)),idx]; end %#ok<AGROW>
route=nodes(idx,:);
end

function yes = segmentInside(p,q,poly)
r=q-p;
if norm(r)<1e-8
    [inside,on]=inpolygon(p(1),p(2),poly(:,1),poly(:,2));
    yes=inside||on; return;
end
params=[0,1];
for j=1:size(poly,1)
    a=poly(j,:); b=poly(mod(j,size(poly,1))+1,:);
    e=b-a; den=cross2(r,e);
    if abs(den)<1e-10
        if abs(cross2(a-p,r))<1e-8
            params=[params,dot(a-p,r)/dot(r,r),dot(b-p,r)/dot(r,r)]; %#ok<AGROW>
        end
    else
        z=cross2(a-p,e)/den; w=cross2(a-p,r)/den;
        if z>=-1e-9 && z<=1+1e-9 && w>=-1e-9 && w<=1+1e-9
            params(end+1)=z; %#ok<AGROW>
        end
    end
end
params=unique(max(0,min(1,params)));
yes=true;
for j=1:numel(params)-1
    z=(params(j)+params(j+1))/2;
    sample=p+z*r;
    [inside,on]=inpolygon(sample(1),sample(2),poly(:,1),poly(:,2));
    if ~(inside||on) && polygonBoundaryDistance(sample,poly)>1e-4
        yes=false; return;
    end
end
end

function distance = polygonBoundaryDistance(p,poly)
% ENU 米坐标上的浮点容差：仅把极贴近边界的点视为边界点。
distance=inf;
for j=1:size(poly,1)
    a=poly(j,:);
    edge=poly(mod(j,size(poly,1))+1,:)-a;
    edgeLength2=dot(edge,edge);
    if edgeLength2<eps, continue; end
    t=max(0,min(1,dot(p-a,edge)/edgeLength2));
    distance=min(distance,norm(p-(a+t*edge)));
end
end

function z = cross2(a,b)
z=a(1)*b(2)-a(2)*b(1);
end

function [fig2D,fig3D] = previewRoute(regionLL,routeLL,routeEN,heights,layers,rotationFlags,geo,cfg)
fig2D=figure('Name','M400 多高度层扫描航线（二维）','NumberTitle','off');
gx=geoaxes(fig2D,'Basemap','none');
hold(gx,'on');
geoplot(gx,[regionLL(:,1);regionLL(1,1)], ...
    [regionLL(:,2);regionLL(1,2)],'k-','LineWidth',1.5);
palette=lines(max(layers));
for k=1:max(layers)
    idx=find(layers==k);
    geoplot(gx,routeLL(idx,1),routeLL(idx,2),'-o', ...
        'Color',palette(k,:),'MarkerSize',3);
    if k==1
        % 高度层重叠在同一张地图上；仅画首层箭头，避免反向箭头相互盖住。
        [arrowEN,~]=directionArrows(routeEN,heights,idx(1:end-1));
        arrowLL=enuToLL(arrowEN,geo);
        geoplot(gx,arrowLL(:,1),arrowLL(:,2),'-', ...
            'Color',[1 0.85 0],'LineWidth',1.8);
    end
end
geoplot(gx,routeLL(1,1),routeLL(1,2),'go','MarkerFaceColor','g');
geoplot(gx,routeLL(end,1),routeLL(end,2),'rs','MarkerFaceColor','r');
if any(rotationFlags)
    geoplot(gx,routeLL(rotationFlags,1),routeLL(rotationFlags,2),'mp', ...
        'MarkerFaceColor','m','MarkerSize',8);
end
title(gx,'二维预览：黄箭头=首层方向；紫色星标=停转点');
set_m400_scan_basemap(gx,cfg.mapBasemap);
drawnow;
fig3D=figure('Name','M400 多高度层扫描航线（三维）','NumberTitle','off');
ax3D=axes(fig3D);
hold(ax3D,'on');
buildingNote='';
if cfg.showOsmBuildings
    buildingNote=plot_m400_osm_buildings(ax3D,regionLL,geo,cfg);
end
for k=1:max(layers)
    idx=find(layers==k);
    plot3(ax3D,routeEN(idx,1),routeEN(idx,2),heights(idx),'-o', ...
        'Color',palette(k,:),'MarkerSize',3, ...
        'DisplayName',sprintf('第 %d 层：%g m',k,heights(idx(1))));
    [arrowEN,arrowHeight]=directionArrows(routeEN,heights,idx(1:end-1));
    plot3(ax3D,arrowEN(:,1),arrowEN(:,2),arrowHeight,'-', ...
        'Color',[0.15 0.15 0.15],'LineWidth',1.5,'HandleVisibility','off');
    if k>1
        p=idx(1)-1;
        plot3(ax3D,routeEN([p idx(1)],1),routeEN([p idx(1)],2), ...
            heights([p idx(1)]),'k--','HandleVisibility','off');
        deltaH=heights(idx(1))-heights(p);
        if abs(deltaH)>0.1
            quiver3(ax3D,routeEN(p,1),routeEN(p,2),heights(p)+deltaH/2, ...
                0,0,sign(deltaH)*min(5,abs(deltaH)/3),0, ...
                'Color',[0.15 0.15 0.15],'LineWidth',1.5,'HandleVisibility','off');
        end
    end
end
plot3(ax3D,routeEN(1,1),routeEN(1,2),heights(1),'go', ...
    'MarkerFaceColor','g','DisplayName','起点');
plot3(ax3D,routeEN(end,1),routeEN(end,2),heights(end),'rs', ...
    'MarkerFaceColor','r','DisplayName','终点');
if any(rotationFlags)
    plot3(ax3D,routeEN(rotationFlags,1),routeEN(rotationFlags,2),heights(rotationFlags),'mp', ...
        'MarkerFaceColor','m','MarkerSize',9,'DisplayName','停转 360°');
end
grid(ax3D,'on'); axis(ax3D,'equal'); xlabel(ax3D,'东 / m'); ylabel(ax3D,'北 / m');
zlabel(ax3D,'相对起飞点高度 / m'); title(ax3D,'三维航点顺序：箭头=飞行方向');
if ~isempty(buildingNote), subtitle(ax3D,buildingNote); end
view(ax3D,35,25); legend(ax3D,'Location','northeastoutside');
end

function [arrowEN,arrowHeight] = directionArrows(routeEN,heights,segments)
% 每段中部画一个 ENU 箭头；过密时均匀抽样，避免预览图被箭头覆盖。
arrowEN=zeros(0,2);
arrowHeight=zeros(0,1);
if isempty(segments), return; end
segments=segments(round(linspace(1,numel(segments),min(numel(segments),40))));
for i=segments(:)'
    delta=routeEN(i+1,:)-routeEN(i,:);
    distance=norm(delta);
    if distance<2, continue; end
    unit=delta/distance;
    perpendicular=[-unit(2),unit(1)];
    arrowLength=min(5,distance*0.3);
    tip=routeEN(i,:)+delta*0.6;
    tail=tip-unit*arrowLength;
    wingBase=tip-unit*arrowLength*0.4;
    wingLeft=wingBase+perpendicular*arrowLength*0.25;
    wingRight=wingBase-perpendicular*arrowLength*0.25;
    arrowEN=[arrowEN;tail;tip;NaN NaN;wingLeft;tip;wingRight;NaN NaN]; %#ok<AGROW>
    arrowHeight=[arrowHeight;heights(i);heights(i);NaN; ...
        heights(i);heights(i);heights(i);NaN]; %#ok<AGROW>
end
end

function writeWpml(path,cfg,ll,h,turnDampingM,rotationFlags,rotationHeadingsDeg,executable)
fid=fopen(path,'w','n','UTF-8');
if fid<0, error('无法写入 XML：%s',path); end
guard=onCleanup(@() fclose(fid));
fprintf(fid,'<?xml version="1.0" encoding="UTF-8"?>\n');
fprintf(fid,'<kml xmlns="http://www.opengis.net/kml/2.2" xmlns:wpml="%s">\n', ...
    xmlEscape(cfg.wpmlNamespace));
fprintf(fid,'  <Document>\n');
if ~executable
    tag(fid,4,'author',xmlEscape(cfg.author));
    nowMs=sprintf('%.0f',posixtime(datetime('now','TimeZone','UTC'))*1000);
    tag(fid,4,'createTime',nowMs);
    tag(fid,4,'updateTime',nowMs);
end
fprintf(fid,'    <wpml:missionConfig>\n');
tag(fid,6,'flyToWaylineMode','safely');
tag(fid,6,'finishAction',cfg.finishAction);
tag(fid,6,'exitOnRCLost','executeLostAction');
tag(fid,6,'executeRCLostAction',cfg.rcLostAction);
tag(fid,6,'takeOffSecurityHeight',num(cfg.takeoffSecurityHeightM));
tag(fid,6,'globalTransitionalSpeed',num(cfg.globalTransitionalSpeedMps));
tag(fid,6,'globalRTHHeight',num(cfg.rthHeightM));
fprintf(fid,'      <wpml:droneInfo>\n');
tag(fid,8,'droneEnumValue','103'); % DJI 官方机型表：Matrice 400 = 103/0
tag(fid,8,'droneSubEnumValue','0');
fprintf(fid,'      </wpml:droneInfo>\n');
if ~isempty(cfg.payloadEnumValue)
    fprintf(fid,'      <wpml:payloadInfo>\n');
    tag(fid,8,'payloadEnumValue',num(cfg.payloadEnumValue));
    tag(fid,8,'payloadPositionIndex',num(cfg.payloadPositionIndex));
    fprintf(fid,'      </wpml:payloadInfo>\n');
end
fprintf(fid,'    </wpml:missionConfig>\n');
fprintf(fid,'    <Folder>\n');
coordinateTurns = strcmp(cfg.waypointTurnMode,'coordinateTurn');
if executable
    tag(fid,6,'templateId','0');
    tag(fid,6,'executeHeightMode','relativeToStartPoint');
    tag(fid,6,'waylineId','0');
    tag(fid,6,'autoFlightSpeed',num(cfg.flightSpeedMps));
else
    tag(fid,6,'templateType','waypoint');
    tag(fid,6,'templateId','0');
    fprintf(fid,'      <wpml:waylineCoordinateSysParam>\n');
    tag(fid,8,'coordinateMode','WGS84');
    tag(fid,8,'heightMode','relativeToStartPoint');
    tag(fid,8,'positioningType','GPS');
    fprintf(fid,'      </wpml:waylineCoordinateSysParam>\n');
    tag(fid,6,'autoFlightSpeed',num(cfg.flightSpeedMps));
    tag(fid,6,'globalHeight',num(h(1)));
    tag(fid,6,'gimbalPitchMode','manual');
    fprintf(fid,'      <wpml:globalWaypointHeadingParam>\n');
    writeHeading(fid,8);
    fprintf(fid,'      </wpml:globalWaypointHeadingParam>\n');
    tag(fid,6,'globalWaypointTurnMode',cfg.waypointTurnMode);
    tag(fid,6,'globalUseStraightLine','1');
end
for i=1:size(ll,1)
    fprintf(fid,'      <Placemark>\n');
    fprintf(fid,'        <Point><coordinates>%.10f,%.10f</coordinates></Point>\n',ll(i,2),ll(i,1));
    tag(fid,8,'index',sprintf('%d',i-1));
    if executable
        tag(fid,8,'executeHeight',num(h(i)));
        tag(fid,8,'waypointSpeed',num(cfg.flightSpeedMps));
        fprintf(fid,'        <wpml:waypointHeadingParam>\n');
        writeHeading(fid,10);
        fprintf(fid,'        </wpml:waypointHeadingParam>\n');
    else
        % 官方 WPML：相对起飞点模式下 ellipsoidHeight 与 height 数值相同。
        tag(fid,8,'ellipsoidHeight',num(h(i)));
        tag(fid,8,'height',num(h(i)));
        tag(fid,8,'useGlobalHeight','0');
        tag(fid,8,'useGlobalSpeed','1');
        tag(fid,8,'useGlobalHeadingParam','1');
        tag(fid,8,'useGlobalTurnParam',sprintf('%d',~coordinateTurns));
    end
    if executable || coordinateTurns
        turnMode = 'toPointAndStopWithDiscontinuityCurvature';
        if turnDampingM(i) > 0, turnMode = 'coordinateTurn'; end
        fprintf(fid,'        <wpml:waypointTurnParam>\n');
        tag(fid,10,'waypointTurnMode',turnMode);
        tag(fid,10,'waypointTurnDampingDist',num(turnDampingM(i)));
        fprintf(fid,'        </wpml:waypointTurnParam>\n');
    end
    tag(fid,8,'useStraightLine','1');
    if rotationFlags(i)
        writeSpinActionGroup(fid,i-1,rotationHeadingsDeg(i));
    end
    fprintf(fid,'      </Placemark>\n');
end
fprintf(fid,'    </Folder>\n  </Document>\n</kml>\n');
clear guard;
end

function writeSpinActionGroup(fid,waypointIndex,headingDeg)
% rotateYaw 接收绝对航向 [-180,180]，不能直接写相对 +360。
% 四个连续的 90 度目标角组成一圈；从入段航向开始，最终回到入段航向。
fprintf(fid,'        <wpml:actionGroup>\n');
tag(fid,10,'actionGroupId',sprintf('%d',waypointIndex));
tag(fid,10,'actionGroupStartIndex',sprintf('%d',waypointIndex));
tag(fid,10,'actionGroupEndIndex',sprintf('%d',waypointIndex));
tag(fid,10,'actionGroupMode','sequence');
fprintf(fid,'          <wpml:actionTrigger>\n');
tag(fid,12,'actionTriggerType','reachPoint');
fprintf(fid,'          </wpml:actionTrigger>\n');
for k=1:4
    fprintf(fid,'          <wpml:action>\n');
    tag(fid,12,'actionId',sprintf('%d',k-1));
    tag(fid,12,'actionActuatorFunc','rotateYaw');
    fprintf(fid,'            <wpml:actionActuatorFuncParam>\n');
    targetDeg = mod(headingDeg+90*k+180,360)-180;
    tag(fid,14,'aircraftHeading',num(targetDeg));
    fprintf(fid,'            </wpml:actionActuatorFuncParam>\n');
    fprintf(fid,'          </wpml:action>\n');
end
fprintf(fid,'        </wpml:actionGroup>\n');
end

function writeHeading(fid,indent)
tag(fid,indent,'waypointHeadingMode','followWayline');
tag(fid,indent,'waypointHeadingAngle','0');
tag(fid,indent,'waypointPoiPoint','0.000000,0.000000,0.000000');
end

function tag(fid,indent,name,value)
fprintf(fid,'%s<wpml:%s>%s</wpml:%s>\n',repmat(' ',1,indent),name,value,name);
end

function value = num(x)
value=sprintf('%.8f',x);
end

function out = xmlEscape(value)
out=char(value);
out=strrep(out,'&','&amp;');
out=strrep(out,'<','&lt;');
out=strrep(out,'>','&gt;');
out=strrep(out,'"','&quot;');
out=strrep(out,'''','&apos;');
end

function removeStage(path)
% tempname 生成的专属临时目录，确认在系统 tempdir 下后才清理。
if startsWith(path,tempdir) && isfolder(path)
    rmdir(path,'s');
end
end
