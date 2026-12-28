# Ghosten 客厅版电脑服务

2.7.6 使用[千问和豆包实时语音](../../docs/living/v276/SPEC.md)，默认千问，仅在明确指令下切换。会话选择与月度预算用 `python -B voice_config.py` 查询。[Codex 用量](CODEX_USAGE.md)单独统计。

电视始终主动连接电脑。片名整理在后台处理，PC 保存配对信息，片库主副本留在电视。电脑关机时，电视仍可使用已有命名索引、导入新目录及清理已移出「来自：分享」的目录。所有整理操作都不重命名或删除网盘文件。

## 3.6.0 服务隔离

参阅[运行与发布约定](../../docs/living/v360/SPEC.md)。本机管理状态中的 `durable36` 表示加密队列可用，`queuedWrites` 只统计待交付的已批准动作。基于当前配对和原有授权工作。电视离线时，已确认的收片可先提交一批，24 小时内按序交付。收片回执不明时先核对原任务。没有审核或转存权限的 MCP 工具仍然只读。

群晖公开镜像使用独立只读 HTTPS 进程，电脑发布线程只复制校验过的公开目录。没有部署镜像时不建立标志文件，继续使用现有媒体服务。安装过程不修改网盘、备份和模型权限。

## 3.0.6 家庭夸克搜索

