% 妙算轨迹 / 双接收双频 RSS 分析入口。打开本文件，点击 MATLAB「运行」。
% 默认处理 2026-12-02 傍晚这组。处理下一轮时，设 chooseFiles = true。
dataFolder = ''; % 留空自动查找，或填写包含 rss_logs 和 m3_trajectory_csv 的目录。
chooseFiles = false;
m3Filename = '20261202_181626_Debug.csv';
rssFilename = 'laptop_master_rss_2rx_2bands_20261202_181548.csv';

toolDir = fileparts(mfilename('fullpath'));
addpath(toolDir);
dataDir = dataFolder;
if isempty(dataDir)
    candidates = {toolDir, fileparts(toolDir)};
    if ispc
        oneDrive = getenv('OneDrive');
        if ~isempty(oneDrive)
            candidates{end+1} = fullfile(oneDrive,'王课题组','RID信道地图','UAV_Tx_Pi4');
        end
        profileDir = getenv('USERPROFILE');
        if ~isempty(profileDir)
            candidates{end+1} = fullfile(profileDir,'OneDrive','王课题组','RID信道地图','UAV_Tx_Pi4');
        end
    end
    for candidate = candidates
        folder = candidate{1};
        if isfolder(fullfile(folder,'rss_logs')) && isfolder(fullfile(folder,'m3_trajectory_csv'))
            dataDir = folder;
            break;
        end
    end
    if isempty(dataDir)
        dataDir = uigetdir(toolDir,'选择包含 rss_logs 和 m3_trajectory_csv 的目录');
        if isequal(dataDir,0), return; end
    end
end
m3Dir = fullfile(dataDir,'m3_trajectory_csv');
rssDir = fullfile(dataDir,'rss_logs');
if ~isfolder(m3Dir) || ~isfolder(rssDir)
    error('M400:MissingDataFolders','数据目录须包含 rss_logs 和 m3_trajectory_csv：%s',dataDir);
end
m3File = fullfile(m3Dir,m3Filename);
rssFile = fullfile(rssDir,rssFilename);
if chooseFiles || ~isfile(m3File) || ~isfile(rssFile)
    [m3Name,m3Folder] = uigetfile(fullfile(m3Dir,'*.csv'),'选择妙算轨迹 CSV');
    if isequal(m3Name,0), return; end
    [rssName,rssFolder] = uigetfile(fullfile(rssDir,'*.csv'),'选择同一轮的 Master RSS CSV');
    if isequal(rssName,0), return; end
    m3File = fullfile(m3Folder,m3Name);
    rssFile = fullfile(rssFolder,rssName);
end

[~,m3Name] = fileparts(m3File);
outputDir = fullfile(dataDir,'analysis_matlab',['output_' m3Name]);
[aligned, alignSummary] = Align_M3_Trajectory_RSS(m3File,rssFile,outputDir);

metrics = {'rss_rx0_tx0_dbfs','rss_rx0_tx1_dbfs','rss_rx1_tx0_dbfs','rss_rx1_tx1_dbfs'};
if ~all(ismember(metrics,aligned.Properties.VariableNames))
    warning('M400:MissingRssChannels','已输出对齐 CSV。绘图需要双接收双频 RSS 的四路功率列。');
    return;
end

secondsFromStart = aligned.master_epoch_s - aligned.master_epoch_s(1);
rss = aligned{:,metrics};
fig = figure('Name','RSS 与妙算校时','Position',[80 80 1140 680]);
timeline = tiledlayout(fig,3,1,'TileSpacing','compact');
axesList = gobjects(3,1);
for rx = 0:1
    ax = nexttile(timeline);
    axesList(rx+1) = ax;
    plot(ax,secondsFromStart,rss(:,2*rx+(1:2)),'LineWidth',0.7);
    grid(ax,'on');
    title(ax,sprintf('RX%d',rx));
    ylabel(ax,'RSS (dBFS)');
    legend(ax,{'TX0','TX1'},'Location','best');
end
ax = nexttile(timeline);
axesList(3) = ax;
stairs(ax,secondsFromStart,double(aligned.uav_master_time_estimated),'LineWidth',1.2);
yticks(ax,[0 1]);
yticklabels(ax,{'有效校时','沿用时差'});
ylim(ax,[-0.3 1.3]);
grid(ax,'on');
xlabel(ax,'距首条对齐 RSS 的时间 (s)');
linkaxes(axesList,'x');
title(timeline,strrep(m3Name,'_',' '));
exportgraphics(fig,fullfile(outputDir,'rss_and_time_sync.png'),'Resolution',160);

rows = find(aligned.position_valid & aligned.flight_status == 2);
if isempty(rows), return; end
% 仅对预览图限点，融合 CSV 保留所有匹配记录。
rows = rows(1:max(1,ceil(numel(rows)/12000)):end);
lat = aligned.latitude_deg(rows);
lon = aligned.longitude_deg(rows);
heightM = aligned.altitude_m(rows);
metersPerDegree = pi * 6378137 / 180;
eastM = (lon - lon(1)) * metersPerDegree * cosd(lat(1));
northM = (lat - lat(1)) * metersPerDegree;
fig = figure('Name','飞行轨迹与 RSS','Position',[100 80 1100 780]);
spatial = tiledlayout(fig,2,2,'TileSpacing','compact');
powerRange = [min(rss(rows,:),[],'all','omitnan'),max(rss(rows,:),[],'all','omitnan')];
for i = 1:numel(metrics)
    ax = nexttile(spatial);
    scatter3(ax,eastM,northM,heightM,7,rss(rows,i),'filled');
    grid(ax,'on');
    if all(isfinite(powerRange)) && powerRange(1) < powerRange(2), clim(ax,powerRange); end
    view(ax,3);
    title(ax,sprintf('RX%d ← TX%d',floor((i-1)/2),mod(i-1,2)));
    xlabel(ax,'东 (m)'); ylabel(ax,'北 (m)'); zlabel(ax,'RTK 海拔 (m)');
    bar = colorbar(ax);
    bar.Label.String = 'RSS (dBFS)';
end
title(spatial,'飞行段与接收功率');
exportgraphics(fig,fullfile(outputDir,'rss_flight_trajectory.png'),'Resolution',160);
