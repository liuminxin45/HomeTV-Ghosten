# 雷鸟电视更新助手

「更新助手」负责局域网检查、安装和启动播放器，不读取影视库、网盘或群晖账号。客厅版和官方版可以同时保留。

| 用途 | 包名 | 群晖发布版本 | 群晖接口 |
| --- | --- | --- | --- |
| 官方电视播放器 | com.ghosten.player | 2.4.7，20407 | /player.json 和 /player.apk |
| 家庭更新助手 | local.hometv | 1.2.67，20479 | /latest.json 和 /HomeTV.apk |
| Ghosten 客厅版 | local.ghosten.living | 3.3.0，69 | 随助手携带，无独立下载地址 |

## 使用

- 带客厅版的助手首次打开会显示「安装 Ghosten 客厅版」。点击按钮后按系统提示确认。若尚未允许助手安装应用，开启权限后返回并再次选择安装。首次安装不依赖群晖在线，普通「检查更新」和空闲任务都不会代装。
- 安装后可直接打开客厅版。助手携带更高版本时另有手动升级入口。检查顺序为本机内置客厅版、群晖上的助手、群晖上的官方播放器。一次只提交一个安装会话。拿到新助手后，下次检查即可发现其中的客厅版。
- 自动升级客厅版要求它已经安装，系统记录的更新所有者或无更新所有者时的安装来源为本助手。系统仍要求确认时，空闲检查会取消该次安装。拒绝安装后同一构建号只允许手动重试。
- 打开助手后闲置 20 秒会自动检查，之后每 5 分钟检查一次。遥控器操作会重置空闲时间，离开助手会取消尚未提交的操作。也可选择「检查更新」，发现新版时会尝试安装。
- 另向 Android 注册约每 6 小时一次的空闲任务，需要网络可用、系统空闲、屏幕关闭并且没有音乐播放。电视休眠、断网、关机或厂商后台管理可能推迟或阻止执行。关闭「自动更新」会取消该任务。
- 当前官方版由 TCL 多屏互动安装。第一次用助手升级播放器时，需要有更高版本的官方 TV 包，并在助手中选择「检查更新」按系统提示确认。后续能否免确认取决于系统记录的安装来源或更新所有者和目标 SDK。自动检查不会自行打开系统确认框。未验证官方播放器跨版本更新。
- 对照[真机记录](../TV-VERIFICATION.md)和 [Android 安装规则](https://developer.android.com/reference/android/content/pm/PackageInstaller.SessionParams#setRequireUserAction(int))。

## 群晖服务

更新源固定在 `http://192.168.0.250:18765`。群晖 DS220j 本身已关闭 DHCP。用 Windows 已有的 `\\nas\home\GhostenUpdates` 共享发布。电视使用 HTTP 读取两个版本清单和两个 APK，无需 NAS 账号。家庭网段 192.168.0.0/24 内的设备均可下载，不可列目录或写入。没有配置外网端口转发。

DSM 控制面板 → 任务计划中的 `Ghosten TV LAN Updates` 由当前家庭账户以非 root 身份运行。任务在开机时启动独立的 `nas_feed.py`，等待网络接口就绪最多 3 分钟。脚本以隔离模式运行，内容变动需在 DSM 同步更新启动命令中的 SHA-256。任务只负责启动，执行结果为正常退出之后服务仍在运行。故障时先检查 `http://192.168.0.250:18765/latest.json` 和专用目录中的 `service.log`。如果服务已停止，可以在 DSM 手动运行该任务。禁用任务可阻止下次开机启动。NAS 运行时不要删除这个目录。

## 构建与发布

在 Windows 上从此目录运行。需要本机 JDK、Android SDK、Gradle 缓存、Python 和现有 Windows 共享映射。只在发布新文件时需要电脑。电脑重启或 IP 改变不会影响已发布版本。

```powershell
# 本机复核 3.3 客厅版和助手。下一次发布需同时递增两者构建号。
.\build.ps1 -Offline -LocalOnly -Code 20479 -Version 1.2.67 -Living "$env:LOCALAPPDATA\HomeTV\Ghosten-Living-3.3.0-69.apk"
# 不携带客厅版的本机编译和测试
.\build.ps1 -Offline -LocalOnly
# 单独发布已构建的助手和新的官方原签名电视版
python publish_nas.py --destination "\\nas\home\GhostenUpdates" --player "D:\路径\app-armeabi-v7a-tv-release.apk"
```

默认播放器为 HomeTV-build 中的 `Ghosten-Player-official-2.4.7-armeabi-v7a-tv.apk`。升级官方版后，后续执行 build.ps1 时也要用 `-Player` 指定相同或更高版本的原签名包。发布器会校验签名、包名、ABI 和版本，再将同一共享目录中的临时快照原子替换为 `lan-release.zip`，回读校验，保留上一份 `lan-release.previous.zip`。拒绝降级和同版本换包。电视仅接受递增版本，修复已安装的助手需要递增构建号。程序不会自行从互联网拉取新版。

省略 -LocalOnly 会发布到群晖。-Offline 只控制 Gradle 依赖解析。每次构建会重置助手构建目录中的客厅版资源。指定 -Living 时校验客厅版包名、家庭证书、版本、ARMv7 和电视入口，再写入 assets/living.apk 及包含长度和 SHA-256 的 assets/living.json。构建完成后会回读成品。发布快照仍只有原来的四个文件。发布新客厅版时，助手和客厅版都需要递增构建号。

助手仅供家庭使用，release 包不可调试，沿用原家庭调试证书。请妥善保管本机密钥。上级目录的 start-updates.cmd 仅为仍指向旧电脑地址的 1.0.0 助手保留。
