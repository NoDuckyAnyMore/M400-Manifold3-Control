# RSS 轨迹叠加

在二维街道地图上叠加妙算 3 轨迹和 Master 接收的 RSS。基础浏览使用 Python 标准库，插值需要 NumPy 和 SciPy。地图控件随项目提供。

## 启动

Windows 双击 [start.cmd](start.cmd)，会打开浏览器。也可以直接在终端运行同一入口。

```powershell
python app.py
```

用 Git Bash、Linux 或 macOS 时，在本目录运行 [start.sh](start.sh)。

```bash
bash start.sh
```

Bash 入口也可接收参数，例如 `bash start.sh --port 8766 --no-browser`。

启动时先尝试正常关闭本目录上一轮启动的查看器，再检查首选端口（默认 8765）。如果端口正被其他程序或旧版查看器占用，会另选空闲端口，并在终端打印和打开实际地址。保留启动终端，退出时按 Ctrl+C。

Master 可在 Conda 的 uhd39 环境运行 bash start.sh，环境已有 NumPy 和 SciPy。

网页从包含 rss_logs 和 m3_trajectory_csv 的目录读取实验数据。本项目的 Windows 副本会查找 OneDrive 里的 王课题组/RID信道地图/UAV_Tx_Pi4。将网页放到 Master 的 UAV_RM 下时，直接读取上一级的数据目录。也可以用 --data-dir 指定目录。

在 M400 项目根目录用 PowerShell 启动本副本。

```powershell
.\tools\rss_trajectory_web\start.cmd
```

## 使用

要查看多轮实验的全部高度，在「轨迹或场地汇总」中选择「场地汇总 · 工学院北楼」或「场地汇总 · 欣园」。网页直接读取数据目录下 `按场地汇总/` 里的对齐 CSV，并在不同飞行批次间断开轨迹线。可继续按高度层、RSS 通道和插值选项查看。

