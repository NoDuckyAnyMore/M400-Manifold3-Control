function [aligned, summary] = Align_M3_Trajectory_RSS(m3File, rssFile, outputDirectory, options)
%ALIGN_M3_TRAJECTORY_RSS 将一轮妙算轨迹与 Master 的 RSS 按时间合并。
%   Align_M3_Trajectory_RSS(m3File, rssFile) 在 RSS 文件旁写融合 CSV。
%   可传入第三个参数指定输出目录，或设置 MaxMatchSeconds（默认 0.10）
%   和 RssTimeZone（默认 Asia/Shanghai）。纯时间匹配不依赖 RTK。

arguments
    m3File (1,1) string
    rssFile (1,1) string
    outputDirectory (1,1) string = ""
    options.MaxMatchSeconds (1,1) double {mustBePositive, mustBeFinite} = 0.10
    options.RssTimeZone (1,1) string = "Asia/Shanghai"
end

m3Options = detectImportOptions(m3File, "VariableNamingRule", "preserve");
if ~ismember("master_unix_time_ns", m3Options.VariableNames)
    error("AlignM3:MissingMasterTime", "轨迹 CSV 缺少 master_unix_time_ns：%s", m3File);
end
% 文本保留原始的 19 位时间戳。仅在匹配时换算成秒。
m3 = readtable(m3File, setvartype(m3Options, "master_unix_time_ns", "string"));
rssOptions = detectImportOptions(rssFile, "VariableNamingRule", "preserve");
rss = readtable(rssFile, setvartype(rssOptions, "timestamp_local", "string"));

m3MasterNs = str2double(m3.master_unix_time_ns);
sourceRows = find(isfinite(m3MasterNs) & m3MasterNs > 0);
if numel(sourceRows) < 2
    error("AlignM3:InsufficientMasterTime", "轨迹中至少需要两个有效的 Master 校时时间戳。");
end

% 轨迹里校时字段为空的区段不能跨越。保留原始行号以识别这些区段。
syncSegment = cumsum([true; diff(sourceRows) > 1]);
[sampleTime, order] = sort(m3MasterNs(sourceRows) / 1e9);
[sampleTime, distinct] = unique(sampleTime, "stable");
sourceRows = sourceRows(order(distinct));
segment = syncSegment(order(distinct));
if numel(sampleTime) < 2
    error("AlignM3:RepeatedMasterTime", "轨迹中至少需要两个不同的 Master 校时时间戳。");
end

rssTime = posixtime(datetime(rss.timestamp_local, ...
    "InputFormat", "yyyy-MM-dd HH:mm:ss.SSS", "TimeZone", options.RssTimeZone));
rssRows = find(isfinite(rssTime) & rssTime >= sampleTime(1) & rssTime <= sampleTime(end));
queryTime = rssTime(rssRows);
sampleIndex = (1:numel(sampleTime))';
left = interp1(sampleTime, sampleIndex, queryTime, "previous");
right = interp1(sampleTime, sampleIndex, queryTime, "next");
nearest = interp1(sampleTime, sampleIndex, queryTime, "nearest");
matchError = abs(queryTime - sampleTime(nearest));
withinSyncSegment = segment(left) == segment(right);
validMatch = withinSyncSegment & matchError <= options.MaxMatchSeconds;
if ~any(validMatch)
    error("AlignM3:NoMatches", "没有 RSS 行匹配到有效的妙算时间戳，请核对文件配对和采集时区。");
end

trajectory = m3(sourceRows(nearest(validMatch)), :);
aligned = [rss(rssRows(validMatch), :), trajectory];
aligned.master_epoch_s = queryTime(validMatch);
aligned.uav_master_epoch_s = sampleTime(nearest(validMatch));
aligned.uav_host_epoch_s = trajectory.host_unix_time_s;
aligned.time_match_error_ms = matchError(validMatch) * 1e3;

% 保留所有原始轨迹列。下游绘图可以用 position_valid 筛选可用的 RTK 点。
latitude = trajectory.rtk_latitude_deg;
longitude = trajectory.rtk_longitude_deg;
altitude = trajectory.rtk_hfsl_m;
positionValid = trajectory.rtk_connected == 1 & ...
    ismember(trajectory.rtk_position_info, [16 17 32 33 34 48 49 50]) & ...
    isfinite(latitude) & isfinite(longitude) & isfinite(altitude) & ...
    abs(latitude) <= 90 & abs(longitude) <= 180 & (latitude ~= 0 | longitude ~= 0);
latitude(~positionValid) = NaN;
longitude(~positionValid) = NaN;
altitude(~positionValid) = NaN;
aligned.position_valid = positionValid;
aligned.latitude_deg = latitude;
aligned.longitude_deg = longitude;
aligned.altitude_m = altitude;

[rssDirectory, rssName] = fileparts(rssFile);
[~, m3Name] = fileparts(m3File);
if outputDirectory == ""
    outputDirectory = rssDirectory;
end
if outputDirectory == ""
    outputDirectory = ".";
end
if ~isfolder(outputDirectory)
    mkdir(outputDirectory);
end
outputFile = fullfile(outputDirectory, rssName + "_aligned_M3_" + m3Name + ".csv");
temporaryFile = string(tempname(outputDirectory)) + ".csv";
cleanup = onCleanup(@() deleteTemporaryFile(temporaryFile)); %#ok<NASGU>
writetable(aligned, temporaryFile);
[saved, message] = movefile(temporaryFile, outputFile, "f");
if ~saved
    error("AlignM3:CannotSaveOutput", "无法保存融合 CSV：%s", message);
end

summary = struct("m3Rows", height(m3), "m3SyncedRows", numel(syncSegment), ...
    "rssRows", height(rss), "matchedRows", height(aligned), ...
    "validPositionRows", nnz(positionValid), ...
    "medianMatchErrorMs", median(aligned.time_match_error_ms), ...
    "maxMatchErrorMs", max(aligned.time_match_error_ms), "outputFile", outputFile);
fprintf("已匹配 %d/%d 条 RSS，RTK 有效 %d 条。时间匹配间隔中位数 %.3f ms，最大 %.3f ms。\n", ...
    summary.matchedRows, summary.rssRows, summary.validPositionRows, ...
    summary.medianMatchErrorMs, summary.maxMatchErrorMs);
fprintf("输出 %s\n", outputFile);
end

function deleteTemporaryFile(file)
if isfile(file)
    delete(file);
end
end
