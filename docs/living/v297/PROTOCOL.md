# 家庭电视试运行日志协议 v1

范围包括客厅版的 Dart 与 Android、Media3、更新助手、PC Agent、群晖缓存、群晖分发和发布工具。独立于业务库、追剧任务、用量账本、升级快照和手工验收资料。各端本地记录，PC 按需读取。不会在电视上增加面板、常驻网速或调试角标，无新 HTTP 服务和常驻收集进程。

## 结构与关联

UTF-8 NDJSON，一行一个 JSON 对象，换行符 LF。字段名与常量区分大小写。消费端不应把缺失值填为零。此处用虚构的样例展示编码。

~~~json
{"v":1,"ts":1798034410123,"source":"tv","build":57,"run":"1abf003acd19bf27","seq":18,"module":"search","event":"remote","status":"ok","ms":702,"trace":"a4d2109bc83394bf","metrics":{"count":2}}
~~~

| 字段 | 约定 |
| --- | --- |
| v | 整数 1。改变已发布字段的含义或单位时递增协议版本，同时更新采集器 |
| ts | UTC Unix 毫秒，显示为查询电脑本地时间。耗时一律使用单调时钟，不能相减不同设备的时间当作链路延迟 |
| source、build | tv、updater 为 APK 版本码，pc、nas、release 的记录器构建号当前为 1。release 包含 PC 发布和群晖分发 |
| run、seq | 随机生成的 16 位小写十六进制进程标识和从 1 开始的递增序号。重启后重新生成。按 source、run、seq 去重 |
| module、event | 固定组合。只记录白名单，禁止用错误文本、任意路由、文件名拼接名称 |
| status | start 开始，ok 成功，skip 不适用或无结果，cancel 取消，warn 降级或异常但能继续，error 失败，timeout 超时。start 不算成功 |
| ms | 可选，0 到 604800000 的整数毫秒。跨重启无法可靠测量时省略 |
| trace | 可选，同一请求随机生成 16 位小写十六进制，通过 X-Trial-Trace 传给配对 PC 或 NAS。只用于关联，绝不作为鉴权、幂等键或用户身份。不能把账号、影片或任务 ID 做哈希代替 |
| metrics | 可选，至多 24 个白名单数值，有限、非负且不大于 10^12。时间后缀 _ms、_us，速率 _kbps，布尔量用 0 和 1。禁止字符串和嵌套对象 |

涉及片库的日志仅限计数、成败与耗时。禁止语音原文、音频、片名、按键值、用户输入、观看位置、设备标识、路径、URL、请求正文、Cookie、密钥及异常原文。日志可反映使用时间和功能类型，仅授权家庭环境本地查询。禁止上传日志给模型、在电视 UI 渲染日志、把完整日志归档到版本库、通过公共网络或营销分析 SDK 收集。

## 场景、帧率与耗时

- app.startup 的 start 至 completion 是初始化到首帧栅格化。ui.navigate / ui.detail 为页面请求至 Flutter 帧结束。图片每批汇总，art.load 的 ms 是该批均值，最大值在 slowest_ms。catalog.refresh 记录片库加载，cold=1 表示初次或显式重建。search.local 为本地首批，remote 为首次订阅命中或本批无结果，assist 为查名，open 为打开详情。
- agent.* 和 lan.* 涵盖设备至 PC、NAS 的请求。lan.media 的 ms 记录完整文件或清单的响应头耗时，不按 TS 分片刷日志。HTTP 码只出现在收到了响应时。业务错误和 HTTP 成功可以同时出现。模块事件详见[电视业务](modules.md)、[Android 与更新助手](android.md)、[各服务](services.md)。
- ui.interaction 只在收到遥控器交互时取 Flutter FrameTiming，按单调时间匹配延迟到达的批次。同场景输入间隔小于 300 ms 时合并，单段输入最长三秒，统计至最后输入后 360 ms。保留输入开始至第一帧 rasterFinish 的 input_us，build_p95_us、raster_p95_us、max_gap_us、over_budget、over_33ms、slow_build 和 slow_raster。over_budget 对应间隔大于 16670 微秒。帧间隔按 vsyncStart 计算，不把不同操作之间的空闲期当作掉帧。窗口内没有持续动画时可能出现间隔偏大。零帧记录 no_frames，单帧不计算 FPS。后台切换时尚未完整的窗口标 partial=1，特效对照标 diagnostic=1。
- display.present 由 tools/tv_frames.py 写入 PC，使用 SurfaceFlinger 的实际呈现时间与刷新周期。雷鸟上播放器有空闲的预留图层，优先使用最近实际呈现过画面的 SurfaceView，禁止把最新编号当作当前画面。开测前检查前台、焦点和场景，若出现空历史或缺失帧，留存原始结果并复核图层后另起一次采样。只把聚合数值送入轮转目录，原始 JSON 仍由人工指定验收路径。movie 解码帧率、音频采样率、Flutter 构帧速度都不能代替上屏结果。
- 场景编号固定，0 首页、1 影视库、2 直播、3 音乐、4 我的、5 搜索、6 设置、7 详情、8 播放、9 面板、10 语音。上屏专项另有 11 侧栏、12 导航、13 首页连按、14 片库连按、15 详情进入、16 详情返回、17 点播、18 点播连按、19 首页复测。新增值只追加，既有编号不得重排。
- 报告分来源、构建、模块、事件和场景。耗时按有 ms 且非 start、skip、cancel 的事件算最近秩 P50、P95 和最大值。帧率为有效总间隔数除以总秒数。无足够帧、诊断模式、半截交互不计入普通 FPS。最低段单列。图层上屏与 Flutter 构帧分开看，验收以实际呈现为准，目标 60 FPS。