1. 页面默认打开最近一组可配对的采集。切换「妙算轨迹」会按 M3 校正后的采集区间与 Master RSS 区间的重叠时长推荐接收文件。也可以在「Master RSS」手动选文件，鼠标悬停可看完整文件名。把新文件放到对应目录后点左侧「刷新文件」。地图工具栏的「全屏」会同时保留地图和侧栏。
2. 「高度层」自动列出所选 CSV 的平飞高度，按从低到高排序。用下拉框、两侧箭头按钮或键盘 ← / → 切层。光标在输入框或地图内时，方向键保留原用途。可直接改高度上下限来查看自定义范围。「全高度」会显示起降和层间过渡。缺少配对 RSS 时仍可识别轨迹的高度层。
3. 四格按 RF0、RF1 排行，按 TX0、TX1 排列。拖动或缩放任意一格，四格使用相同的地图范围。左侧的 RSS 色标上下限作用于全部四格。勾选「仅显示阈值内的 RSS」会隐藏超出阈值的点。「按数据重置」取四路可绘制 RSS 的第 2 到第 98 百分位并向外取整。点击地图上的 RSS 点可查看数值与高度。勾选「各 RX 合并 TX0 和 TX1」会并排显示 RX0、RX1 两张图，分别使用 CSV 中的 rss_rx0_combined_dbfs 和 rss_rx1_combined_dbfs。两列均为各自接收通道内的功率域相加。
4. 底图可选 OSM 标准、高德街道图、腾讯街道图或关闭。三种在线底图使用二维图片瓦片。高德与腾讯显示时会将轨迹和热图转换到 GCJ-02，CSV 和插值计算继续保留原坐标。关闭底图后可离线看轨迹和 RSS。 [OSM 瓦片](https://operations.osmfoundation.org/policies/tiles/) · [高德坐标系](https://lbs.amap.com/faq/advisory/other/39838) · [腾讯地图](https://map.qq.com/)

## 自然邻域插值

选择单个高度层，再勾选「自然邻域插值」，即可在各格叠加对应通道的热图。可用「插值透明度」调节热图，0% 完全不透明，100% 完全透明。取消勾选即可隐藏热图。色标上下限和「仅显示阈值内的 RSS」同时作用于实测点和热图。

计算使用 Sibson 自然邻域权重。先将同一米格内的实测 RSS（dBFS）取均值，再在二维平面上插值。采样点凸包外留空。仅沿窄航迹采集的高度层，热图覆盖范围也会较窄。 [Sibson 自然邻域坐标](https://doc.cgal.org/latest/Interpolation/index.html)

机器缺少插值依赖时，可在本目录安装。

```bash
python -m pip install -r requirements-interpolation.txt
```

## 配色

使用 **Viridis**，一种感知均匀的顺序色标。由低 RSS 的深紫色经蓝绿过渡到高 RSS 的黄色。页面使用 EnvAware_3DGS_RM 数据集浏览页相同的 10 个颜色控制点，用线性插值生成渐变。实验结果浏览页展示的 R15 RSS 图也使用 Matplotlib 的 Viridis。 两处源码分别位于实验项目的 outdoor_method_validation/dataset_browser/index.html 和 outdoor_method_validation/R15/figures.py。 [Matplotlib 色标说明](https://matplotlib.org/stable/users/explain/colors/colormaps.html)

## 高度来源与自动分层

- CSV 保存了 VO 垂直位置、RTK 海拔和融合位置高度。页面优先使用健康的 VO 垂直位置，将向下为正的坐标转换成向上为正，并用起飞前 5 秒内的有效读数中位数作零点。VO 不可用时会按有效数据回退到 RTK 或融合位置。页面会标明使用的高度基准。
- 当前 CSV 没有记录 DJI 对下方地面或物体的直接测距。相对起飞点高度以固定起飞点作零点，飞过建筑和坡地时与实时离地高度可能不同。 [DJI 飞控订阅 API](https://developer.dji.com/doc/payload-sdk-api-reference/en/module/fc-subscription.html)
- 分层只分析飞行状态为在空中的区间。每秒取高度中位数，用 5 秒窗口的高度变化与垂直速度识别平飞。单次连续平飞须达到 120 秒才可入层，同一高度的多段短停留分别判断。选中某层后，显示该层的平飞 RSS，同时用橙色虚线连接相邻层间的实测 RTK 点。斜向爬升或下降保留实际水平位移，插值使用该层平飞样本。
- 12 月 2 日的记录识别出约 65、70 和 75 m 三层。约 78 m 的短返航仍可通过「全部高度」查看。

## 天线方向

在左侧「地面接收端」选择采集地点，地图左上角的绿色箭头会按接线表显示。浏览器按妙算轨迹文件记住选择，未设置的轨迹默认用工学院北楼。RF0 继续读取 RX0 的 RSS 列，RF1 继续读取 RX1 的 RSS 列。按 RX 合并时仍显示各自的绿色箭头。

| 采集地点 | RF0（RX0） | RF1（RX1） |
| --- | --- | --- |
| 工学院北楼 | 正北 | 正东 |
| 欣园 | 正东 | 正北 |

橙色双向箭头是发射胶棒的水平轴线。页面由所选轨迹的 RTK 位移估计直线航段的主轴，按 TXA 垂直航线、TXB 平行航线绘制。缺少明确主轴时，橙色位置显示短横线。

以下映射取自采集代码目录 UAV_Tx_Pi4 中的 Tx_2chans_UAV_Mobi_80211.py 和 Laptop_Master_Rx_2Rx_2Bands.py。

| CSV 标记 | 代码选用的 UHD 通道和天线口 | 频点或来源 |
| --- | --- | --- |
| TX0 | TX 通道 0 的 TX/RX | 2299.890 MHz，接收端低频子带 |
| TX1 | TX 通道 1 的 TX/RX | 2300.110 MHz，接收端高频子带 |
| RX0 | RX 通道 0 的 RX2 | 接收缓冲第 0 行 |
| RX1 | RX 通道 1 的 RX2 | 接收缓冲第 1 行 |

发射箭头按 TX0 对应横向 TXA、TX1 对应纵向 TXB 绘制。若发射端接线相反，可对调 static/app.js 开头的 TX_WIRING 两项。

## 对齐与坐标

- Master 的 timestamp_local 按北京时间解释。妙算使用 master_unix_time_ns，首次有效校时之后的空白行沿用最近一次 M3–Master 时差。
- 每条 RSS 取时间最近的妙算样本，最大间隔为 100 ms。未获得有效校时的轨迹会在列表中标明。时间对齐成功后，地图只绘制有效 RTK 坐标。
- 地图轨迹使用妙算 RTK 经纬度，并按当前底图做显示坐标转换。RSS 单位为 dBFS，取自接收 CSV。
