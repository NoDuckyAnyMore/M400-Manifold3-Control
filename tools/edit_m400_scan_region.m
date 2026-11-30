function region = edit_m400_scan_region(cfg, points, validateRegion)
% 在地理坐标轴上编辑顶点，确认时返回 [纬度 经度]；关闭窗口时返回 []。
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
points = points(1:min(targetCount,size(points,1)),:);

region = [];
dragIndex = [];
clickStart = [];
fig = figure('Name','M400 扫描区域编辑','NumberTitle','off','MenuBar','none', ...
    'ToolBar','none','Units','pixels','Position',[100 100 900 650],'Visible','off');
movegui(fig,'center');
gx = geoaxes(fig,'Units','normalized','Position',[.09 .16 .85 .75], ...
    'Basemap','none','PickableParts','all','ButtonDownFcn',@startMapClick);
gx.Interactions = [panInteraction zoomInteraction];
center = cfg.mapCenterLatLon;
span = cfg.mapSpanDeg;
if ~isempty(points)
    center = (max(points,[],1)+min(points,[],1))/2;
    span = max(1.6*(max(points,[],1)-min(points,[],1)),[.0008 .0008]);
end
geolimits(gx,center(1)+[-1 1]*span(1)/2,center(2)+[-1 1]*span(2)/2);
hold(gx,'on');
outline = geoplot(gx,NaN,NaN,'-','Color',[1 .56 .12],'LineWidth',2, ...
    'PickableParts','none');
markers = gobjects(0,1);

status = uicontrol(fig,'Style','text','Units','normalized', ...
    'Position',[.04 .925 .92 .05],'FontSize',11,'BackgroundColor',fig.Color);
uicontrol(fig,'Style','text','String','顶点数','Units','normalized', ...
    'Position',[.06 .043 .08 .043],'FontSize',10,'BackgroundColor',fig.Color);
countEdit = uicontrol(fig,'Style','edit','String',num2str(targetCount), ...
    'Units','normalized','Position',[.15 .045 .09 .05],'FontSize',10,'Callback',@setCount);
uicontrol(fig,'Style','pushbutton','String','清空重画','Units','normalized', ...
    'Position',[.27 .04 .14 .06],'FontSize',10,'Callback',@clearPoints);
mapButton = uicontrol(fig,'Style','togglebutton','String','显示底图', ...
    'Units','normalized','Position',[.43 .04 .16 .06],'FontSize',10,'Callback',@changeBasemap);
if strcmpi(cfg.mapBasemap,'none'), mapButton.Enable = 'off'; end
uicontrol(fig,'Style','pushbutton','String','取消','Units','normalized', ...
    'Position',[.63 .04 .11 .06],'FontSize',10,'Callback',@(~,~) delete(fig));
apply = uicontrol(fig,'Style','pushbutton','String','确认并生成','Units','normalized', ...
    'Position',[.76 .04 .18 .06],'FontSize',10,'Callback',@confirm);
fig.WindowButtonMotionFcn = @movePointer;
fig.WindowButtonUpFcn = @finishPointer;
refreshPoints();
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

    function clearPoints(~,~)
        points = zeros(0,2);
        refreshPoints();
    end

    function startMapClick(~,~)
        if strcmp(fig.SelectionType,'normal') && size(points,1) < targetCount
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
        if isempty(dragIndex), return; end
        ll = pointerLatLon();
        if isempty(ll), return; end
        points(dragIndex,:) = ll;
        set(markers(dragIndex),'LatitudeData',ll(1),'LongitudeData',ll(2));
        drawOutline();
    end

    function finishPointer(~,~)
        if ~isempty(dragIndex)
            movePointer();
            dragIndex = [];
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
        closed = points;
        if size(points,1) >= 3
            closed(end+1,:) = points(1,:);
        end
        set(outline,'LatitudeData',closed(:,1),'LongitudeData',closed(:,2));
    end

    function refreshPoints()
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
        if size(points,1) ~= targetCount, return; end
        try
            validateRegion(points);
        catch err
            status.String = err.message;
            return;
        end
        region = points;
        uiresume(fig);
    end
end
