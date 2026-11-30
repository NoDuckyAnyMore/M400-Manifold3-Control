function set_m400_scan_basemap(ax, basemap)
% MATLAB 内置卫星图会请求到 21 级。南科大附近更高层级返回占位图。
persistent satelliteRegistered
if strcmpi(basemap,'satellite')
    if isempty(satelliteRegistered)
        url = ['https://server.arcgisonline.com/ArcGIS/rest/services/' ...
            'World_Imagery/MapServer/tile/${z}/${y}/${x}.jpg'];
        try
            addCustomBasemap('m400Satellite19',url,'MaxZoomLevel',19, ...
                'Attribution','Imagery: Esri and its contributors');
            satelliteRegistered = true;
        catch err
            warning('M400:SatelliteBasemapUnavailable', ...
                '无法加载卫星底图，可继续使用坐标网格：%s',err.message);
            geobasemap(ax,'none');
            return;
        end
    end
    basemap = 'm400Satellite19';
end
geobasemap(ax,basemap);
end
