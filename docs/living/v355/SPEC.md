# Ghosten 客厅版 3.5.5 统一找片

用户可以说「上班和下班的记忆分开了，那部剧叫什么」，继续说「换一批」或「第二个」。明确说「播放聪明镇」时直接按作品和集数检索。只记得场景时先确认作品，再找当前成员可用的版本。

## 3.5.1 作品与影人身份

[film_records.py](../../../tools/living_agent/film_records.py) 是首映修订规则的来源。来源分类、发行编号、标题、原日期四项一致才纠正。维护后运行 `python -B tools/living_agent/film_records.py`，同步 [public_releases.dart](../../../lib/pages_tv/living/public_releases.dart)。原始来源编号保留，既有想看、进度、来源和私有片名无需迁移。

- 作品有 key、类型、原始首播年、姓名和外部编号。先检查类别、年份和同一来源编号冲突。共同编号可合并，没有共同编号时只对跨来源的同年同类且标准名或别名相交的记录尝试合并。存在多个可能对象时保留候选。不同年份与翻拍分开。首映年未知时只提供拼写线索，不造年份。
- 已识别的出演者按交集过滤。导演单独筛选。合拍导演、名字后附职务、中文和英文姓名分别处理。Wikidata 人名须唯一匹配且具备影视职业信息，TMDB 优先以已知作品的 TMDB 编号、IMDb 编号和首映年份交叉验证，在演员表或导演名单中取唯一同名人员编号。没有这项证据时，只接受人物检索里的唯一精确匹配，再对作品表取交集。无法消解同名时不把猜测写回个人片库。
- [public_works.json](../../../tools/living_agent/public_works.json) 提供小规模人工核对的公开资料。日常资料来自随包目录和探索增量。个人影视文件、会员信息及播放路径均不进公开索引。

## 3.5.2 中文检索

[FilmIndex](../../../tools/living_agent/film_index.py) 在电脑使用 Python 自带的 SQLite FTS5。目录内的 public-search35.sqlite 只存标准化公开作品和检索索引。初始化校验随包数据、别名、多音字表和索引规则指纹，变化后重建派生表并回放公开增量。探索每天已有的请求同时提供未被前端选入百张海报的合格候选。单轮最多接收 1600 条，滚动保留 20000 条增量资料，不触碰 NAS 媒体缓存。

首选标准名及别名，随后按繁简、多音字首字母和有限拼写差异查候选。数字不同不做近音合并。中文剧情使用相邻二字词、连续片段、同义表达和 FTS5 BM25 排序，弱线索可返回空。人物、题材、地区、年份、类型和最低分是筛选条件。积极结果最多五条。详细资料使用原 key，未知 key 不自动指向相似作品。

## 3.5.3 单一服务及公开资料源

电视 POST /v1/search，轮询 /v1/search/poll，取消 /v1/search/cancel。电脑命令行和 stdio MCP 通过管理端本机双向 TLS 调用同一个 [FilmResolver](../../../tools/living_agent/catalog_search.py)。电视和电脑各保留可取消的请求票据，共享一份解析器和公开库，互不抢占。配对授权要求 identify、titles、metadata。指令和结果不持久化，短期候选对象不含原始提问。服务在撤权时清理任务，过期和迟到结果丢弃。

| 数据来源 | 采用的证据 | 限制 |
| --- | --- | --- |
| 本地公开索引 | 精确名称、译名、首字母、演职、场景 | 简介和人物资料覆盖随增量增长 |
| 360 与豆瓣 | 中文资料、分类、演员和区域发行 | 未公开保证可用性，空结果、拒绝与超时分开处理 |
| TVmaze | 剧集编号、演员、播出状态、下一集 | 无排期时不推断日期 |
| Wikidata | 影人、出演与导演关系、作品编号 | 限可信编号的固定查询，完整编号齐备时略过重复核对 |
| TMDB | 类型与日期发现、影人作品交集、详情与剧集资料 | PC 找片和探索共用当前 Windows 用户的 DPAPI 凭据。进程变量 `TMDB_READ_TOKEN` 可覆盖，显式空值停用。缺失时跳过。只向 TMDB API 请求头附加读令牌 |
| Codex | 直接资料仍不足时的公开证据 | 仅一次任务，只接受该次真实检索返回的 HTTPS 引用。无可靠证据允许留空 |

