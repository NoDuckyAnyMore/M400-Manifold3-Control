function [region,shape] = edit_m400_scan_region(cfg, points, shape, validateRegion, squareCorners)
% 编辑自由多边形或平移固定边长的正方形，确认时返回 [纬度 经度]。
if isempty(points)
    points = zeros(0,2);
else
    validateattributes(points,{'numeric'},{'real','finite','ncols',2});
    points = double(points);
    if size(points,1)>3 && norm(points(1,:)-points(end,:)) < 1e-10
        points(end,:) = [];
    end
end
targetCount = cfg.regionVertexCount;
if isempty(targetCount)
    targetCount = size(points,1);
    if targetCount < 3, targetCount = 4; end
end
validateattributes(targetCount,{'numeric'},{'scalar','real','finite','integer','>=',3}, ...
    mfilename,'regionVertexCount');
sideM = cfg.regionSquareSideM;
validateattributes(sideM,{'numeric'},{'scalar','real','finite','positive'}, ...
    mfilename,'regionSquareSideM');
sideM = double(sideM);
points = points(1:min(targetCount,size(points,1)),:);

region = [];
dragIndex = [];
squareDrag = [];
square = zeros(0,2);
squareCenter = [];
clickStart = [];
center = cfg.mapCenterLatLon;
span = cfg.mapSpanDeg;
if ~isempty(points)
    center = (max(points,[],1)+min(points,[],1))/2;
    span = max(1.6*(max(points,[],1)-min(points,[],1)),[.0008 .0008]);
end
startInSquareMode = strcmp(shape,'square');
if startInSquareMode || isempty(points)
    square = squareCorners(center,sideM);
    if ~isempty(square)
        squareCenter = center;
        span = max(span,1.6*(max(square,[],1)-min(square,[],1)));
    end
end
if ~isempty(cfg.mapRadiusM)
    validateattributes(cfg.mapRadiusM,{'numeric'},{'scalar','real','finite','positive'}, ...
        mfilename,'mapRadiusM');
    viewCorners = squareCorners(center,2*double(cfg.mapRadiusM));
    if isempty(viewCorners)
        error('当前地图中心和 mapRadiusM 超出经纬度范围，请减小显示半径。');
    end
    span = max(viewCorners,[],1)-min(viewCorners,[],1);
end

fig = figure('Name','M400 扫描区域编辑','NumberTitle','off','MenuBar','none', ...
    'ToolBar','none','Units','pixels','Position',[100 100 900 650],'Visible','off');
movegui(fig,'center');
gx = geoaxes(fig,'Units','normalized','Position',[.09 .16 .85 .75], ...
    'Basemap','none','PickableParts','all','ButtonDownFcn',@startMapClick);
gx.Interactions = [panInteraction zoomInteraction];
geolimits(gx,center(1)+[-1 1]*span(1)/2,center(2)+[-1 1]*span(2)/2);
hold(gx,'on');
outline = geoplot(gx,NaN,NaN,'-','Color',[1 .56 .12],'LineWidth',2, ...
    'PickableParts','none');
squareHandle = geoplot(gx,NaN,NaN,'+','Color',[1 .56 .12],'LineWidth',2, ...
    'MarkerSize',12,'Visible','off','ButtonDownFcn',@startMapClick);
markers = gobjects(0,1);

status = uicontrol(fig,'Style','text','Units','normalized', ...
    'Position',[.04 .925 .92 .05],'FontSize',11,'BackgroundColor',fig.Color);
shapeMenu = uicontrol(fig,'Style','popupmenu','String',{'自由多边形','固定正方形'}, ...
    'Value',1+startInSquareMode,'Units','normalized','Position',[.04 .045 .20 .05], ...
    'FontSize',10,'Callback',@changeShape);
countLabel = uicontrol(fig,'Style','text','String','顶点数','Units','normalized', ...
    'Position',[.25 .043 .08 .043],'FontSize',10,'BackgroundColor',fig.Color);
countEdit = uicontrol(fig,'Style','edit','String',num2str(targetCount), ...
    'Units','normalized','Position',[.33 .045 .07 .05],'FontSize',10,'Callback',@setCount);
