# Ghosten Player 电视版 · 家庭局域网升级

[Ghosten 客厅版使用指南与真机截图](docs/living/GUIDE.md)　·　2026-12-22 起使用独立包 `local.ghosten.living`。通过 `build-living.ps1` 在本机生成，由更新助手的 `-Living` 参数打包后随群晖通道发布。

**当前电视保留官方原签名 Ghosten Player，另装 Ghosten 客厅版与独立的[更新助手](companion/README.md)。** 两个更新通道由群晖提供，电脑只负责编译和发布。旧电脑服务 `start-updates.cmd` 仅用于迁移 1.0.0 等旧助手。以下是旧版自编译客户端的调试存档，不能覆盖现有的更新助手。两个工程共用 local.hometv 和原签名，应用职责不同。

## 旧版调试记录

> **实机状态**　构建 20407 和 20408 在雷鸟上已完成免确认升级，但媒体服务没有返回端口。当前只能进入更新恢复页，无法使用媒体库。详细记录见 [TV-VERIFICATION.md](TV-VERIFICATION.md)。下方的正常首页路径需要媒体服务可用。

这是 [Ghosten Player v2.4.7](https://github.com/GhostenEditor/Ghosten-Player/tree/8c4fc325c2f816470cb60c1123fd7d7cdb884941) 的家庭电视分支。沿用原项目 [AGPL-3.0 许可](LICENSE)、TV 首页、焦点、播放器和媒体库。原版名称、桌面图标、横幅、启动画面和视觉资源保持不变。沿用上游显示版本，家庭升级按构建号递增。原生 API 使用上游锁定的 v0.0.10 AAR，校验值由其插件和本机构建脚本检查。上游 CI 额外加载的 FFmpeg 音频扩展没有随源码发布，本分支尚未带上它。

## 电视操作

进入「设置 → 关于」查看版本、检查更新或切换自动更新。启用自动更新时，首页在前台连续闲置 20 秒后检查，随后间隔 5 分钟。离开首页、操作遥控器或进入后台时取消未提交的自动更新。系统接手安装后可能关闭应用，重新打开即可。安装器要求确认时，可从「关于」中选手动安装。同一版本遇到失败不会频繁弹窗。

升级目标沿用包名 `local.hometv`、旧签名、`updates` 偏好及原来的电脑地址。Ghosten 采用自己的媒体库和设置，旧 HomeTV 的 NAS 连接、收藏及历史不会自动导入。原型项目保留在同级 HomeTV 目录。升级不执行卸载或清数据。

## 构建与发布

在本机的 PowerShell 中进入本目录。Flutter 3.32.8 和原生依赖缓存在同级 HomeTV-build。JDK 17、Android SDK 36、Build Tools 35、NDK 27.0.12077973、CMake 3.22.1 与 Gradle 缓存使用本机 HomeTV 工具目录。电视 targetSdk 35，ARM 32 位。保持旧机的签名密钥，只在本机显式构建家庭版本时使用。不要提交密钥。

```powershell
# 例子。同一上游版本可以多次构建，Code 必须严格递增。
.\build-tv.ps1 -Version 2.4.7 -Code 20409

# 校验当前 APK，不启动服务器。
python serve.py --verify-only

# 不再将自编译的 Flutter 客户端发布到家庭网络。
```

构建产物为 `build/app/outputs/flutter-apk/app-tv-release.apk`。构建操作不触发推送。发布前从实际安装包读取包名、版本和签名，确认电视入口、升级权限和 ARM 库齐全。服务器仅在可信家庭网络 192.168.0.110 的 18765 端口提供 latest.json 和 HomeTV.apk。局域网 HTTP 不加密，电视端会校验大小、SHA-256、包名、版本和当前签名，不接受重定向。服务不需要放到公网。关闭时按 Ctrl+C。

## 复核

```powershell
flutter test --no-pub test/lan_updates_test.dart
python -m unittest discover -s test -p 'test_release.py'
```

两组测试分别模拟电视端事件和发布端工具输出。真机验收还要确认 HomeTV-OTA 日志中的 automatic=true、实际安装版本与 APK 哈希，以及重开后的媒体库和设置入口。更新成功后仍需实测不同网盘账号、群晖和具体音视频格式。