Codex 兜底通过 CLI 随包模型目录减少启动时的网络等待。只启动受控的 CLI 临时子进程。处理器在完整 turn.completed 后校验本轮工具、证据和最终结构。仅收到中间文字、异常、超时或取消均不视为成功。用量沿用本机账本，各种情形按调用记录一次。

[公开适配器](../../../tools/living_agent/film_sources.py) 只访问固定地址，禁用重定向。并发四个工作线程，最多八个占位，总等待预算八秒。拒绝、未授权和限流按站暂停五分钟。保留已确认的其他结果。资料服务失败不影响电视已有的精确片名和本地搜索。问上映年、导演、演员、剧情和播出计划优先走同一资料服务，只有无法回答的事实问题才进入单次公开核验。

## 3.5.4 电视会话工具

[专属会话](../../../tools/living_agent/inbox/AGENTS.md) 使用 [项目内技能](../../../tools/living_agent/inbox/.agents/skills) 和 [MCP 协议](../../../tools/living_agent/agent_mcp.py)。工具仅返回资料或已有读取回执，不审核、不转存、不下载、不自动播放。

| 工具 | 主要输入 | 返回 |
| --- | --- | --- |
| movie_identify | query、kind、since、until | 正式名、别名、年代和作品 key |
| movie_find_by_clues | query、terms、people、director | 情节、台词、场景候选 |
| movie_people | query、people、director | 多演员共同出演或导演作品 |
| movie_discover | query、kind、since、until、score、exclude | 筛选后的作品 |
| movie_details | query、可选 key | 演职、简介、公开编号和可用图像 |
| movie_availability | targetRef、offset | 当前成员的版本记录 |
| movie_track | query 或 targetRef，二选一 | 公开播出信息或当前成员的缺集记录 |

query 必填的公开操作只接受用户主动提供的公开问题。targetRef 来自本轮本人已授权的 works_list。私有读取还需要 management，并以电视 applied 回执为准。查到版本数不能证明可播放。工作目录为 tools/living_agent/inbox。宿主未加载 MCP 时，标准输入的 JSON 经相同工具派发。PowerShell 须使用 UTF-8。

~~~powershell
$python = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
$OutputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
& $python -X utf8 -B ..\agent.py status
@{query='刘德华和梁朝伟一起演的电影';people=@('刘德华','梁朝伟')} | ConvertTo-Json -Compress | & $python -X utf8 -B ..\agent.py movie movie_people
~~~

发布时让电视端与 PC 服务使用同一版。现有配对和权限保留。确认 status 中 movies35 可用后再验收真实家庭链路。不要创建第二个正式 Agent、改动 Agent Bridge 或把本机配置加入全局。旧 recommend 三片名接口、search27 分支、variants_list 和 episodes_gaps MCP 入口均已移除。内部片库命令仍走既有成员权限和回执。

## 3.5.5 千问语音与电视交互

1. [SearchPage](../../../lib/pages_tv/living/search.dart) 优先识别明确的播放控制、屏幕序号、退出与取消。临时转写只预热本地结果。新一轮剧情找片以最终转写为准，千问的 find_movie 只补充结构化线索。
2. 同轮只发起一次请求。模型没有及时提供工具参数时，450 毫秒后使用已确认的原话。查询阶段依次按实际情况显示找片、核对资料、AI 接管。返回、插话、切换成员、撤权或页面离开后，旧候选不能重新出现。
3. 复用搜索页，显示编号、受限海报、标题、类型、年份和选中项摘要。换一批保留有效约束并排除最近拒绝的作品。序号只能选择当前屏幕可见项。未选中前禁止向片源站发送推测片名。
4. 确认作品后交给原有 MediaSearch 汇集本地、网盘、NAS 与订阅版本。片名推测、可用性记录、用户的播放授权和实播成功分别判断。儿童、私有路径及关闭联网的档案不得触发外发。

日志沿用 [PC 事件](../v297/services.md) 和 [电视事件](../v297/modules.md)。验证见[本版记录](verification.md)。