## 滚动与读取

每个目录保留 UTC 今天及前六天，每卷不超过 1 MiB，最多 8 卷。按先达到的限制删除最旧的自有普通日志文件。启动、追加和长驻期间定期清理。设备关机或应用退出期间不会唤醒硬件，下次运行再清理。电视两个应用分别写 noBackupFilesDir/trial-v1。PC 写 %LOCALAPPDATA%/GhostenTV/trial 下 pc、release。群晖在 GhostenMedia/runtime 和 GhostenUpdates 下分别写 trial。每个目录独立计算上限。已有 Codex 用量账本、业务数据库、运维启动输出和明确指定保存的 QA 原始文件不参加本协议清理。不得通配删除其他文件。

Dart 队列上限 256，通常两秒或满 32 条异步批送。Android 和 Python 记录器队列各 512 条，磁盘满或异常退出可能丢失少数尾记录。TV log.dropped 和 Python trial.dropped 提供已知损失计数。日志异常不能打断业务，禁止为了逐帧落盘发起同步 IO。

在家庭电脑上，项目根目录直接使用以下快捷命令。它按 `--device`、`GHOSTEN_TV`、本项目 `Ghosten TV - Isolated Lab` 调度配置的顺序选择已授权设备。无目标时跳过电视。附加 `--nas` 和 `--updates` 可以覆盖两处私有共享。不会尝试配对或修改电视状态。

~~~powershell
.\tools\trial-home.ps1 --hours 24 --recent 0
.\tools\trial-home.ps1 --build 59 --module player --hours 2
.\tools\trial-home.ps1 --module ui --scene home --hours 1
.\tools\trial-home.ps1 --errors --recent 15
~~~

也可以直接指定目标。

~~~powershell
$tv = $env:GHOSTEN_TV  # 需已设置为当前配对设备
$opts = @('--device',$tv,'--nas','\\nas\home\GhostenCache','--updates','\\nas\home\GhostenUpdates')
python -B tools/trial_report.py @opts --hours 24 --recent 0
python -B tools/trial_report.py @opts --hours 2 --errors --recent 25
python -B tools/trial_report.py @opts --source tv --module ui --scene library
python -B tools/trial_report.py @opts --build 59 --module agent --event capabilities --recent 5
python -B tools/trial_report.py @opts --module player --event first_frame --format json
python -B tools/trial_report.py @opts --trace a4d2109bc83394bf --format jsonl
~~~

默认不带地点参数只读本机日志。读取电视要求本机已经授权 ADB，内容提供者只开放固定的 events 路径并校验系统权限与 UID。读取 NAS 使用当前用户已有私有共享访问权限。不会关闭应用、打开页面、输入按键、重新授权或自动复制日志。显示 unavailable 表示未能采集，empty 表示读取为空，invalid 统计损坏、版本不兼容和不在白名单中的行。不得由单端缺失推断全系统无异常。手工重定向后的副本不自动删除。

## 扩展

1. 在 tools/trial_tv.json 增加固定组合和数值键，运行 python -B tools/trial_schema.py 同步生成 Kotlin、Dart 两份常量。Python 扩展 tools/trial_log.py 的 EVENTS、METRICS。新增状态、字段或来源同步修改验证器与文档。
2. 使用现有 API。Dart 用 Trial.start 和 span.end，异常路径用 Trial.failure 分类并保持原业务处理。Kotlin 用 TrialLog.event，Python 在进程入口一次 start，结束时 stop。记录网络、队列、执行、呈现等明确边界，重试单独计数。失败、用户取消、无结果、降级和完成分别记录。
3. 必测不泄露隐私、丢弃计数、坏行、跨日、容量、并发、断电、拒绝非法读取、跨端 trace 与业务失败。运行 python -B tools/trial_schema.py --check，执行日志协议和业务单测。电视真机受控测试遵循 AGENTS.md 帧率规范。
