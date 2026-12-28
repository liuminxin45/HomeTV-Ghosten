# V3.2 家庭电视隔离调试

目标是让家人照常用电视。日常开发在电脑运行真实 Flutter 控件。调试权限、输入路由、截图来源和调度均有独立检查。电视状态不明确时保留任务，禁止尝试唤醒、模拟遥控器系统键或启动前台。验收范围见[实测](verification.md)。

## 3.16.9 离线安排升级

校验群晖发布包以后，若授权雷鸟暂时离线，使用 `python -B tools/tv_lab.py stage-update --id 上次已验收的升级任务编号`。只接受最近一次完成双包校验的身份，目标为本次构建的两个文件。任何排队中任务、部分更新、旧回执或重复绑定都拒绝。这个操作只产生等待任务，不连接设备，不触发前台，也不代表安装。后续仍由原有调度核对实时设备身份、空闲、音量和待机门槛。收到双包校验回执后才切换电脑配套服务。

## 3.2.1 统一入口

从项目根目录运行。电脑测试不需要 TV 地址或 ADB。家庭机使用现有 Flutter 工具链、Python 3.11 及 Pillow。全部设备命令只使用一个已经授权的 ADB 连接，设备地址从环境变量 GHOSTEN_TV 或参数 --device 提供。调度另外按设备身份摘要绑定，摘要仅留在本机队列。

~~~powershell
python -B tools/tv_lab.py preview
python -B tools/tv_lab.py preview --full
python -B tools/tv_lab.py list
python -B tools/tv_lab.py inspect --device $tv
python -B tools/tv_lab.py status --device $tv
python -B tools/tv_lab.py cancel --id 7
~~~

inspect 只查询状态，status 同时列出队列，list 只读电脑。分开检查电视是否在用、是否已同意本次真机前台调试、业务场景是否合适。禁止因为家庭设备已授权 ADB 就自动同意操作主屏。

## 3.2.2 离屏测试与基准图

preview 用 living flavor、测试偏好和虚构进度，真实页面接收应用内按键。首页、侧栏、片库、搜索、详情、等待、暂停、失败等 17 个场景（3.3 起扩展为 28 个，单独存放在 baseline-v330）从 Flutter 的 RenderRepaintBoundary 导出为 1920 × 1080 PNG。电脑保存路径为 %LOCALAPPDATA%\GhostenTV\lab，按次创建目录。全套模式另跑完整 living 测试，含公开资料联网测试。

在新环境首次使用 baseline 可建立基准。已有基准时拒绝覆盖。保存每张图变化的像素数，任意 RGB 通道差值大于 8 且累计超过画面 0.1% 时生成差异图并以非零状态退出。无基准显示 uncompared，禁止当作通过比对。空白图、错误分辨率和缺图均拒绝。变化需逐图复核，原始验收图独立保留。截图一致与动画帧率分开验收。

## 3.2.3 雷鸟显示能力