resetButton = uicontrol(fig,'Style','pushbutton','String','清空重画','Units','normalized', ...
    'Position',[.42 .04 .15 .06],'FontSize',10,'Callback',@resetRegion);
mapButton = uicontrol(fig,'Style','togglebutton','String','显示底图', ...
    'Units','normalized','Position',[.59 .04 .13 .06],'FontSize',10,'Callback',@changeBasemap);
if strcmpi(cfg.mapBasemap,'none'), mapButton.Enable = 'off'; end
uicontrol(fig,'Style','pushbutton','String','取消','Units','normalized', ...
    'Position',[.74 .04 .08 .06],'FontSize',10,'Callback',@(~,~) delete(fig));
apply = uicontrol(fig,'Style','pushbutton','String','确认并生成','Units','normalized', ...
    'Position',[.84 .04 .13 .06],'FontSize',10,'Callback',@confirm);
fig.WindowButtonMotionFcn = @movePointer;
fig.WindowButtonUpFcn = @finishPointer;
changeShape();
fig.Visible = 'on';
drawnow;
if ~isgraphics(fig), return; end
if ~strcmpi(cfg.mapBasemap,'none')
    mapButton.Value = 1;
    changeBasemap(mapButton,[]);
end
uiwait(fig);
if isgraphics(fig), delete(fig); end

    function changeBasemap(button,~)
        if button.Value
            set_m400_scan_basemap(gx,cfg.mapBasemap);
        else
            geobasemap(gx,'none');
        end
        if strcmp(geobasemap(gx),'none')
            button.Value = 0;
            button.String = '显示底图';
        else
            button.String = '隐藏底图';
        end
    end

    function setCount(~,~)
        newCount = str2double(countEdit.String);
        if ~isfinite(newCount) || newCount < 3 || newCount ~= fix(newCount)
            countEdit.String = num2str(targetCount);
            status.String = '顶点数须为大于或等于 3 的整数。';
            return;
        end
        targetCount = newCount;
        points = points(1:min(targetCount,size(points,1)),:);
        refreshPoints();
    end

    function changeShape(~,~)
        if shapeMenu.Value == 2
            countLabel.Visible = 'off';
            countEdit.Visible = 'off';
            resetButton.String = '移到视野中心';
            delete(markers);
            markers = gobjects(0,1);
            if isempty(squareCenter), centerSquareInView(); end
        else
            countLabel.Visible = 'on';
            countEdit.Visible = 'on';
            resetButton.String = '清空重画';
        end
        refreshPoints();
    end

    function resetRegion(~,~)
        if shapeMenu.Value == 2
            centerSquareInView();
        else
            points = zeros(0,2);
        end
        refreshPoints();
    end

    function centerSquareInView()
        [latLimits,lonLimits] = geolimits(gx);
        viewCenter = [mean(latLimits),mean(lonLimits)];
        if ~setSquareCenter(viewCenter), return; end
        viewSpan = [diff(latLimits),diff(lonLimits)];
        squareSpan = 1.4*(max(square,[],1)-min(square,[],1));
        if any(viewSpan < squareSpan)
            viewSpan = max(viewSpan,squareSpan);
            geolimits(gx,viewCenter(1)+[-1 1]*viewSpan(1)/2, ...
                viewCenter(2)+[-1 1]*viewSpan(2)/2);
        end
    end

    function placed = setSquareCenter(nextCenter)
        corners = squareCorners(nextCenter,sideM);
        placed = ~isempty(corners);
        if ~placed, return; end
        squareCenter = nextCenter;
        square = corners;
    end

    function startMapClick(~,~)
        if ~strcmp(fig.SelectionType,'normal'), return; end
        if shapeMenu.Value == 2
            ll = pointerLatLon();
            if isempty(ll) || isempty(square) || ...
                    any(ll < min(square,[],1) | ll > max(square,[],1)), return; end
            squareDrag = struct('pointer',ll,'center',squareCenter);
            disableDefaultInteractivity(gx);
        elseif size(points,1) < targetCount
            clickStart = fig.CurrentPoint;
        end
    end

    function startVertexDrag(src,~)
        if ~strcmp(fig.SelectionType,'normal'), return; end
        clickStart = [];
        dragIndex = src.UserData;
        disableDefaultInteractivity(gx);
    end

    function movePointer(~,~)
        if ~isempty(clickStart) && norm(fig.CurrentPoint-clickStart) > 5
            clickStart = [];
        end
        if isempty(dragIndex) && isempty(squareDrag), return; end
        ll = pointerLatLon();
        if isempty(ll), return; end
        if isempty(squareDrag)
            points(dragIndex,:) = ll;
            set(markers(dragIndex),'LatitudeData',ll(1),'LongitudeData',ll(2));
        else
            setSquareCenter(squareDrag.center + (ll-squareDrag.pointer));
        end
        drawOutline();
    end

    function finishPointer(~,~)
        if ~isempty(dragIndex) || ~isempty(squareDrag)
            movePointer();
            dragIndex = [];
            squareDrag = [];
            enableDefaultInteractivity(gx);
            refreshPoints();
        elseif ~isempty(clickStart) && norm(fig.CurrentPoint-clickStart) <= 5
            ll = pointerLatLon();
            if ~isempty(ll)
                points(end+1,:) = ll;
                refreshPoints();
            end
        end
        clickStart = [];
    end

    function ll = pointerLatLon()
        point = gx.CurrentPoint;
        ll = point(1,1:2);
        [latLimits,lonLimits] = geolimits(gx);
        if ~all(isfinite(ll)) || ll(1) < latLimits(1) || ll(1) > latLimits(2) || ...
                ll(2) < lonLimits(1) || ll(2) > lonLimits(2)
            ll = [];
        else
            ll(2) = mod(ll(2)+180,360)-180;
        end
    end

    function drawOutline()
        if shapeMenu.Value == 2
            closed = square;
        else
            closed = points;
        end
        if size(closed,1) >= 3
            closed(end+1,:) = closed(1,:);
        end
        set(outline,'LatitudeData',closed(:,1),'LongitudeData',closed(:,2));
        if shapeMenu.Value == 2 && ~isempty(squareCenter)
            set(squareHandle,'LatitudeData',squareCenter(1),'LongitudeData',squareCenter(2),'Visible','on');
        else
            squareHandle.Visible = 'off';
        end
    end

    function refreshPoints()
        if shapeMenu.Value == 2
            drawOutline();
            if isempty(square)
                apply.Enable = 'off';
                status.String = '当前视野无法放下正方形。请移动地图后点击「移到视野中心」。';
            else
                apply.Enable = 'on';
                status.String = sprintf('边长 %g m。拖动方形调整位置，滚轮缩放，拖动框外平移地图。',sideM);
            end
            return;
        end
        n = size(points,1);
        delete(markers(n+1:end));
        markers = markers(1:min(n,numel(markers)));
        for k = numel(markers)+1:n
            markers(k,1) = geoplot(gx,points(k,1),points(k,2),'o', ...
                'MarkerSize',10,'MarkerFaceColor',[1 .56 .12],'MarkerEdgeColor','k', ...
                'UserData',k,'ButtonDownFcn',@startVertexDrag);
        end
        drawOutline();
        if n == targetCount
            apply.Enable = 'on';
            status.String = sprintf('%d/%d 个顶点。拖动圆点调整，滚轮缩放，拖动空白处平移。',n,targetCount);
        else
            apply.Enable = 'off';
            status.String = sprintf('%d/%d 个顶点。沿区域边界依次点击，已放置的圆点可以拖动。',n,targetCount);
        end
    end

    function confirm(~,~)
        if shapeMenu.Value == 2
            selected = square;
            selectedShape = 'square';
        else
            if size(points,1) ~= targetCount, return; end
            selected = points;
            selectedShape = 'polygon';
        end
        try
            validateRegion(selected);
        catch err
            status.String = err.message;
            return;
        end
        region = selected;
        shape = selectedShape;
        uiresume(fig);
    end
end
