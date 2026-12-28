# 2.6.1 公开视觉资料

电视只读取配对的局域网资料服务。整理器仅处理预置的公开作品 ID 和公开榜单。它不向外部发送家庭片单、观看历史、文件路径或账号。

## 核验

1. 使用现有 360、[TVmaze](https://www.tvmaze.com/api) 或 [IMDb](https://www.imdb.com/) 的作品 ID、年份、类型、正式标题和演职员核对版本。原版与翻拍、同名电影与剧集不能通用。片名相近时继续核对演员和实际画面。
2. 对照 [Cinemeta 公开资料](https://github.com/Stremio/stremio-addons/blob/master/docs/tutorial/using-cinemeta.md) 的 IMDb ID 核验图片。只接受固定图片地址 `https://images.metahub.space/{background|logo}/medium/{IMDb ID}/img`。把源文件 SHA-256、原始宽高、语言、用途写入 `tools/visual_reviewed.json`。公开图片不随安装包分发。
3. 查验无字幕、平台宣传、片名和水印的 16∶9 独立背景。只有审核通过且原图至少 1280 × 720 的图片可作大背景。含字版只用作横卡。宽图缩小给卡片使用，保留独立的全幅文件，不裁海报和邻集画面。中文透明字稿需有可见笔画与透明区域，深色笔画可按审核标记在显示时白化。无合适字稿保留中文排版。
4. CDN 更换原图后先拒绝新内容，重新核验才更新摘要。服务中断时保留原缓存。错误匹配从清单中移除对应用途并重新发布。用户手工匹配优先。

## 增量同步

在项目根目录运行 `python -B tools/visual_publish.py`。只复用缓存时，先运行 `python -B tools/visual_feed.py --offline --destination "$env:LOCALAPPDATA\GhostenTV\visuals-stage"`，再执行 `python -B tools/visual_publish.py --mirror-only`。同一时刻只开一个写入进程。校验本地与群晖 `index.json` 的摘要一致。每次对照真机按作品计数，单独记录已核实分集图与实际收录集数。

《今天是太阳雨》《兰香如故》可能只有一个未编号文件和两条播放线路。片名、年份和公开 ID 一致时，仅在无用户指定资料、无冲突来源时使用预置海报及局域网宽图。保留原播放分类和集数。原始发行版《阿凡达》的 2009 年首映与 2010 年国内上映只对该公开发行 ID 兼容。

## 本地回放校验

在 PowerShell 中用以下命令从旧版公开资料恢复、按新索引增量更新，再断网重读校验每个图片摘要。此测试只在显式指定本地公开缓存后运行，模拟目录与运行中的电视完全隔离。

```powershell
$env:GHOSTEN_VISUAL_REPLAY = Join-Path $env:LOCALAPPDATA 'GhostenTV/visuals-stage'
flutter test --no-pub --flavor living test/visual_feed_replay_test.dart
```