[运行边界与验证](../../docs/living/v300/SPEC.md)。使用 [PanSou](https://github.com/fish2018/pansou/tree/221665fb2c9279f22af4684ea2d8c0c331eac1cc) 的固定版本。Windows 上从本目录构建，在独立干净的源码副本检出下面的版本。保留旁边的 MIT 许可证。

~~~powershell
git clone https://github.com/fish2018/pansou.git "$env:TEMP\ghosten-pan-source"
git -C "$env:TEMP\ghosten-pan-source" checkout --detach 221665fb2c9279f22af4684ea2d8c0c331eac1cc
$env:GOTOOLCHAIN='go1.25.11'
python -B build_pansou.py "$env:TEMP\ghosten-pan-source" "$env:LOCALAPPDATA\GhostenTV\living-agent-v1\pansou.exe"
~~~

构建脚本在临时副本中裁剪插件，校验 Go 模块，使用标准输入输出调用搜索路由，不启动 HTTP 服务。使用正常方式重启电脑端电视助手后检查 agent.py status 的 pan30 和 rescue29。主机只下发能力标志，无需电视知道可执行文件路径。每次任务独立工作目录，只检索夸克，最长 10 秒，单授权同时至多 2 个。内存缓存最多 24 条，命中保留 10 分钟，空结果保留 45 秒。配对撤销需清理任务和缓存。程序缺失时保留普通搜索及已授权的模型兜底。

## 2.9.2 一次性找夸克版本

在电视上明确要求“找一个夸克版”会触发[按需找源](follow_skills/ghosten-source-rescue/SKILL.md)。卡顿本身不会启动 Codex。普通搜索、继续播放和每日追更保持独立。电视要在已配对的成人档案中开启联网，电脑需有可用的 Codex 及 identify、metadata、management、titles、importShares 授权。代理状态中的 rescue29 表示此通道可用。本地 CLI 和管理端口没有该操作。

电视先在本机将用户的原话和当前作品对应，语音模型的 screen 工具无参数。影片的季、集均为 0，剧集两者均须大于 0，已有播放线路也能请求。已验证过的同名同年同季追剧来源优先交电视复查。找不到时，前台独立队列不等待每日任务结束，最多同时执行两次查询，最多四个未完成请求。公开查询只提供片名、年份和季集，单次上限 120 秒。可通过 `python -B codex_usage.py --task rescue` 查询用量。公开检索失败或超时可重新发起，服务重启后只恢复尚未完成的任务。

- 配对电视通过双向 TLS 调用 `POST /v1/rescue/start`。相同目标的同类请求去重。poll 一次交付一个候选，电视核对目录、年份、具体季集或电影正片后通过 ack 反馈。确定失效、缺集或目录不匹配才会尝试另一个候选。pending 只查询同一次转存。账号不可用、空间不足、回执不明即停止。cancel 会停止后续查询，不能撤销已提交的网盘操作。
- 只查请求绝不发起转存。10 分钟内再次明确要求保存时，新的保存任务可以沿用刚核验过的同一作品版本，仍须由电视再次核对。候选只在该用户配对目录内以加密载荷暂存，最长 24 小时。撤权会清除候选及片名，可能已写入的任务保留限时去重记录。请勿复制或共享配对目录。
- 保存成功、已核验目录、已建立索引、可读取媒体、实际播放是不同证据。只有索引中确有转存目标且媒体探测通过才向电视本地返回播放校验值，此值不传给 Codex。真实播放仍由电视判定。
- 家庭缓存连接信息仅通过 `GET /v1/cache/profile` 交给配对电视。用户私有服务目录下的 cache-profile.json 必须对应当前配对、内网地址和合法单一证书。缺少配置或授权时跳过。严禁将该文件复制到发布包、仓库或排障日志。

## 3.5.5 统一找片

参考[协议与接入](../../docs/living/v355/SPEC.md)。本机服务的 movies35 为真，才可使用新版找片。已配对成人需同时具备 identify、metadata、titles。按题材、演员、剧情、别名和首字母共用一个公开索引。优先查本机数据，必要时再查固定公开资料站，只有证据仍不足时进入一次受限 Codex 核验。查缺集和版本另需管理读取授权，任何找片动作都不会授权转存或播放。

电视专用目录 [inbox](inbox/AGENTS.md) 提供七个技能。可使用 stdio MCP 或同一套 CLI 参数。授权范围未改变。
### 在本机配置或轮换 TMDB

使用运行客厅服务的 Windows 账户，从项目根目录运行下面的命令。按提示输入 API 读访问令牌，输入时不回显。无需再输入 API 密钥。

```powershell
& "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe" -B .\tools\living_agent\tmdb_config.py
```

脚本先用一部已知电影核对接口和 IMDb 编号，验证成功后才将令牌用当前用户的 Windows DPAPI 加密，原子写入服务数据目录的 `tmdb.dpapi`。验证失败会保留原文件。3.5.5 的找片与探索共用此配置。旧版家庭常驻服务需随电视配套升级。进程中显式设置的 `TMDB_READ_TOKEN` 优先于加密文件，空值表示停用。凭据缺失或无法解密时跳过该站。不要将令牌写进命令行参数、技能、配置样例、日志或电视安装包。

## 2.7.1 每日 Codex 追剧

[任务规格](../../docs/living/v256/SPEC.md) · [总控](follow_skills/ghosten-follow-daily/SKILL.md) · [查找](follow_skills/ghosten-quark-discover/SKILL.md) · [核验](follow_skills/ghosten-quark-verify/SKILL.md)

先完成电视配对并授权分享转存，当前 Windows 用户登录本机 Codex，使用 PowerShell 7 在仓库根目录运行。安装脚本同时注册独立的 07:40 资料刷新。已安装时日常只需查看状态。

```powershell
.\tools\living_agent\install_daily.ps1 -Scope follow -At 18:30
$python = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
& $python -B -X utf8 tools/living_agent/daily.py status
Get-ScheduledTaskInfo -TaskName 'Ghosten TV - Codex Follow'
```

将 status 改为 preview 可仅做实时查询，不入队。改为 run 会按授权范围执行，同日只补查新增或改变的缺口，已查完的目标不重复。等待电视时检查客厅版是否在已授权成员下打开并空闲。scope_counts 是最近同步的缺口数，runs 记录日期、状态、检查量和候选量，checks_today 按本日最新检索结论计数，receipts 汇总仍保留的历史电视回执。旧回执不能覆盖今日结论。查看计划任务退出码的同时应确认回执。停用调度用 `Disable-ScheduledTask -TaskName 'Ghosten TV - Codex Follow'`，已入队任务需在电视取消相应追剧或撤回授权。

### 追剧范围、断点与日报

- 每日常规扫描完成后，电视上报的新增追剧缺口由电脑服务合并等待 20 秒，再用同一组技能增量检查。新增“最近观看”或“片库”记录不会触发补查。由仅核验转为明确追剧的缺口可以重新检查。上一轮为空也记为已扫描。停用计划任务不改变当日已完成记录，若要立即停用自动转存，应撤回转存授权或在电视取消追剧。
- 每部剧优先查最新集，另可补一处旧缺口。资料不足时查下一集是否已播，不能把全剧总集数当作上线进度。每次最多 120 个目标，先排新集。查找每批四个目标。`preview` 不记账，`run` 同日重跑跳过成功查完的目标，包括未播和没有匹配。中断后保留两小时运行锁。
- 只有当前成员明确追剧的作品允许自动转存。`recent` 和 `library` 仅扩展查询范围，其余作品只核对文件。取消追剧后，电视在下一次交互时清理本机已存线索。转存前再复核成员和追剧状态。手工整包转存继续使用专属收片会话。
- 近 7 天快照允许离线检索。建索引且媒体探测通过时，PC 单独加密保存对应分享引用，按授权、成员、作品、年份与季匹配，30 天过期。模型拿不到旧链接或提取码。优先让电视复核原分享，共享等待上限 25 秒。未命中可补一个公开候选，每个缺口最多两条。账号异常或容量不足停止当日排队。写入结果不明、等待转存和已转存的目标禁止切源重写。
- 在专属收片会话工作目录运行 `& $python -B -X utf8 ..\daily.py brief`，追加 --day YYYY-MM-DD 指定日期，默认查看最近有记录一天的逐集原因、候选数量与电视回执。隐藏链接、账号、凭据及内部编号。其他会话用 `status` 查看统计。日报最多保留 30 天。撤销授权同时清理可解密的追剧记录，保留防重复写入标记。
- 只有 `played` 说明实际播放已出画。Android 在准确的私有文件播放前挂接 Media3 首帧监听，跳转后重计，前进至少 500 毫秒并通过播放器进度校验后，电视下次同步仅送原任务随机编号。电脑只接受仍在追剧的同授权 `indexed` 记录。媒体探测成功、播放了另一版本、手动标看过均不能充当实播证据。尚未回传的播放证据在电视进程退出后可能丢失。

## 2.4 片库诊断

已授权片名可见时，`works.list` 和 `work.inspect` 会报告封面、背景、简介是否有资料，`recorded` 返回本机已收录的去重正片数，`episodeTotal` 和 `episodeUpdated` 来自匹配的公开资料。字段缺失表示未知。用 `variants.list` 核对同一集有几个版本。图片字段只反映是否有可用地址，实际解码情况需在电视上确认。

`artState` 区分内置资料、线上命中、未匹配、重试、同名、手动隐藏等情况，`candidateCount` 为可选候选数。关闭片名权限时不返回这些新增字段。诊断不需要发送网盘路径、图片地址或登录信息。电脑端和电视端均兼容上一版协议。

片名可见时，`library.summary` 还提供 `exclusions` 分类计数。以 `leaf_`、`folder_` 开头及 `other` 的项是互斥原因，其余项用于检查范围表达式，可能相互重叠。分类只能说明命中了哪条规则，不能据此认定内容是花絮或正片。

## 首次部署

在 Windows 登录用户的 PowerShell 终端进入本目录，使用 Python 3.11 或更高版本、已登录的 Codex CLI 和已授权的 Android SDK adb。核对电视当前成人成员的实际名称。将以下示例参数替换为家庭网卡 IPv4、ADB 设备序列号和成人成员名。

```powershell
.\install.ps1 -HomeAddress 192.168.1.10 -Serial 192.168.1.25:5555 -Owner 家庭 -Management
```

脚本创建用户专用虚拟环境、配对、设置权限、通过用户启动目录的快捷方式自动启动电脑服务。源码和仓库内的 [片名协议文件](../../docs/living/v154/protocol) 需保留在原路径。脚本不会修改全局 Codex 配置、Agent Bridge 或 Windows 防火墙。维护已有配对时使用 `-ExistingPair` 且不带授权开关，可保留当前权限。显式指定任一授权开关将整套替换，请列全要保留的权限。需要全部关闭时运行 `agent.py allow`。决定授权前请了解各项作用。

| 安装参数 | 允许的操作 |
| --- | --- |
| 新配对无授权参数 | 仅允许配对和查询能力，不允许任何内容处理 |
| -Management | 允许电脑管理片库。列表默认只给不透明引用、修订和计数，写操作需在 PC 再次确认 |
| -Titles | 与 -Management 同用。允许管理工具读取脱敏标题、建议、待处理线索和观看状态。通过云端 Codex 交互时这些数据可能外发 |
| -Identify | 明确允许把疑难片名、必要父级提示、候选名和邻集标签交给电脑上的云端 Codex 识别，会消耗模型额度 |
| -AutoApply | 与 -Identify 同用。仅允许电视通过本地校验的可靠结果自动应用。谐音、形近和季集变化需要本地证据，冲突留待复核 |
| -Metadata | 允许该配对档案按需向 360 影视、豆瓣、TVmaze、Wikidata 和已配置的 TMDB 查公开影视资料。独立开关，旧配对默认关闭，CLI 参数为 --metadata。未授权时仅使用固定公共片单本地匹配，不向资料服务发片名。联网取图会请求对应的图片 URL |
| -ImportShares | 允许专属会话在片主授权下，收到官方夸克链接或分享消息即提交转存。此操作会在网盘新增目录和文件，MCP 没有转存工具 |

单机固定一个成人成员。通过 ADB 的 shell 专属 ContentProvider 一次性投递电视证书和私钥，再核对 grantRef。私钥不出现在命令参数、日志、公共目录或 PC 服务配置。配对后可以断开 ADB。默认端口为家庭网卡 TCP 17854，电脑管理端只监听 127.0.0.1 TCP 17855。需要时仅在专用家庭网络为指定 Python 进程放行所在子网的 17854。mDNS 使用 UDP 5353。不要向公网映射端口。

服务绑定初始网卡和子网，支持同一子网内地址变化，通过 mDNS 宣告随机主机名。证书签名根按配对重新生成，期限 730 天，不写系统信任库。电脑端只保留服务器和本机管理凭据，Windows 下用当前用户目录 ACL 隔离。凭据与仅含摘要、随机作业号和时间戳的用量记录位于 `%LOCALAPPDATA%\GhostenTV\living-agent-v1`，不要分享这个目录。入口首次授权、撤销时使用 ADB，普通电视请求只走双向 TLS。

## 单独管理

```powershell
$py = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
& $py -X utf8 -B .\agent.py status
& $py -X utf8 -B .\agent.py request library.summary
& $py -X utf8 -B .\agent.py request issues.list
& $py -X utf8 -B .\agent.py request works.list
```

- `status` 中的 lastSeen 为上次电视请求的 UTC 秒。0 表示服务本次启动后尚未收到请求。available 表示本机 CLI 支持所需参数，不代表网络或模型额度可用。
- `allow` 每次**替换整套权限**。例如 `agent.py allow --management --titles` 仅允许 PC 管理和明细，停止后台云端识别和单片导入。无参数的 `agent.py allow` 关闭所有权限。变化后丢弃未执行的命令与未提交的 AI 结果，已发送给云端的数据无法保证撤回。
- `agent.py request name.propose --target f_实例 --rev r_实例 --args '{"title":"长安夜雪","season":1,"episode":9}'` 以查询返回的当前 ref 和 rev 为准。其他写命令同样先产生 pending_review。PowerShell 7 传入 JSON 参数时请保留内部双引号。
- 在交互式终端运行 `agent.py preview c_实例` 和 `agent.py approve c_实例` 核对并手动输入 YES，或 `agent.py reject c_实例` 拒绝。MCP 没有审批能力。用 `agent.py result c_实例` 查询，只有 applied 表示电视已执行。通过 `changes.undo` 和此前返回的 batchId 提出撤销请求。
- 命令排队和结果各最多保留 5 分钟。关机、切换成员、儿童档案或权限不符时不会越权处理。过期命令须重新查询再提交。电视端依旧进行修订和授权校验。
- 手动配对用 `agent.py init --host <电脑IPv4> --owner <成员名> --adb <设备> --adb-bin <ADB路径>`，然后运行 `agent.py allow` 加所需参数，再以前台 `agent.py serve` 启动。仅离线调试时可用 `--out` 代替 `--adb`，该文件含电视私钥，必须仅写到用户专属安全目录并在导入后及时移除。
- `agent.py stop` 停止运行实例，保留配对。`agent.py revoke --adb <设备>` 使当前配对失效并清除电视端凭据。仅本地吊销可省略 --adb。运行 `.\install.ps1 -Uninstall -Serial <设备>` 移除开机启动并吊销。

## 识别与本机 MCP

后台使用 [Codex 非交互执行](https://developers.openai.com/codex/noninteractive/) 的独立临时只读工作目录、stdin JSON、结构化输出、禁用审批与多项工具开关。只发送过滤后的必要字段。不接收 URL、账号、凭证、路径、授权信息、任意 CLI 参数或用户提示词。程序验证本机 [工具开关](https://developers.openai.com/codex/config-reference/)，复查每个结果的引用、修订、候选与季集关系。返回中若出现工具调用事件则拒绝整批。运行账户仍是当前 Windows 用户，权限限制与数据过滤不能代替操作系统隔离。

后台片名整理同一时间一个模型任务，最长 90 秒。电视每批最多 16 项，协议上限 32 项。两次任务启动至少间隔 20 秒，连续失败会等待 1、2、4、8、15 分钟再接受新任务。remaining 为可以立即启动的任务数，取 0 或 1，retryAfterSeconds 为剩余等待秒数。无固定日批次上限，将持续消耗已授权模型额度。模型返回内容只保存在内存，确认或超时清除。相同作业号重复投递不重复调用，服务重启后若只剩摘要则返回 expired。回执丢失时请先核对任务状态，避免产生重复模型费用。

交互式 Codex 可通过 [stdio MCP](https://developers.openai.com/codex/mcp/) 启动上述虚拟环境的 python.exe，参数为 `-X utf8 -B <本目录的绝对路径>\agent.py mcp`。不需要改系统全局配置。独立会话 [inbox](inbox/AGENTS.md) 还可使用同一套本机 CLI。工具只开放固定的片库业务操作，绝不将任意工具调用透传给电视。字幕、文件名、标题和模型回复都作为不可信数据处理。

## 检查 1.5.5

- `library.summary` 返回 accounts 数组，slot 从 0 开始，按当前配对档案顺序列出，folders、files 为本机缓存计数。state 区分 ready、pending、missing、expired、retry。仅按当前授权的「来自：分享」一级目录统计。privateWorks 按合并后的作品计数，posters、backdrops 和 details 表示存在图片地址或简介的作品数，不保证图片下载成功。
- `changes.list` 按最近顺序返回可撤销自动变更的 batchId，标题仍需 Titles 权限。使用 `agent.py request changes.undo --args '{"batchId":"b_实例"}'` 发起撤销，按上文审批。仅可撤销修订仍匹配的变更。历史按文件保留最近 500 条，最长 7 天。
- 更新助手独立于导入。对本机已配对的电视执行 `standby_154.py --install-only --adb <adb.exe路径> --serial <已连接设备>` 会创建一次性记录，仅在待机时请求助手执行原有任务。最长 24 小时，最多对每种已装版本组合请求三次。不会配对或转存，亮屏时不会启动应用或操作遥控器。

## 专属收片会话

在 Agent Bridge 的「Ghosten 电视片库」继续对话。工作目录为 [inbox](inbox/AGENTS.md)。Codex 按当前线程编号加载本机 `inbox/.sessions/<线程编号>/ghosten-quark-inbox/SKILL.md`，接收器再次校验线程编号和工作目录。这里没有全局安装，也没有注册仓库级技能。新会话不会继承收片授权。私有目录不纳入 Git，迁移设备或更换会话须重新绑定。同一 Windows 用户仍可能直接访问这些文件。

[收片规则及回执说明](../../docs/living/v154/verification.md) · `intake.py` 提供底层的 UTF-8 消息解析和顺序派发，默认只预览。`--framed` 交互时关闭输入回显，等待 ready-for-input 后传入正文及独立结束行 `.END-GHOSTEN`。缺少结束行或收到 EOF 时丢弃不完整输入。传输日志只记按账号及分享编号计算的摘要、状态和任务引用。片主在聊天里发出的原文仍遵循该会话自身的历史记录设置。

## 当前版本的后台部署

可选的一次性进程 `standby_154.py`，仅在已授权的本机 ADB 连接上运行，不打开电视界面。屏幕使用中只读版本和电源状态。待机时让系统调度已注册的更新任务，仍由助手检查屏幕、音频和自动更新权限。如需用户确认，助手放弃自动安装。助手和客厅版分两步更新。安装包版本和 SHA-256 都匹配后，才通过后台配对接口初始化电脑服务。已有配对不会被替换。

等待期间，分享只保存在进程内存中。等家庭成员正常进入 Ghosten 首页或影视库并空闲、电脑收到有效心跳，才顺序发给电视。等待期限共 24 小时。电脑重启会丢弃本次未发送的队列，电视助手自身的周期检查仍保留。进程状态文件 `%LOCALAPPDATA%\GhostenTV\standby-154.json` 不含链接、片名或凭据。verified 和 paired 分别代表两个包都已通过校验、配对服务已部署。finished 仅指本批处理结束，成功数量看 counts 下的 indexed 和 saved。indexed 表示保存且已收录视频，saved 表示已保存但未收录可播放视频。出现 account_unavailable 或 no_space 时保留进度并停批。恢复授权或释放空间后再投递原消息，已完成项按账号和分享摘要去重。Windows 短暂锁定回执文件时只重试本机写入，不重发网盘请求。

本机本轮实际采用亮屏打开助手、等待自动升级的方式。初次待机任务遇到 Windows 状态文件锁定，中断时未提交任何分享。确认设备后已完成配对并从原消息恢复批次。[本机实测记录](../../docs/living/v154/verification.md)包含版本和验证结果。

## 验证范围

```powershell
& $py -X utf8 -B -m unittest -v test_agent test_intake test_standby
& $py -X utf8 -B ..\..\docs\living\v154\protocol\validate.py
```

本机回环集成测试用临时证书和合成数据，覆盖双向 TLS、管理隔离、错误证书、权限、预算、取消、过期、重启去重、输入脱敏、模型异常、MCP、转存白名单和空间不足。它们不访问真实账号。另用 codex-cli 0.179.0 在云端运行协议的 4 个合成条目，四条均符合本地结果约束，实测一次耗时 24.3 秒。首次试验未继承系统代理而超时，运行实现已保留必要的代理环境变量。单次测试不代表持续时延、真实片名准确率或设备性能。
