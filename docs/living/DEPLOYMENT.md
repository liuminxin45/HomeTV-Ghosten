# Ghosten 客厅版部署手册

先按[根目录 README](../../README.md)用 `-Portable` 构建，单独安装并验收电视。以下按功能选做。Windows 示例从项目根目录执行，使用运行服务的同一个普通用户。安装脚本按绝对路径创建启动项，请把仓库放在准备长期保留的位置。所有地址、目录和版本号都是示例或原部署的记录。

## 1. 电脑与电视配对

| 流向 | 默认端口 | 身份与用途 |
| --- | --- | --- |
| 电视 → Windows | TCP 17854 | 双向 TLS。配对网卡、家庭子网和客户端凭据共同限制访问 |
| 本机脚本 → Windows | TCP 17855 | 管理通道仅监听 `127.0.0.1`，与电视端口分开 |
| 家庭网卡 | UDP 5353 | mDNS 服务 `_ghosten._tcp.local.`，供同一网段的地址重发现 |
| 电视 → NAS | TCP 18766 和可选的 18767 | 媒体缓存 HTTPS、可选公共索引。证书和能力按服务校验 |
| 更新助手 → 更新站点 | TCP 18765 | 私有 LAN HTTP，只取预设清单和包。须验证包名、版本、摘要和签名 |

