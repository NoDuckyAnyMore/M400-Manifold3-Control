function note = plot_m400_osm_buildings(ax, regionLL, geo, cfg)
% 将 OSM 建筑轮廓沿高度挤出，地面以相对起飞点 0 m 示意。
validateattributes(cfg.osmPaddingM, {'numeric'}, {'scalar','real','finite','nonnegative'});
pad = cfg.osmPaddingM ./ [geo.northPerDeg geo.eastPerDeg];
sw = max(min(regionLL,[],1)-pad,[-90 -180]);
ne = min(max(regionLL,[],1)+pad,[90 180]);
bbox = sprintf('%.8f,%.8f,%.8f,%.8f',sw,ne);
query = sprintf(['[out:json][timeout:12];(way["building"]["building"!="no"](%s);' ...
    'relation["type"="multipolygon"]["building"]["building"!="no"](%s););out geom;'],bbox,bbox);
try
    opts = weboptions('Timeout',18,'ContentType','json', ...
        'UserAgent','M400-Manifold3-Control/1.4 (OSM building preview)');
    data = webread(cfg.osmEndpoint,'data',query,opts);
    if ~isstruct(data) || ~isfield(data,'elements') || isfield(data,'remark')
        error('Overpass 未返回完整的建筑数据。');
    end
catch err
    warning('M400:OsmBuildingsUnavailable','无法获取 OSM 建筑：%s',err.message);
    note = 'OSM 建筑获取失败';
    return;
end

elements = data.elements;
if ~iscell(elements), elements = num2cell(elements); end
memberIds = [];
count = 0;
estimated = 0;
for k = 1:numel(elements)
    element = elements{k};
    if strcmp(element.type,'relation') && isfield(element,'members')
        [outer,inner,ids] = relationRings(element.members,geo);
        if isempty(outer), continue; end
        shape = subtract(ringsShape(outer),ringsShape(inner));
        if area(shape) <= 0, continue; end
        estimated = estimated + drawBuilding(ax,shape,element.tags);
        count = count + 1;
        memberIds = [memberIds ids]; %#ok<AGROW>
    end
end
for k = 1:numel(elements)
    element = elements{k};
    if ~strcmp(element.type,'way') || ~isfield(element,'geometry') || ismember(element.id,memberIds)
        continue;
    end
    xy = geometryEN(element.geometry,geo);
    if size(xy,1) < 4 || ~isequal(xy(1,:),xy(end,:)), continue; end
    shape = ringsShape({xy});
    if area(shape) <= 0, continue; end
    estimated = estimated + drawBuilding(ax,shape,element.tags);
    count = count + 1;
end
if count == 0
    note = '© OpenStreetMap contributors | 查询范围内无可绘制建筑';
else
    note = sprintf(['© OpenStreetMap contributors | 建筑 %d 栋（估高 %d 栋）' ...
        ' | 地面统一按相对起飞点 0 m 示意'],count,estimated);
end
end

function [outer,inner,ids] = relationRings(members,geo)
if ~iscell(members), members = num2cell(members); end
outerWays = {};
innerWays = {};
ids = [];
for k = 1:numel(members)
    member = members{k};
    if ~strcmp(member.type,'way') || ~isfield(member,'geometry'), continue; end
    xy = geometryEN(member.geometry,geo);
    if size(xy,1) < 2, continue; end
    switch member.role
        case {'outer',''}
            outerWays{end+1} = xy; %#ok<AGROW>
        case 'inner'
            innerWays{end+1} = xy; %#ok<AGROW>
        otherwise
            continue;
    end
    ids(end+1) = member.ref; %#ok<AGROW>
end
outer = joinRings(outerWays);
inner = joinRings(innerWays);
end

function rings = joinRings(ways)
rings = {};
while ~isempty(ways)
    ring = ways{end};
    ways(end) = [];
    while ~isequal(ring(1,:),ring(end,:))
        next = find(cellfun(@(xy) isequal(xy(1,:),ring(end,:)) || ...
            isequal(xy(end,:),ring(end,:)),ways),1);
        if isempty(next), break; end
        xy = ways{next};
        ways(next) = [];
        if ~isequal(xy(1,:),ring(end,:)), xy = flipud(xy); end
        ring = [ring;xy(2:end,:)]; %#ok<AGROW>
    end
    if size(ring,1) >= 4 && isequal(ring(1,:),ring(end,:))
        rings{end+1} = ring; %#ok<AGROW>
    end
end
end

function shape = ringsShape(rings)
shape = polyshape;
for k = 1:numel(rings)
    xy = rings{k};
    shape = union(shape,polyshape(xy(:,1),xy(:,2),'Simplify',true,'KeepCollinearPoints',false));
end
end

function xy = geometryEN(geometry,geo)
xy = zeros(0,2);
if isempty(geometry) || ~isstruct(geometry) || ~all(isfield(geometry,{'lat','lon'}))
    return;
end
xy = [([geometry.lon]'-geo.lon0)*geo.eastPerDeg, ...
      ([geometry.lat]'-geo.lat0)*geo.northPerDeg];
if any(~isfinite(xy(:))), xy = zeros(0,2); end
end

function estimated = drawBuilding(ax,shape,tags)
height = readTag(tags,'height','length');
estimated = ~isfinite(height) || height <= 0;
if estimated
    levels = readTag(tags,matlab.lang.makeValidName('building:levels'),'levels');
    if isfinite(levels) && levels > 0
        height = 3*levels;
    else
        height = 10;
    end
end
base = readTag(tags,'min_height','length');
if ~isfinite(base) || base >= height, base = 0; end

roof = triangulation(shape);
n = size(roof.Points,1);
patch(ax,'Faces',roof.ConnectivityList,'Vertices',[roof.Points repmat(height,n,1)], ...
    'FaceColor',[0.68 0.73 0.78],'EdgeColor','none','HandleVisibility','off');
[x,y] = boundary(shape);
starts = find(isfinite(x(1:end-1)) & isfinite(x(2:end)));
patch(ax,[x(starts) x(starts+1) x(starts+1) x(starts)]', ...
    [y(starts) y(starts+1) y(starts+1) y(starts)]', ...
    repmat([base;base;height;height],1,numel(starts)),[0.49 0.56 0.63], ...
    'EdgeColor',[0.38 0.44 0.50],'EdgeAlpha',0.3,'HandleVisibility','off');
end

function value = readTag(tags,key,kind)
value = NaN;
if ~isfield(tags,key), return; end
raw = strtrim(char(tags.(key)));
if strcmp(kind,'levels')
    value = str2double(raw);
    return;
end
token = regexp(raw,'^([+-]?\d+(?:\.\d+)?)\s*(m|ft|feet)?$','tokens','once','ignorecase');
if isempty(token), return; end
value = str2double(token{1});
if numel(token) == 2 && any(strcmpi(token{2},{'ft','feet'})), value = 0.3048*value; end
end
