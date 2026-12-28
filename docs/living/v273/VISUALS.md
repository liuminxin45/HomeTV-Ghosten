# 2.6.8 公开资料和图片缓存

## 从缺口到可复核的候选

首轮在电视读到 1,059 个文件、78 个作品记录，其中可上架 45 条、44 个不同名称。下表只统计这次真机清单里的已收录编号，未正式收录的未来集、番外和同集多条播放路径不重复计入。每一列都按作品独立比对。

| 作品 | 原匹配 | 补充 | 处理依据 |
| --- | ---: | ---: | --- |
| 甄嬛传 | 34 / 76 | 42 | [360 分页](https://api.web.360kan.com/v1/detail?cat=2&id=PbJuaKOnSzHmMX&start=18&end=59&site=youku)返回第 18 到 59 集 |
| 武林外传 | 34 / 81 | 47 | 按同一站点的首尾两段计算缺号 |
| 古乐风华录 | 34 / 40 | 6 | 同上 |
| 走马上任 | 34 / 40 | 6 | 同上 |
| 金粉世家 | 33 / 40 | 7 | [同一 360 作品的腾讯集表](https://api.web.360kan.com/v1/detail?cat=2&id=PbZpb3OoRG8nM3&start=1&end=40&site=qq)，剧号、每集视频 ID、原站链接及独立图片相互核验 |
| 新聊斋 | 0 / 19 | 19 | [TMDB 第一季](https://www.themoviedb.org/tv/284200/season/1?language=zh-CN)，只维护已核对的第 1 到 19 集 |
| 风生水起 | 0 / 24 | 24 | [TMDB 第一季](https://www.themoviedb.org/tv/339341/season/1?language=zh-CN)，按明确编号映射 |
| 合计补充 | | 151 | 包含未缺图的其他剧集后，全库基数为 825 集 |

只对已验证的公开 ID 查询。页头页尾模式由 `tools/visual_feed.py` 的 `episode_pages` 识别，缺号按最多 50 集一段请求。页面作品 ID、片名、年份、总集数、分站或集号不一致时拒绝。某一集有冲突时保留缺口。人工核对的例外限定在明确的片名、年份、来源和类型，不将固定 ID 规则泛化到同名作品。此表中 TMDB 逐集映射未包含尚未核验的新图，后续新增集需另行核实。

为[阿凡达：火与烬](https://www.themoviedb.org/movie/83533)、[心诉](https://www.themoviedb.org/tv/279405)、[隐瞒之事](https://www.themoviedb.org/tv/254364)、[风生水起](https://www.themoviedb.org/tv/339341)、[嫁金钗](https://www.themoviedb.org/tv/300146)分别核对全屏宽图。候选按 SHA-256 锁定，再做宽高与解码检查。片名 Logo 继续独立核验，没有合格 Logo 时排印片名。

## 存储和复验

- 电脑在固定的公开清单建立候选，缓存网络原图，输出统一尺寸与角色，分发目录保存摘要命名的不可变对象。先上传内容，再原子替换索引。电视不向第三方提交成员或私有文件名。
- 新版启动时从 Android 临时缓存目录向应用私有免备份目录进行一次原子迁移。目的已存在时直接使用，迁移失败继续读旧目录。已选记录的索引沿用各成员的加密存储。空闲同步每轮最多 36 个对象或 3.5 秒，有进展时缩短下一次间隔。退出、换人或开始播放时可中断。清除应用数据或卸载会清空缓存。
- 隔离回放将 63 条旧记录和 145 条当前记录分 57 轮同步，重新建立实例并断开读取服务后逐角色检查。电视上的实际覆盖和复测见[验收记录](verification.md)。

~~~powershell
python -B -X utf8 -m unittest tools.test_visual_feed
$env:GHOSTEN_VISUAL_REPLAY = "$env:LOCALAPPDATA\GhostenTV\visuals-stage"
flutter test --no-pub --flavor living --dart-define=LIVE_CATALOG=true test/visual_feed_replay_test.dart test/visual_feed_test.dart
~~~