先读 Android 版本、activities_on_secondary_displays 与 config_perDisplayFocusEnabled。Android 文档说明没有标准副屏启动能力时系统会忽略指定的启动显示器。[ActivityOptions](https://developer.android.com/reference/android/app/ActivityOptions#setLaunchDisplayId(int))

借鉴 [Mika 的显示管理](https://github.com/wangzan101/Mika/blob/a473c1c4f15150eb7e93d32cbe1d72d40d8d3129/app/src/main/java/com/wangzan101/mika/cap/phone/shell/ShellDisplayOps.kt) 和[隔离自检](https://github.com/wangzan101/Mika/blob/a473c1c4f15150eb7e93d32cbe1d72d40d8d3129/core/src/main/kotlin/com/wangzan101/mika/core/selfcheck/SelfCheck.kt)。获准空闲后才尝试一个私有 64 × 64、仅自身内容的虚拟显示器，读取显示编号和私有标志后立即释放。创建能力和副屏启动能力分开记录。绝不向其启动 Activity。应用界面始终由无窗口 FlutterEngine 直接绘制到 960 × 540 的 ImageReader。仅导出己方组件树，禁止读取主屏。

## 3.2.4 两种部署与控制协议

| 项目 | 独立 Lab | 家庭版内置 Lab |
| --- | --- | --- |
| 包与进程 | local.ghosten.lab，独立 UID | local.ghosten.living 的 :lab，独立进程，共享应用 UID 和权限 |
| Provider | local.ghosten.lab.control | local.ghosten.living.lab |
| 安装 | 用户允许且固件接受的单次安装 | 现有签名家庭更新通道随客厅版升级 |
| 启动界面 | 无 Activity、Service 或桌面入口 | 只启用调试 Provider，正式 Activity 不接受外部启动参数进行调试 |

两者用同一份 LabProvider 和 Dart 入口。禁用 Flutter 插件自动注册，内存偏好从空数据建立，禁用联网搜索和 HTTP 客户端，不加载登录信息、麦克风、正式播放器、网盘、助手与远程控制插件。内置方式是程序层隔离，不具备独立应用的系统权限边界。电视有人使用时两者均不自动运行。

- 仅允许具有 DUMP 的 shell UID 2000，权限不可转授。只接受精确 URI 的只读管道。格式为 content://控制地址/v1/随机32位十六进制会话/操作 。禁止自定义文件路径、URL、包名、命令、任意按键及转写。单请求串行，一次只持有一个会话。
- 操作限定 probe、start、image、k19 至 k22、k4、stop。probe 分别报告副屏启动与私有显示。start 等到首帧栅格化。image 从当前测试根节点返回 PNG。自检验证首页、打开侧栏、返回三张图有响应，复查主屏焦点和活动时间。未通过时释放引擎与缓冲。内存图片缓存 20 MiB，最多 48 项，单次会话最多 24 个请求、30 秒，空闲 12 秒释放。引擎运行期间每 500 毫秒检查可用内存、音频和媒体音量。
- 独立包构建用 build-lab.ps1。先校验签名、包名、无权限和唯一 Provider。安装需要单独执行 install-lab，排队任务绝不自动发起新装。校验拒绝时停止，保持固件设置。内置版执行 build-living.ps1 及原有更新助手构建、发布流程。独立包不进入家庭生产更新源。
- 真机上屏采样复用正式 Activity 已有 DUMP 广播，必须指定本包与有效短期令牌。begin、ping、keys、effect、sample、end 均要求明确回执。旧版和旧 mask 指令不兼容。只在对应 Flutter 实例分发成对的本地键事件。确认键仅可用于已聚焦的片库卡片查看详情，返回键只在 Flutter 内处理。连按每一步重新检查，间隔 40 ms。断连 9 秒或会话累计 240 秒撤销。实体操作、失焦、进入后台和音量变化撤销剩余按键和诊断。测试片禁用音轨，音量额外置零的对象仅限诊断播放器，严禁修改系统媒体音量。

## 3.2.5 空闲调度

~~~powershell
python -B tools/tv_lab.py enqueue update bundled --device $tv
.\tools\install-tv-lab.ps1 -Device $tv
python -B tools/tv_lab.py tick --device $tv
~~~

Windows 计划任务 Ghosten TV - Isolated Lab 在登录用户权限下每五分钟领取一个后台任务。无任务不访问 TV，不唤醒电脑或电视，不开启 ADB 连接。重启后队列保存在本机 SQLite，需已有授权传输。任务按设备、类型、制品摘要去重。终端错误不自动重试，异常退出后不重播操作。临时阻塞最多检查 2016 次。取消只影响等待项。任务输出中不保存 ADB 地址。原生安装与轮询独立，电脑下线时原有电视更新助手仍按自身计划执行。

| 任务 | 可运行条件 |
| --- | --- |
| update | 目标摘要匹配时仅确认。只在真实待机下请求现有 JobScheduler 空闲任务。助手再次校验系统不交互且无媒体活动，安装结果以两个 base.apk 的摘要为准。 |
| bundled 或 standalone | 只在对应签名制品已经核对、亮屏 Ghosten 前台且空闲时运行离屏自检。两者独立选择，不互相自动切换。 |
| featured、shelf、vod、focus、films、episodes、compare | 必须已有专用前台测试窗口和正确的起始焦点。每轮只运行一个指定任务，后台计划永不领取。 |
| cache、online、recover、controlled | 同样要求专用窗口。只使用已暂存的公开样片，禁止改用户进度。收到取消后停止播放，禁止用全局返回键。 |

守卫要求媒体流已为 0、连续 120 秒没有用户输入、无其他播放或暂停会话、无音频焦点占用和实际录音、可用内存至少 448 MiB、采样 CPU 使用率不超过 85%。只识别系统 UID 1000 的常驻 HOTWORD 标记，不访问录音数据。缺字段、离线、其他前台、身份或输入变化时停止。系统资源阈值是保守准入条件，不能保证任何时刻零资源开销。未知机型与固件需要先核对输出格式。

## 3.2.6 报告与回归

~~~powershell
python -B tools/tv_lab.py enqueue featured --device $tv
# 已获准使用前台，电视空闲，人工确认是首页主操作后，指定上一步返回的任务编号
python -B tools/tv_lab.py tick --device $tv --reserved 3
python -B tools/trial_report.py --source pc --module lab --hours 24
~~~

--reserved 不可绕过任何设备检查。老采样工具需显式提供 --reserved，缺少时直接退出。保留原始 SurfaceFlinger 时间、逐键帧间隔、最长帧与空样本，另生成 frames.md。派发时间 dispatch_ms 为应用收到诊断指令的设备 uptime，与历史物理输入 activity_ms 分开。captured 只说明采样已完成，按每个场景 60 FPS 另行判定。真实麦克风、专用 HDR 片源及长时间硬件负载测试不加入后台无人值守任务。

关键事件复用[滚动日志](../v297/PROTOCOL.md)，详见[PC 字典](../v297/services.md)与[电视字典](../v297/android.md)。变更后按 [AGENTS.md](../../../AGENTS.md) 完成回归。禁止把排队、下载、成功安装、渲染自检、真实上屏和实播互相代替。
