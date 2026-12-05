% 多高度扫描 + 定距停下自旋 360 度。只生成 KMZ 和预览，不连接飞机。
toolDir = fileparts(mfilename('fullpath'));
addpath(toolDir);

% ======================== 常改参数 ========================
cfg = struct;
cfg.heightsM = [50];       % 各高度层，相对起飞点，米
cfg.scanSpacingM = 10;           % 平行扫描线间距，米
cfg.directionDeg = 45;           % 扫描方向：0=南北，90=东西
cfg.flightSpeedMps = 5;         % 扫描速度，m/s
cfg.rotationSpacingM = 40;      % 每层沿实际航线累计距离，每隔多少米停下自旋一次
cfg.waypointTurnMode = 'coordinateTurn'; % 普通转角用协调转弯，停转点到点停
cfg.turnDampingM = 2;            % 协调转弯截距上限，米；短航段自动缩小

cfg.updateRegion = false;       % true 编辑后另存 MAT；false 手动打开已有地图 MAT
cfg.regionVertexCount = [];     % 可设顶点数，或在地图窗口修改；[] 沿用现有点数
cfg.regionSquareSideM = 256;    % 地图内选择「固定正方形」时的边长，米
cfg.regionLatLon = [];          % 可直接填 N×2 [纬度 经度]
cfg.regionFile = '';            % 可指定要读取的 MAT 路径；留空时按 updateRegion 操作
cfg.mapCenterLatLon = [22.60255 113.99172];
cfg.mapRadiusM = 300;          % 地图初始显示半径，米；[] 时按原方式取景
cfg.mapSpanDeg = [0.01 0.01];
cfg.mapBasemap = 'satellite';   % 无网络可改为 'landcover'
cfg.edgeInsetM = 2;
cfg.takeoffSecurityHeightM = 40;
cfg.globalTransitionalSpeedMps = 10;
cfg.rthHeightM = 50;
cfg.finishAction = 'goHome';
cfg.rcLostAction = 'goBack';

cfg.showPreview = true;
cfg.savePreviewImages = true;
% ==========================================================

cfg.outputDir = fullfile(toolDir, 'waypoint_output');
cfg.outputName = ['m400_scan_rotate_' char(datetime('now','Format','yyyyMMdd_HHmmss_SSS'))];

result = generate_m400_scan_rotate_kmz(cfg);
if isempty(result)
    disp('已取消选择、编辑或保存地图。');
    return;
end
fprintf('KMZ：%s\n停转点：%d 个\n', result.kmzPath, numel(result.rotationIndices));
if cfg.showPreview && cfg.savePreviewImages
    fprintf('2D 地图：%s\n3D 航线：%s\n', ...
        result.previewPaths.map2D, result.previewPaths.route3D);
end