无需暴露公网端口。勿把 PC 管理、ADB 或 Clash 代理转发到公网。配对步骤见 [README](../../README.md#services)。`install.ps1` 创建 `%LOCALAPPDATA%\GhostenTV\agent-venv`，运行 `agent.py serve`。私有状态位于 `%LOCALAPPDATA%\GhostenTV\living-agent-v1`。仅授权当前用户。配对服务使用的 Python 环境与构建用的 `.venv` 分离。

### 调整权限

先查 `status`，确认实际需要。新配对的 `-Owner` 与电视当前成人档案一致。已有配对维护时，`-ExistingPair` 单独使用保留权限，显式传入任何授权开关会**替换全部权限**。下例会启用增强找片和语音所需四项，同时关闭其他权限。须经使用者同意再运行。

```powershell
$agent = (Resolve-Path .\tools\living_agent).Path
$py = "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe"
& $py -B -X utf8 "$agent\agent.py" status
& "$agent\install.ps1" -ExistingPair -Management -Titles -Metadata -Identify
& $py -B -X utf8 "$agent\agent.py" status
& $py -B -X utf8 "$agent\agent.py" request library.summary
```

- `-Management` 允许管理请求，`-Titles` 允许读取标题等资料，二者配合。`-Metadata` 允许公开资料查询，`-Identify` 可向已登录的云端 Codex 提交疑难片名。服务对高级找片检查 `movies35`，语音还需 `voice275`。先在当前成员下打开电视应用再核对 `lastSeen` 与查询结果。
- `-AutoApply` 需 `-Identify`，只应用电视本地校验通过的整理建议。`-ImportShares` 允许已授权的夸克转存，可能写入云盘。添加任何开关都要同时列出全部需保留的权限。勿默认开启写入或执行演示链接。
- `agent.py allow` 不带权限时关闭全部授权。`agent.py stop` 请求正常停止。确认进程退出后，调试可用 `& $py -B -X utf8 "$agent\agent.py" serve` 前台运行。卸载与撤销用 `.\tools\living_agent\install.ps1 -Uninstall -Serial $tv`，其中 `$tv` 是已授权序列号。另行处理已启用的追剧计划和 NAS 凭据。

## 2. 按功能录入 API

保留上一节的 `$py`、`$agent`。每条命令只在需要该功能时运行。敏感值在本人电脑的交互终端按提示输入。禁用终端录制和命令回显抓取。服务使用 Windows DPAPI 保护对应密钥，不能把加密文件当作其他机器可用的配置。

```powershell
# TMDB 读令牌，验证通过后原子保存
& $py -B -X utf8 "$agent\tmdb_config.py"

# 实时语音，先配置再选择。预算为本地月度估算，示例 30 元
& $py -B -X utf8 "$agent\voice_config.py" --set-key qwen
& $py -B -X utf8 "$agent\voice_config.py" --provider qwen --budget 30
& $py -B -X utf8 "$agent\voice_config.py"

# 仅在需要切换时运行下面两条
& $py -B -X utf8 "$agent\voice_config.py" --set-key doubao
& $py -B -X utf8 "$agent\voice_config.py" --provider doubao

# YouTube，输入 Google 下载的电视客户端 JSON 的本机路径
$client = Read-Host '本机 OAuth 文件完整路径'
& $py -B -X utf8 "$agent\youtube_gateway.py" --import-client "$client"
& $py -B -X utf8 "$agent\youtube_gateway.py"
```

| 功能 | 成功判据与常见问题 |
| --- | --- |
| TMDB | 工具在线核对电影与 IMDb ID 成功后才保存。服务进程里的 `TMDB_READ_TOKEN` 优先于加密文件，空字符串会禁用该站。检查服务启动环境，别把令牌写进 Git |
| 语音 | `configured` 代表选定服务已有材料，实际接入需有模型权限、网络可达与麦克风授权。等待新话轮再测试。`setup_qwen.py` 可做千问连接核验。账本见[语音](../../tools/living_agent/VOICE_HISTORY.md)与 [Codex 用量](../../tools/living_agent/CODEX_USAGE.md) |
| YouTube | 只接受 `installed` 客户端，含 `client_id` 与 `client_secret`。可选访客密钥在顶层 `api_key`。需 `configured=true`，电视再用设备码授权，分别验证列表、登录和可嵌入视频。支持的 Clash for Windows 配置为单个 `clash-win64.exe`、Rule 模式、`127.0.0.1:7890` 混合端口、回环控制器、`allow-lan: false`、可核验的手选代理节点。仅开同端口的其他代理不满足检查。见 [YouTube 规格](v399/SPEC.md) |
| 网易云、哔哩哔哩、夸克 | 用户在电视确认对应平台授权。网易云手机触控要求可信同一局域网，手机扫码后还需核对两端四位数并在电视确认。触控连接与账号登录分别验收。平台拒绝授权时保留原有账号，不代填、不抓取登录材料 |

## 3. Codex、会话工具与每日任务

`tools/living_agent/provider.py` 在 Windows 查找当前账户 PATH 中可用的 `codex.exe`。确认已由用户登录，`Get-Command codex.exe` 可定位，`codex exec --help` 与 `codex features list` 具备适配器要求的隔离功能。仅有命令脚本或不支持所需参数时，相关任务可能不可用。CLI 与语音 API 独立计费。不要把聊天里发过的密钥当成项目默认值。

- PC 管理可选用 stdio MCP。程序填 `$py` 的绝对路径，参数逐项填 `-X`、`utf8`、`-B`、`<项目绝对路径>\tools\living_agent\agent.py`、`mcp`。MCP 无转存工具。写操作遵循[管理文档](../../tools/living_agent/README.md)的预览与批准流程。
- 可把 [inbox](../../tools/living_agent/inbox/AGENTS.md) 设为独立会话工作目录。普通只读技能随仓库提供。原机 `.sessions` 内的私有收片技能与 `.codex/config.toml` 不分发。新环境需按使用者授权重新配置专属会话。未绑定时不转存。`intake.py` 默认只预览。即使任务入队，也必须等到绑定成员的电视回执，再核对云盘和索引。
- 追剧前先手动验证电视与 PC 同步、明确追剧标记及服务授权。需要本机检索工具时按 [PC 文档](../../tools/living_agent/README.md) 的固定提交编译 PanSou，保留许可证。先运行 `& $py -B -X utf8 "$agent\daily.py" status`。`preview` 会进行外部查询，可能消耗用量。
- 经同意运行 `.\tools\living_agent\install_daily.ps1 -Scope follow -At '18:30'`。脚本同时配置追剧和海报计划，需保留其 Python、Codex、脚本路径和登录用户环境。核对 `Ghosten TV - Codex Follow`、`Ghosten TV - Artwork` 两个任务。用 `daily.py brief` 查看逐日结论。关闭调度后还需在电视取消追剧或撤销转存授权才能阻止后续已授权动作。

## 4. 可选群晖缓存

媒体缓存通过电视直连 NAS 工作。没有缓存需求时可以完全跳过。按[存储设计](v310/SPEC.md)和[缓存服务说明](../../tools/living_cache/README.md)为自己规划容量。盘号、挂载点和可用空间必须从实际 NAS 核实。保留原有备份、快照与服务，勿将已有媒体目录当缓存。

1. 当前 `provision.py`、`nas_cache.py` 的地址校验限定 **192.168.0.0/24**。同一子网可传自己的固定地址。其他网段应先同步调整这两处的子网校验、测试和需要启用的独立服务限制，重新验证再部署。勿直接放开来源校验。
2. 服务需要 `-Identify -Metadata` 和有效电视配对。在 PC 上生成一套独立材料。`--host` 必须与 NAS 实际固定 IPv4 一致。更换地址、撤销授权或密钥泄露时按缓存文档重新制备并撤下旧材料。

```powershell
$stage = Join-Path $env:LOCALAPPDATA 'GhostenTV\nas-media-29'
$nas = Read-Host 'NAS 固定地址，例如 192.168.0.50'
& $py -I -B .\tools\living_cache\provision.py --root "$stage" --host $nas --port 18766
```

3. NAS 安装支持 TLS 的 Python 3.8+。用独立非管理员账号，在已确认的真实挂载卷下创建 `GhostenMedia/engine` 和 `GhostenMedia/runtime`，由服务账号持有，私有目录权限 0700。将 `tools/living_cache/nas_cache.py`、`tools/trial_log.py` 放入 `engine`。经安全通道仅将 `$stage` 内的 `server.crt`、`server.key`、`token.txt` 放入 `runtime`，文件权限 0600。PC 的 `cache-profile.json` 保留在 PC，仅由配对通道交付电视。
4. 用该账号运行下面的命令。示例假设已确认挂载为 `/volume2`，NAS 为 `192.168.0.50`。示例配额 1024 GiB、保留 512 GiB、限速 8 MiB/s，需按磁盘实际空间调整。绑定媒体卷模式强制 `--root` 为 `<挂载卷>/GhostenMedia/runtime`。确认成功后才配置 DSM 开机任务。

```sh
python3 -I -B /volume2/GhostenMedia/engine/nas_cache.py \
  --root /volume2/GhostenMedia/runtime --media-volume /volume2 \
  --bind 192.168.0.50 --port 18766 \
  --quota-gib 1024 --reserve-gib 512 --rate-mib 8
```

5. 用获准缓存的测试内容，分别验证排队、局域网读取、播放期间租约、网络中断和在线回退。仅在有空间缺口时按旧作品整部回收，保护正在使用的条目。清理边界限于服务管理的缓存。不要把大盘策略直接用于另一块盘。若同时需要 18767 公共资料镜像，单独配置 [PC 镜像目录](../../tools/living_agent/catalogue_mirror.py)和 [NAS 只读服务](../../tools/living_cache/public_catalogue.py)，按[服务边界](v360/SPEC.md)验证。默认关闭即可。

## 5. 可选更新通道

直接 ADB 或系统安装 APK 的新家庭可跳过本节。`companion` 是 Android 12（API 31）以上的独立更新助手。现有默认值绑定原部署，不是通用安装器。启用前请在自己的副本逐项改好并跑测试。

| 要核对的项目 | 所在文件 |
| --- | --- |
| 证书指纹 | [Packages.kt](../../companion/app/src/main/java/local/hometv/Packages.kt) 的 SELF、LIVING 与 [serve.py](../../companion/serve.py) 的 ASSISTANT、LIVING 需要匹配自己签发的两个 APK。保留官方 PLAYER 的签名约束。可用 `apksigner verify --print-certs` 读取公开指纹 |
| 更新来源和访问范围 | `Packages.kt` 的 `UPDATE_ORIGIN`、[HTTP 白名单](../../companion/app/src/main/res/xml/network_security.xml)、[nas_feed.py](../../companion/nas_feed.py) 的监听与子网、`serve.py` 的开发站点及对应测试。生产发布包只通过受信任的内网传输 |
| 工具链 | [companion/build.ps1](../../companion/build.ps1) 和 `companion/serve.py` 默认读取 `%LOCALAPPDATA%\HomeTV` 下的 JDK 17、Gradle 8.10.2、SDK 及 Build Tools 35.0.0，需同步改为自己的实际路径。另装 `platforms;android-35` |
| 构建号与包 | 助手 `local.hometv` 和客厅版 `local.ghosten.living` 各自单调递增。助手内嵌客厅 APK。验证脚本另需经核实的上游原签名 `com.ghosten.player` 电视 APK。两个自建 APK 不可冒充官方包 |

下例只构建本地助手并验证，不发布。填入官方包的绝对路径。使用者必须先按已安装版本决定自己的版本号。历史[助手说明](../../companion/README.md)的示例版本不代表设备当前版本。

```powershell
$living = (Resolve-Path '.\build\dist\Ghosten-Living-3.16.9-103.apk').Path
$official = Read-Host '官方原签名电视 APK 的绝对路径'
.\companion\build.ps1 -Version 1.2.101 -Code 20513 -Living "$living" -Player "$official" -LocalOnly
```

成功后检查 `companion/app/build/outputs/apk/release/app-release.apk`。勿省略 `-LocalOnly`，原脚本默认会尝试向既有共享发布。确需发布时，按 [companion/README.md](../../companion/README.md) 单独配置私有共享，运行 `publish_nas.py` 和 `nas_feed.py`，回读快照并核对外包、内嵌包和设备实装版本。需要系统确认时由机主操作。恢复服务器快照不等于已安装设备降级，修复版本应增加构建号。

## 6. 验收、故障定位和交接

- **依赖解析失败**。确认 Flutter 和 JDK 版本、Git 可访问性、代理与证书链。Python 包可使用自己信任的 HTTPS 镜像。不要关闭 TLS 验证。输出提示 AAR 摘要不符时重新取得固定版本，再用 `-ApiAar` 指向已核对的文件。
- **安装受限**。先确认目标序列号、可用 ABI、版本和证书。系统安装入口可能需要本地确认。不要清除应用数据来试错。`adb -s $tv shell dumpsys package local.ghosten.living` 可核对版本。只记录必要字段。
- **服务在运行但电视找不到**。检查同一成员、主机网卡、子网、mDNS、防火墙、`agent.py status` 中的授权开关和最近连接时间。`status` 只反映本机状态时，不足以证明电视可达。检查电视前台和有效请求回执。日志按[试运行协议](v297/PROTOCOL.md)分端滚动，只导出脱敏信息。
- **提交或发版前**。在新检出目录执行[本地验收](../../README.md#checks)，核对依赖和材料。上游 `.github/workflows/release.yml` 会响应 `v*` 标签，它没有接入本指南的私有客厅发布链。不要为普通代码提交创建发布标签。大部分历史验收附件只保留在原环境。
- **有配套升级排队时**。[activate_release.py](../../tools/living_agent/activate_release.py) 会检查 PC 脚本内容、授权与双包摘要。3.16.9 保留原配套字节。一个 Windows 文件占用的限次重试及两项测试放在[可选补丁](../../tools/patches/retry-nas-catalogue.patch)。仅在独立的新开发副本中用 `git apply --check tools/patches/retry-nas-catalogue.patch`，再按需要 `git apply tools/patches/retry-nas-catalogue.patch` 并重跑验证。不要在等待切换的旧工作树应用补丁或手改任务记录。
