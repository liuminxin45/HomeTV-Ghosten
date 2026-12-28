# Ghosten 客厅版

本仓库的 `hometv-tv` 分支在 [Ghosten Player](https://github.com/GhostenEditor/Ghosten-Player) `v2.4.7` 上开发，面向遥控器操作的 Android TV。当前客厅版为 **3.16.9（103）**。版本号以 [build-living.ps1](build-living.ps1) 的 `Version` 和 `Code` 为准。`pubspec.yaml` 的 `0.0.0` 是构建占位值。上游仓库没有本分支的客厅版入口。[上游原说明](README_UPSTREAM.md) · [English upstream README](README_EN.md) · [AGPL-3.0](LICENSE)

**首次使用只需构建和安装一个 APK。** 电视能独立运行，先用内置试映内容或自己有权访问的媒体验证遥控器和播放。无需填写 API 密钥、搭建服务器或开通云账号。需要资料检索、语音、自动追剧、YouTube 或弱网缓存时，再按下文逐项配对。

[从零构建](#build) · [安装和使用](#install) · [架构](#architecture) · [服务和 API](#services) · [自动化验收](#checks) · [部署手册](docs/living/DEPLOYMENT.md) · [开发约束](AGENTS.md)

<a id="build"></a>
## 从空目录构建客厅版

以下流程适用于 Windows x64 和 PowerShell 7。所有命令默认从仓库根目录运行。请将示例中的路径、地址和成员名换成本机值。拿到源码包时解压后进入包含 `build-living.ps1` 的目录，跳过克隆步骤。

```powershell
$repo = Read-Host '输入包含 hometv-tv 分支的仓库地址或本地 Git 仓库路径'
git clone --single-branch --branch hometv-tv "$repo" Ghosten-Living
Set-Location .\Ghosten-Living
git log -1 --oneline
Test-Path .\lib\main_living.dart
```

| 工具 | 本分支使用的版本和用途 |
| --- | --- |
| Git、Flutter | Flutter **3.32.8**，自带 Dart **3.8.1**。保留 `pubspec.lock`，部分插件由 Git 按提交获取 |
| Java、Gradle | JDK **17**。Flutter 生成 Gradle 启动文件，仓库指定 Gradle **8.10.2**、Android Gradle Plugin **8.7.3**、Kotlin **2.1.0** |
| Android SDK | Command-line Tools、platform-tools、Android API **36**、Build Tools **35.0.0**、NDK **27.0.12077973**、CMake **3.22.1**。编译更新助手另装 API **35** |
| Python | 以 **3.11** 验证。只打 APK 需要 `fonttools`。下列开发依赖还包含本地回归和可选服务所需的包 |

先通过 SDK Manager 安装工具。已安装的组件可以跳过。Windows 如报告插件需要符号链接，需要先启用开发人员模式。建议把项目放在短路径的 NTFS 目录。

```powershell
$env:JAVA_HOME = 'C:\Dev\jdk-17'
$env:ANDROID_HOME = "$env:LOCALAPPDATA\Android\Sdk"
$env:ANDROID_SDK_ROOT = $env:ANDROID_HOME
$env:FLUTTER_ROOT = 'C:\Dev\flutter'
$env:Path = "$env:FLUTTER_ROOT\bin;$env:JAVA_HOME\bin;$env:ANDROID_HOME\platform-tools;$env:ANDROID_HOME\cmdline-tools\latest\bin;$env:Path"

sdkmanager.bat "platform-tools" "platforms;android-36" "build-tools;35.0.0" "ndk;27.0.12077973" "cmake;3.22.1"
flutter doctor --android-licenses
flutter --version
flutter doctor -v
python --version
python -m venv .venv
$env:Path = "$PWD\.venv\Scripts;$env:Path"
python -m pip install -r .\tools\requirements-dev.txt

.\build-living.ps1 -Portable
```

- `-Portable` 使用当前终端的 SDK、JDK、Flutter 和本机 Android 开发签名。脚本解析锁文件、验证字体、核验 AAR、打包，再检查 Media3 回调、签名、包名、版本、入口、权限、内嵌资源和 ABI。**成功标志**为输出 `build\dist\Ghosten-Living-3.16.9-103.apk` 的 SHA-256。它不会发布到 NAS 或连接电视。省略 `-Portable` 会走原家庭的构建目录与固定证书检查。
- 初次需要访问 Pub、Flutter、GitHub、Gradle 和 Android Maven 仓库。若 GitHub Release 下载不通，可从[插件发布页](https://github.com/GhostenEditor/Ghosten-Player-flutter-packages/releases/tag/v0.0.10)取得 `lib-api-release.aar`，传给 `-Portable -ApiAar 'C:\SDK\lib-api-release.aar'`。SHA-256 必须为 `8e186f2dff37949fffc7edaae2a6c0a1a23335aa4a4b6841ce104ba87c359d55`。这是编译依赖，无需 API 令牌。
- Pub 与 Git 依赖已缓存时可追加 `-CachedDependencies`，同时需要传入 AAR 或已存在的 `build/api/cache/lib-api-release.aar`。Gradle 与 Flutter SDK 的首次下载仍需网络。`-SkipPub` 仅适用于已恢复依赖且锁文件没变的工作树。不要用 `flutter pub upgrade` 处理网络错误。
- 实际入口为 `--flavor living --target=lib/main_living.dart --target-platform=android-arm`。脚本设置 `ORG_GRADLE_PROJECT_HOMETVSIGNING=1`、`LIVINGPREVIEW=1`、`LABPREVIEW=0`（后两者同样带 `ORG_GRADLE_PROJECT_` 前缀）。这会选中客厅版播放器和签名配置。通用的 `flutter build apk` 不能代替这条构建链。

<a id="install"></a>
## 安装、打开和操作

目标设备须有 Android TV 桌面，Android API 23 或以上，并且系统进程支持 **armeabi-v7a**。按电视报告的 ABI 判断。仅支持 arm64-v8a 的设备、x86 模拟器需要另做构建与原生依赖验证。

在电视设置里启用调试，按照设备显示的地址、端口连接并由机主核对授权。无线调试要求先配对时先执行 `adb pair 配对地址:配对端口`。USB 连接可跳过 `adb connect`，直接使用 `adb devices -l` 中的序列号。安装会影响当前前台，请在电视空闲时操作。

```powershell
$tv = Read-Host '输入电视调试地址和端口，如 192.168.0.25:5555'
adb connect $tv
adb devices -l
adb -s $tv shell getprop ro.build.version.sdk
adb -s $tv shell getprop ro.product.cpu.abilist
$apk = (Resolve-Path '.\build\dist\Ghosten-Living-3.16.9-103.apk').Path
adb -s $tv install -r "$apk"
adb -s $tv shell dumpsys package local.ghosten.living | Select-String 'versionCode=|versionName='
adb -s $tv shell am start -n local.ghosten.living/com.ghosten.player.LivingActivity
```

部分雷鸟、TCL 固件会拦截 ADB 安装。若出现 `INSTALL_FAILED_USER_RESTRICTED`，使用电视支持的本地安装入口或多屏互动传送同一个已签名 APK，由机主在电视确认。装好后从应用列表打开「Ghosten 客厅版」。没有 ADB 也可以先用系统支持的安装方式体验独立版。PC 配对另需 ADB。

**更新请保存首次签名的密钥并递增构建号。** `-Portable` 生成 release 模式 APK，使用当前用户的 Android 开发证书，通常在 `%USERPROFILE%\.android\debug.keystore`。仅用于自用开发和测试。新机器的证书通常不同，出现 `INSTALL_FAILED_UPDATE_INCOMPATIBLE` 时先核对旧证书。勿自动卸载、清空数据、关闭签名校验或复制其他家庭的密钥。对外发行应自行建立受控正式签名和更新信任链。

| 场景 | 遥控器操作 |
| --- | --- |
| 首页与探索 | 侧栏上下切页，右键进入内容。确定打开详情，菜单或长按确定查看可用操作。「想看」可记录意向，转存需另有配对、授权和可用来源 |
| 影视库、搜索 | 从管理片库添加自己的来源。输入片名、别名或拼音首字母。选作品后选集、选版本或续播 |
| 影视播放 | 确定暂停或继续，左右定位，上键调进度和选项，下键看选集或选项。返回先退出浮层 |
| 视频 | 左上切换哔哩哔哩、YouTube、短剧。左栏停留约一秒预览，确定全屏，右键进入分 P 或选集。默认沿列表续播，明确选集后按集序播放 |
| 音乐、语音 | 音乐页添加和切换账号。手机触控只控制电视中的官网窗口。配置语音并授予麦克风权限后，长按菜单键，待麦克风就绪再说话 |

更多操作见[使用指南](docs/living/GUIDE.md)、[视频和连播](docs/living/v316/RELEASE.md)、[网易云及手机触控](docs/living/v316/MUSIC_LOGIN.md)。第三方账号授权、地域、会员和服务端限制依平台实际结果而定。看到二维码或连上触控器只说明登录流程已启动。

<a id="architecture"></a>
## 架构与数据流

```mermaid
flowchart LR
  R[遥控器 / 手机触控] --> TV[Flutter 客厅界面]
  TV --> LIB[本机档案 / 搜索 / 续播 / 选集]
  LIB --> P[Android Media3 / WebView]
  P --> S[用户授权的媒体服务]
  LIB -->|可选 mTLS 17854| PC[Windows Living Agent]
  PC --> META[公开资料源 / TMDB]
  PC --> AI[Codex CLI / 实时语音]
  PC --> YT[本机 Clash / YouTube]
  P -->|可选 HTTPS 18766| NAS[群晖媒体缓存]
  PC -.->|可选公共资料快照| CAT[群晖资料镜像 18767]
  TV -.-> CAT
  U[可选更新助手] -->|LAN 18765| FEED[更新发布服务]
  U -.->|Android 安装会话| TV
```

| 边界 | 入口和责任 | 服务缺席时的行为 |
| --- | --- | --- |
| 客厅版 | [main_living.dart](lib/main_living.dart)、[界面与业务](lib/pages_tv/living)、[Android 通道](android/app/src/living)。本地档案、账号、作品、别名、来源、选集、播放和历史 | 保留本地能力及可直连的已授权来源。资料卡、搜索命中或排队成功均不证明可播 |
| 播放 | [播放器适配](android/living-player.gradle)、[缓冲策略](android/living-buffer)。同一作品保留不同版本，按集选择和切换，处理续看、卡顿、失败恢复 | 回到可用线路或提示重试。不会仅凭相同片名跨剪辑续播 |
| 电脑 | [Living Agent](tools/living_agent/README.md)。电视走双向 TLS，本机管理走 `127.0.0.1:17855`。提供资料、疑难片名、语音、找片、任务队列和指定网络出口 | 电脑离线时相关增强功能暂停。电视离线时，电脑已受理的授权写操作可以暂存，重新上线后核对回执 |
| 群晖 | [媒体缓存](tools/living_cache/README.md) 与[公共资料镜像](tools/living_cache/public_catalogue.py)独立运行。媒体由电视直连，按空间需求整部滚动清理 | 允许回到在线来源。没有 NAS 也能播放。备份盘与备份任务由机主管理 |
| 更新与诊断 | [更新助手](companion/README.md)、[隔离调试](docs/living/v320/SPEC.md)、[日志协议](docs/living/v297/PROTOCOL.md) | 均可跳过。常规运行无需 ADB 常连，测试无需占用真实电视 |

`lib/main_tv.dart` 是既有 TV 入口，`lib/main_lab.dart` 为独立测试包，`lib/main_living.dart` 才是本指南的产品入口。`companion/` 是单独的 Android 工程。PC Agent 与 Agent Bridge 分属两个项目，后者仅供可选的聊天会话入口使用。[模块边界和故障恢复](docs/living/v360/SPEC.md)

<a id="services"></a>
## 可选服务与 API 配置

| 你要用的功能 | 需要准备什么 | 在哪里设置 |
| --- | --- | --- |
| 试映、片库、云盘、用户提供的订阅 | 基础 APK 没有必填开发者密钥。账号、服务器地址、媒体访问权限由用户提供 | 电视「影视库」管理来源，夸克按账号扫码。整理范围是「来自：分享」一级目录变更，片名映射保存在索引内 |
| 哔哩哔哩、短剧、网易云音乐 | 使用对应平台的内容和用户授权。无需把平台 Cookie 填入源码。网易云仅播放账号获准访问的内容 | 电视视频或音乐页。第三方授权失败时看[登录验收说明](docs/living/v316/MUSIC_LOGIN.md) |
| 公开资料、海报、探索 | `-Metadata`。可选 TMDB **API Read Access Token**，使用完整读取令牌。还可用内置片单和其他公开资料接口 | PC 运行 `tmdb_config.py`。令牌验证通过后由 Windows DPAPI 加密 |
| 模糊找片、疑难片名和追剧 | 同一 Windows 用户登录的 `codex.exe`。增强找片需 `-Management -Titles -Metadata -Identify`。片名和描述可能发给云端，有用量成本 | PC 安装配对服务。自动应用与转存各需独立授权。详见[权限表](tools/living_agent/README.md) |
| 实时语音 | 上述四项权限、可用麦克风和一个语音服务。默认千问 `qwen3.8-omni-flash-realtime`，北京业务空间 ID 或 `dashscope-beijing` 及对应 API Key。切换到豆包使用端到端实时语音 `1.2.6.1` 的 API Key | PC 运行 `voice_config.py`。按所选服务计费，不要求两套密钥。语音预算与 Codex 用量分开记录 |
| YouTube | `-Metadata`，Google 项目启用 YouTube Data API v3、电视及输入受限设备 OAuth 客户端 JSON。访客模式可选独立 `api_key`。需受支持的电脑 Clash 出口 | PC 运行 `youtube_gateway.py` 后在电视授权。只允许指定出口，详见[配置和限制](docs/living/v399/SPEC.md) |
| NAS、更新助手 | NAS 凭据由自己配对生成，更新链需自有证书、设备和内网地址 | 按[部署手册](docs/living/DEPLOYMENT.md)单独搭建。`tools/living_live` 的 Tuliprox 家庭直播方案仍是[验证原型](docs/living/v317/VERIFICATION.md) |

### 最小 PC 配对

电视已安装客厅版，保持授权的成人档案打开。以下示例仅开公开资料查询。用普通用户 PowerShell，确认 `adb devices -l` 中的目标为 `device`。`-HomeAddress` 是电脑局域网 IPv4，`-Serial` 是电视序列号。

```powershell
$pc = Read-Host '电脑的家庭网卡 IPv4'
$tv = Read-Host '已授权的电视 ADB 序列号'
.\tools\living_agent\install.ps1 -HomeAddress $pc -Serial $tv -Owner '家庭' -Metadata
$py = "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe"
& $py -X utf8 -B .\tools\living_agent\agent.py status
```

安装器会生成用户专属虚拟环境和配对材料，启动服务并创建当前用户登录启动项。保留源码位置。仅在可信家庭网段允许 TCP 17854，局域网发现使用 mDNS。管理端口 17855 保持回环。新配对省略所有授权开关只允许连接与能力查询。**已有配对加任一权限开关会整套替换权限**。完整授权组合、加密录入命令、自动追剧、NAS 配置、可选更新通道和回滚见[部署手册](docs/living/DEPLOYMENT.md)。

<a id="checks"></a>
## 本地验收与给 AI 的执行顺序

1. 先读 [AGENTS.md](AGENTS.md)，确认分支、`git status --short` 和上游地址。首次接手只做本地验证，使用 `-Portable`。不要直接运行历史发布、调试、群晖部署脚本或推送上游标签。
2. 构建后在同一个开发终端运行下列命令。只做测试时，先执行 `flutter pub get --enforce-lockfile`。PowerShell 重新打开后需重新设置 SDK 和虚拟环境路径。

```powershell
.\tools\verify-source.ps1               # Python 回归、Dart 分析、living 全量 Flutter 测试
.\tools\verify-source.ps1 -PythonOnly   # 仅验证电脑、协议、缓存、直播原型和助手分发逻辑
python -B -X utf8 tools/tv_lab.py preview  # 可选，电脑离线渲染，不操作电视
```

3. 完整测试命令保留 `--flavor living --dart-define=LIVE_CATALOG=true`。若缺图或缺字，先检查 flavor、[素材来源](assets/living/CLIPS.md)、[字体](docs/living/v330/FONTS.md)和 `tools/living_fonts.py`。自定义 `TvLine` 和 `TvSolid` 由 `main_living.dart` 动态加载，核验 APK 内字体与文件一致。
4. 只有机主明确同意后才安装、配对、写云盘、创建计划任务或发布。真机调试要求电视空闲、音量为 0，不调高音量。交互目标 60 FPS，确实受硬件限制时才允许降至 30 FPS。单元测试无法证明真机帧率、会员授权或播放成功。
5. 分开报告编译、APK 校验、安装版本、服务连接、用户授权、任务回执及播放首帧。没有验证的环节写明未验证。历史验收记录中的版本、证书摘要、内网地址、卷路径仅供追溯，部分原始截图、日志和实机测量文件只留在机主本地。

源代码、测试、运行必需素材和协议随仓库交付。账号、私钥、会话专属授权、个人媒体、构建缓存与 APK 不随源码分发。保持上游许可及素材各自的来源声明，分发之前另行核查内容授权。
