# 公开片单实测

2026-12-22　·　Ghosten 客厅版 1.3　·　电脑端网络和 FFmpeg 短解码

## 在电视上找到影片

打开「在线点播」按菜单键，进入「内容源 → 公开片单」。以下三个目录均不需要登录。没有菜单键时，移到片单第一部影片再按上键，选择「内容源」。也可以在「添加订阅地址」粘贴下表链接。

| 订阅地址 | 本次收录 | 建议试播 | 首段读取 |
| --- | ---: | --- | ---: |
| [星空影院 · NASA](https://images-api.nasa.gov/search?q=solar%20system&media_type=video&page_size=20) | 7 | 太阳系的边界在哪里 | 14/14 |
| [Blender 开放电影](https://video.blender.org/api/v1/video-channels/blender_open_movies/videos?count=100) | 12 | 特工 327：理发店行动 | 24/24 |
| [Google Cast 试映](https://storage.googleapis.com/cpe-sample-media/content.json) | 4 | 大雄兔 | 8/8 |

选择「全部订阅」可一次导入这三个目录，已订阅的地址自动跳过。订阅后可在当前成员下浏览、搜索和刷新。选择《大雄兔》《大象之梦》《辛特尔》或《钢铁之泪》可以对比 Blender 与 Google Cast 的同片结果。三份片单合计 23 条，按作品去重为 19 部。中文标题与简介由客厅版提供，音轨和字幕以原片为准。

目录来自 [NASA 图片与视频库](https://images.nasa.gov/)、[Blender Open Movies](https://video.blender.org/c/blender_open_movies/videos) 和 [Google Cast 示例视频库](https://developers.google.com/cast/codelabs/cast-receiver#sample_api)。[公开片单转换](../../../lib/pages_tv/living/open_feed.dart) 只匹配以上三个精确地址。每次取回目录后，与已核验的作品编号取交集。NASA 和 Blender 的媒体地址根据已核验编号及分辨率生成，Google 读取官方响应中的 MP4 和 HLS 链接。未将广告、预告片或未核验的新上传内容加入片单。新增精选片需要更新编号与中文信息。

## 实测范围

[第一轮](feed-probe-first.json) 有 45 条线路成功读取首段，NASA《太阳系也有尾巴》的备用线路发生超时。后续探测将并发数限制在同一主机的连接数以内，把该片的备用线路换为移动版。Google 的《大雄兔》在 fMP4 自适应线路短测时有解码告警，已优先使用官方 TS 自适应线路。

[最终首段记录](feed-probe.json) 中三份 JSON 均可直接读取。每部作品两条线路。42 条 MP4 返回 206 并读到 ftyp 标记，4 条 HLS 读取主清单、媒体清单和首个 TS 分段。电脑模拟 Android 用户代理，另一次清除进程代理环境变量后复测 46 条线路，结果一致。

FFmpeg 分别解码每条线路开头约两秒，输出到空设备。两次测试中每条线路至少成功一次，每次每部影片都至少有一条线路成功。44 条线路两轮都成功。

| 电脑端测试 | 成功线路 | 本轮失败 |
| --- | ---: | --- |
| [默认网络环境](feed-decode.json) | 45/46 | Google Cast《辛特尔》MP4 超时 |
| [清除进程代理变量](feed-decode-direct.json) | 45/46 | Blender《咖啡快跑》备用 480p 中断 |

对这两条线路重新单独测试，均解码出 48 帧。网络、区域和时间会影响可用性。以上均为开发电脑的短时测试，没有覆盖电视硬件解码、完整观影或长时间带宽。

## 复测命令

在仓库根目录使用已安装的 Dart、Flutter、Python 与 FFmpeg 执行。下方第一条命令开启真实联网导入。测试时，客厅版实际使用的 VodBox.openCinema 成功读取三个远程目录。去掉 --dart-define 参数可只运行离线测试。原始记录另存，避免覆盖历史样本。

```powershell
flutter test --no-pub --dart-define=VERIFY_PUBLIC_FEEDS=true test/open_feed_test.dart
dart tools/probe_open_feed.dart > feed-probe.json
python tools/decode_open_feed.py feed-probe.json > feed-decode.json
```

脚本遇到失败线路会保留结果并返回非零状态。第二轮在单独进程清除 HTTP_PROXY、HTTPS_PROXY 和 ALL_PROXY，设置 NO_PROXY 为 * 再运行相同命令。URL 和状态可在 JSON 中逐条核对。
