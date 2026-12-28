# 3.8.6 音乐视觉验收

2026 年 12 月 24 日。验收范围为电脑隔离渲染、应用逻辑、构建签名和本机测试分发。电视端状态单独记录。

## 看效果

[无声操作演示](screens/tour.mp4) 使用与应用一致的 Flutter 界面，按模拟遥控器顺序导出 777 帧。960 × 540，60 帧每秒，时长 12.95 秒。无音轨。演示中的人物名称、曲目和时间戳来自本地测试数据，以地名演示文字同步。模拟时钟可检查转场和遮挡，无法证明电视硬件每帧耗时。

| 场景 | 预览 |
| --- | --- |
| 入口与导航 | [全局音乐入口](screens/before-login.png) · [音乐主页](screens/home.png) · [账号切换](screens/users.png) · [内容焦点](screens/shelf.png) |
| 歌单 | [歌单详情](screens/album.png) · [选中歌曲](screens/list-focus.png) · [长按操作](screens/options.png) |
| 播放 | [正在播放](screens/playing.png) · [顶部控制](screens/top.png) · [底部控制](screens/controls.png) · [歌曲信息](screens/info.png) · [队列](screens/queue.png) |
| 沉浸 | [逐行显示](screens/immersive.png) · [逐字与换行](screens/timed.png) · [预览跳转](screens/preview.png) · [仅封面](screens/cover.png) |

## 验证结果

- Dart 静态分析与 Trial 日志协议检查通过。两轮 Flutter 全量回归各 788 项通过，均保留 LIVE_CATALOG=true。全量中包含音乐专项 33 项。模拟测试包含会员权限变动、超时重试、旧响应、换号、二维码取消、连续按键、唤醒、搜索、列表加载、权限撤回与队列恢复。播放器使用测试通道，测试结束校验没有音量调用。
- 新增的 8 项覆盖逐字与重复时间、异常输入回退、封面轨迹和反向返回、减少动态效果、按住唤醒、迟到的排行榜、长文本跨行裁切与队列多次换向。转场按 16,667 微秒模拟步长检查 26 次位置变化。中途返回后的首帧连续性、歌词入场时机、音乐信息文案和队列解析次数均有断言。
- 演示检查发现歌词刚入场时存在局部遮挡，队列中间封面出现短暂双影。改为封面先让出文字区域，并在切换到队列时只绘制一份中心封面。歌曲信息移除了与歌名相同的专辑名，显示时长，并在弹层显示时收起背景操控栏。
- 隔离预览运行了 43 项测试并输出 39 个画面。首轮与 3.7.3 完全一致。重构后仅音乐入口 panel-4 发生预期变化。人工对照后另存 baseline-v386 并保留 baseline-v373。复测未见新的图像差异。
- Python 测试通过 362 项，包括隔离调试与日志 63、Agent 226、缓存 45 和助手 28。更新助手 Android 单元测试通过 16 项。助手构建脚本会再次执行同一批 Python 验证，统计已去重。
- 网易云匿名扫码挑战、等待状态与公开资料检查通过。未获取音频、真实歌词、会员凭据和家庭账号信息。音乐权限与实际曲目可用性仍由当前账号和服务返回决定。影视公开资料的联网测试在几次直连复核时未命中，恢复本机网络默认设置后的串行检查 7 项通过。未放宽超时、匹配条件和断言。
- Flutter 构建阶段提示图标字体未列入静态字体清单。项目运行时载入字体。独立调试包和客厅包均通过包内字体、图标子集、字形与授权文件核验。

## 签名制品

本机测试版本使用客厅版 3.8.6 构建 78、助手 1.2.76 构建 20488、独立调试版 3.8.6 构建 8。首轮候选进入本机测试环境后又修正了转场。更新校验拒绝用不同的内容覆盖相同构建号，最终三个包均递增构建号。仅在本机测试目录保留前一次快照。未更改校验规则。

最终包保存在 `build/releases/3.8.6-78/`，对应 `SHA256SUMS.txt`。本机测试通道已部署并通过临时回环服务逐项回读。助手内嵌的客厅版与独立 APK 逐字节相同。三个包均再核对摘要。回环服务验证结束即关闭。100 条脱敏公开资料来自已有样本。

| 制品 | SHA-256 |
| --- | --- |
| Ghosten-Living-3.8.6-78.apk | `ee72cc371fb78993d9f1f967b1d49eecf280a16210897a8b0241738178afbdb4` |
| Ghosten-Assistant-1.2.76-20488.apk | `aeb82a3680ac8b1e54049d5ed09ef6180bcfb1fa6d0ec40920e9cf2c3f4a0ad3` |
| Ghosten-Lab-3.8.6-8.apk | `bb60ff0910630f672e20d06112960a52f5e9c122ff899dbb8fd7091060a2bd50` |

## 真机状态

两次只读检查均收到 volume-not-zero。电视处于唤醒状态，本机没有本轮可用的专用前台调试窗口。未调整电视音量、发送按键、启动或中止应用、安装包、读取家庭画面或进行实播。未更改家庭更新源。本轮缺少真实扫码确认、账号权益实播、真实逐字时间轴覆盖率及雷鸟各场景 P95、慢帧数据。按[验收规则](SPEC.md)继续维持 60 FPS 目标。

## 复核命令

```powershell
dart analyze lib/pages_tv/living lib/main_living.dart test
flutter test --no-pub --flavor living --concurrency=3 --dart-define=LIVE_CATALOG=true -r expanded
flutter test --no-pub --flavor living --dart-define=MUSIC_PREVIEW=true --dart-define=EXPORT_ALBUM_ART=true test/music_37_test.dart
flutter test --no-pub --flavor living --concurrency=1 --dart-define=LIVE_CATALOG=true test/music_public_probe.dart test/living_catalog_155_test.dart
python -B tools/tv_lab.py preview
```

单独导出动画时启用 MUSIC_TOUR。只向构建目录写入本地控件的 PNG 序列。编码器读取该序列，禁用音轨。

```powershell
flutter test --no-pub --flavor living --dart-define=MUSIC_PREVIEW=true --dart-define=EXPORT_ALBUM_ART=true --dart-define=MUSIC_TOUR=true --plain-name "music visual tour" test/music_37_test.dart
ffmpeg -framerate 60 -i "build/music38-motion/%d.png" -frames:v 777 -an -c:v libx264 -crf 16 -pix_fmt yuv420p -movflags +faststart build/music38-motion/tour.mp4
```
