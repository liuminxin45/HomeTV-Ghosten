# 3.9.9 验收记录

2026 年 12 月 25 日。当前为电脑私有测试版，未发布到家庭 NAS，未安装到雷鸟，未切换现有常驻 PC 进程。试验未调整系统音量、Clash 配置、家庭配对和其他应用。

## Google 项目

已在本机登录的控制台创建独立项目 Ghosten TV，项目 ID 为 ghosten-tv。[YouTube Data API v3](https://console.cloud.google.com/apis/api/youtube.googleapis.com/overview?project=ghosten-tv) 已显示启用，未改动照片备份项目。启用页说明使用产品即同意 [YouTube API 条款](https://console.cloud.google.com/tos?id=youtube)。[Google Auth Platform](https://console.cloud.google.com/auth/overview?project=ghosten-tv) 已填应用名、当前账号的支持和通知邮箱，选择外部测试。已按项目所有者确认提交 [Google API 服务用户数据政策](https://developers.google.com/terms/api-services-user-data-policy)。控制台已创建电视和受限输入设备客户端 Ghosten TV Living。[目标对象](https://console.cloud.google.com/auth/audience?project=ghosten-tv) 仍为外部测试，已核对当前账号为唯一测试用户。[数据访问](https://console.cloud.google.com/auth/scopes?project=ghosten-tv) 仅声明 openid 与 youtube.readonly，保存成功。未公开发布。

已使用本机一次性导入窗口把客户端写入当前 Windows 用户的 DPAPI 存储。加密回读成功，窗口及接收服务已关闭。独立启动网关检查返回已配置、未启用访客 API Key。导入没有重启常驻服务或登录个人账号。

## 已有证据

- 客厅版 3.9.9（83）通过 v1 和 v2 签名校验。清单显示 YouTubePlayerActivity 未导出，在 :youtube 进程内启用硬件加速。包内官方播放器页面与源文件逐字节一致，未包含 Google 客户端文件。APK 摘要为 c18005bb1494a534fccf37eb2493183ef741f321e354d54934452c3ec13d062b。
- Lab 3.9.9（13）、助手 1.2.81（20493）和客厅版摘要已在 build/releases/3.9.9-83/SHA256SUMS.txt 记录。用电脑回环测试服务回读三个制品、内嵌版本和 100 条公开资料。验证后关闭临时服务。
- 静态分析无问题。全部 826 项 Flutter 测试两轮通过。Python 调试与日志 64 项、电脑服务 233 项、缓存 45 项均通过，助手构建另有 28 项测试通过。Trial 字典一致。最后一轮 tv_lab.py preview 通过 72 个测试，45 个场景对比无意外变化。与 3.9.5 的差异只在视频入口、首页、网格和账号页，新增两张模拟 YouTube 预览。
- 电脑侧用独立浏览器配置、浏览器静音和播放器静音，播放固定公开非音乐样片。测试先单独验证本机 Clash，再使用临时配对证书、正式 Dart 连接代码、双向 TLS、电脑网关和 Clash，加载缩略图与官方播放器。第一轮组合试验 19 秒内完成，第二轮 20 秒内完成。两轮均观察到媒体域名连接和时钟推进，暂停停在第 4 秒，快进再播放从第 15 秒继续至第 16 秒。关闭通道后再次连接失败。试验位于电脑回环，不代表局域网延迟、电视硬解或真机上屏。
- 通过模拟账号验证授权等待、放慢轮询、拒绝、过期、取消、迟到回调、身份不符、双账号相同视频不同进度、移除、访客隔离、播放列表、频道、置顶、配额错误及嵌入限制。通过 Windows 临时配置验证 DPAPI 导入、无效替换保护。未进行真实用户授权。
- 两次用真实 Google 电视客户端验证设备授权，一次在控制台保存范围声明前，一次在保存后。每次在电脑回环用临时配对证书运行客厅版 Dart 授权代码，经双向 TLS、测试网关和本机 Clash 取得设备码。遵守 Google 下发的轮询间隔，首次轮询为 authorization_pending，未触发放慢轮询，取消后本地拒绝再次轮询。未显示或保存短码，未获得用户令牌。独立的无凭据公开播放回归仍通过。配置后另行复跑 29 项 Flutter 视频测试和 10 项网关、激活测试，全部通过。复核三个制品的 SHA-256 及更新器实际读取的两个安装包，与私有发布清单一致。已配对的常驻服务可响应，尚未启用 YouTube。
- 网关测试覆盖非许可地址、直连、错误节点、授权撤销和切换路由，未更改家庭网络。真实核对了 OAuth、Google API、YouTube Data API、播放器和缩略图五类当前路由。
- B 站匿名二维码等待、公开搜索、分区及 CDN 检查有一次多分段教程 HEAD 返回 404。保留原断言重跑，三个地址均为 200，相关推荐和创作者也通过。外部 CDN 仍可能波动。

## 尚待验证

1. 在电视上由本人扫码授权，核对订阅、播放列表和令牌刷新。第二位账号加入测试名单并自行授权后，验证换号、登录失效、移除与重启隔离。外部测试状态下，带 YouTube 权限的[刷新令牌有效期为 7 天](https://developers.google.com/identity/protocols/oauth2#expiration)。
2. 本轮前台测试获准、设备 idle 且音量已经为零时，经签名测试渠道核验 APK 和配对服务启用。不得借用无网络权限的隔离 Provider 开启主屏或跳过系统确认。使用固定非音乐样片验证 WebView 代理支持、来源验证、媒体首帧、遥控器、播放连续性、暂停和离场释放，分别检查字幕、拖动和重复按键。保持零音量。
3. 用隔离网络验证 DNS、IPv6、QUIC、WebRTC 及系统组件没有绕开指定出口。在限制连接的测试环境模拟电脑离线、Clash 断开和恢复，确认没有直连回退、其他应用未受影响。应用级代理和桌面试验不能替代此项检查。完成前不发布到家庭频道。
4. 测量电视上的页面进入、滚动、焦点、账户面板与退出播放帧率及尾延迟。以 60 FPS 为目标，保留异常和降级证据。模拟截图无法证明真机帧率。

## 可复测入口

在项目根目录使用已装的 Flutter 环境和电脑端 agent-venv。公开网络测试需要本人正在运行的 Clash。仅显式加 --device-auth 才使用本机已配置的电视客户端，临时测试目录仅复制加密客户端文件，不复制家庭配对或登录数据，退出时清除。该模式在等待扫码时取消，不测试登录成功。不要记录真实二维码、客户端信息、授权请求正文、媒体 URL 或连接表。

~~~powershell
python -B tools/trial_schema.py --check
dart analyze lib/pages_tv/living lib/main_living.dart test
flutter test --no-pub --flavor living -r expanded --dart-define=LIVE_CATALOG=true
python -B tools/tv_lab.py preview
$python = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
& $python -B -m unittest discover -s tools/living_agent -p "test*.py"
& $python -B tools/living_agent/youtube_transport_probe.py
& $python -B tools/living_agent/youtube_transport_probe.py --device-auth
flutter test --no-pub --flavor living -r expanded --dart-define=LIVE_CATALOG=true test/video_public_probe.dart
~~~
