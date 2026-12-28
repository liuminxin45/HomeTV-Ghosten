# 试运行日志 · PC、家庭缓存和升级服务

## 3.11 资源与播放

电脑 rescue.anynab 使用 candidates 统计去重前通过本渠道筛选的候选数，无匹配为 skip。关闭时无请求。群晖 cache.window 计一条临时读取的 http、bytes 及耗时，旧 cache.stream 仍表示完整对象。两者均不能用于推断真实播放进度。禁止记录原始站点返回、头、路径、来源密钥、配对信息与书签。按既有 7 天、单卷 1 MiB、最多 8 卷的上限滚动。


## 3.5 统一找片

- ai.film_index 统计单次公开索引查找耗时，count 为本次本地候选数。命中为 ok，无结果为 skip，初始化异常为 error。热查询、首次建库、后台预热和真实语音响应时间分别验收。
- 3.12 的公开目录镜像复用 ai.film_index。写入成功报 ok，网络盘 I/O 错误报 warn 和 reason 1，等待 900 秒后重试。其他异常报 error 和 reason 2，正常检查间隔 300 秒。镜像事件没有查询 count，不计入用户查找耗时。保留旧快照，禁止在日志附带路径或异常正文。
- ai.film_sources 统计一次并发资料核验耗时。targets 为计划来源数，failed_batches 为未成功完成数，count 为合并后候选数。部分失败时整体可为 ok，须同时看失败计数。跳过为 skip，取消为 cancel。来源返回与片源可播放性独立。
- 票据 HTTP 交换沿用 ai.search_api 和 ai.research_api。仅真正启动的 Codex 查询进入 ai.catalog 或 ai.voice 与原有用量账本。沿用当前日志滚动和脱敏协议，禁止为电影搜索另写原始文本日志。

## 3.2 隔离调试

PC 记录 lab.guard、lab.preview、lab.probe、lab.queue、lab.install、lab.hardware。preview 的 count 为离屏场景数，warn 表示画面有变化。guard 的 skip 为保护性等待，queue 包含领取到本次处置结束的时间，成功表示对应任务已核实或已采样，不能当作硬件性能达标。install 只统计独立包安装。probe 记录独立显示与离屏往返自检。hardware 记录一次前台租约，取消与失败分开查看队列。只使用事件、状态、毫秒及计数，禁止写入会话令牌、设备身份、图片、按键或业务资料。详见[调试协议](../v320/SPEC.md)。

[共享实现](../../../tools/trial_log.py)只依赖 Python 3.8 或更高版本的标准库。修改 Python 服务前检查该文件的 EVENTS、METRICS 和 STATUSES。电视或采集端同时更新对应的白名单，并用老版本样本测试向后兼容。

## 存储与生命周期

| 进程 | source | 存储位置 |
| --- | --- | --- |
| 家庭助手、每日追剧、电视实测工具 | pc | %LOCALAPPDATA%\GhostenTV\trial\pc |
| PC 校验、发布、家庭更新镜像 | release | %LOCALAPPDATA%\GhostenTV\trial\release |
| 群晖家庭缓存 | nas | GhostenMedia/runtime/trial |
| 群晖升级服务 | release | GhostenUpdates/trial |

群晖以实际 --root 为准。文件名采用 trial-YYYYMMDD-NNNNNN.jsonl，日期为 UTC，六位卷号从 000000 开始。每个目录按日或 1 MiB 切卷，仅保留当日与此前 6 个 UTC 日期，最多 8 卷，共 8 MiB。使用容量和日期中更早到达的条件。启动、每批追加、空闲每 600 秒以及结束时检查。进程全部关闭期间，旧卷留到下一次启动时清理。多个实例在写线程持有同一目录的文件锁，其他文件、目录、符号链接、重解析点、硬链接不参与清理。最后一条因断电不完整时不继续追加到该卷。

每个进程有独立随机 run，seq 只在该进程中递增。Python 服务当前 build 为 1，指记录器接入代次。不能将它解释为客厅版 APK 的构建号。业务线程仅做固定字段检查和非阻塞入队。每个写线程最多缓冲 512 条，每批最多 96 条。队满或写失败会计数，恢复时尽量写出 trial.dropped 的 count。连续无法写入时不能保证留下记录，排查时同时检查剩余空间、文件权限和活跃进程。

正常退出必须先停止生成事件，在最外层 finally 中调用 trial.stop()。该方法提交 service 结束事件，然后给写线程最多 3 秒排空队列。atexit 为兜底。强杀、断电或磁盘持续无响应时可能缺失末批。退出时不要清空目录，不要引用其他日志、凭据或缓存本体。

## 接入

~~~python
import time
from trial_pc import log as trial

# 仅由服务入口运行一次。单元测试使用临时目录或保持默认关闭。
trial.start("pc")
try:
    started = time.monotonic()
    try:
        perform_identification()
    except Exception:
        trial.record("index", "identify", "error", started=started)
        raise
    else:
        trial.record("index", "identify", started=started)
finally:
    trial.stop()
~~~

同一调用只使用 started 或 ms 之一。started 是 time.monotonic() 的秒数起点，ms 是非负毫秒，最高 604800000。metrics 最多 24 项，只收固定键和 0 到 10¹² 的有限数值。布尔开关转成整数 0 或 1。模块与事件必须是允许的配对。未知事件和不合法指标整条丢弃。禁止将路径、片名、下载地址、任务编号、语音、提示词、模型输出、密钥、异常文案或请求头编码成数字塞入指标。

跨端请求可携带 X-Trial-Trace，只有单一、恰好 16 位小写十六进制随机值会被接受。缺失、重复或无效的值直接忽略，不参与权限判断。用 trial.bound() 为请求创建临时作用域，用 trial.capture() 传递给新线程。业务队列显式传递 trial.current()。缓存任务只在内存保存这条关联，重启恢复的任务可能没有 trace。禁止将账号、文件、URL 或已存在的任务哈希当作 trace。

## 口径与故障定位

| 模块 | 事件与含义 |
| --- | --- |
| trial | service 的 start 和 ok 表示记录器开始与正常结束流程。失败启动可见 error。dropped 的 count 为损失估计。 |
| agent | capabilities、admin、commands、profile、visual、request 分别为配对能力、本机管理、指令、媒体端点配置、视觉资源、其他请求。commands 可能有预期内的长轮询。 |
| index | batch 提交和 result 查询是 HTTP 时间，identify 为工作线程执行加本地校验。不要相加作为一次请求的总耗时。 |
| ai | identify、catalog、voice、rescue、follow、other 表示对应任务的 Codex 子进程计时。search_api、research_api 是快请求或轮询。子进程成功不代表找到了可播内容。 |
| voice | connect 为升级握手，session 为语音会话，tool 为本机工具往返。ready_ms、partial_ms、final_ms、audio_ms 是从进入会话到首次就绪、局部转写、最终转写、音频返回的累计时间。具体阶段未到达时省略。turns 与 tools 仅计次数，不含内容。 |
| rescue | start、poll、ack、cancel 为单次找源协议。65 起 warm 为申请预热，pansou 为后台检索，candidates 计筛选出的候选数量，二者均无写入权限。discover 计候选查找，candidates 为候选数。没有候选时使用 skip，仍须查看电视端核验结果。 |
| follow | daily 为每日执行或预览，increment 为增量复核，exchange 为电视数据交换。targets、candidates、failed_batches 为目标、候选、失败批次。 |
| cache | health、submit、query、priority、cancel、stream、request 为群晖请求。stream 的 bytes 统计实际写出的媒体字节，HEAD 为零。download 为一次下载尝试，bytes 是累计写入，night 为夜间标记，attempt 为当时的重试计数，queue 为当前所有任务数，含 ready。evict 每完成一整部记录一次，count 为该组条目数，bytes 为复测可用额度增量，最多记录 10^12 字节，释放后没有净增量记 warn。download 的 reason 9 含等待可回收空间，等待期间不删除被保护的分集。 |
| release | verify、publish 分别为包校验和发布过程。manifest、apk 为更新服务传输，bytes 计媒体响应体的字节。request 为其余请求，路径一律不入日志。 |

cache.download 的 reason 使用下表。恢复时先查看失败类型与重试次数，再看详情。不能用一次网络异常断定片源不可用。

| 编号 | 含义 |
| --- | --- |
| 0 | 没有失败 |
| 1 | 上游网络异常 |
| 2 | 地址过期 |
| 3 | 存储异常或空间不足 |
| 4 | 不支持的媒体或传输 |
| 5 | 完整性检查失败 |
| 6 | 任务中断 |
| 7 | 需要刷新地址 |
| 8 | 主动让路、夜间窗口结束或停止 |
| 9 | 其余受控错误 |

http 是状态码。连接断开时 499 为本地记录值。2xx、3xx 和语音升级 101 记 ok，408、504 记 timeout，409、429 记 warn，其他错误记 error。HTTP 通过只代表协议请求完成。任务结果另看对应业务事件。聚合时先按 source、module、event 分组。不能把长轮询、流式连接和普通请求一起算 P95。

## 部署与复测

群晖的两个独立目录各放自己的服务脚本及相同版本的 trial_log.py。启动脚本先校验两份文件的摘要，使用非管理员、私有目录和隔离模式 -I -B。服务脚本仅加载同目录的固定模块名，缺少可选记录器时仍可兼容旧部署。升级服务只提供预定义的四个更新文件，缓存只允许 API 和固定媒体标识，日志目录不可通过 HTTP 访问。使用管理员已获授权的本地文件访问方式查询，不要临时开启目录列表或静态文件服务。

~~~powershell
$py = "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe"
& $py -B -X utf8 -m unittest tools.test_trial_log
& $py -B -X utf8 -m unittest discover -s tools/living_agent
& $py -B -X utf8 -m unittest discover -s tools/living_cache
& $py -B -X utf8 -m unittest discover -s companion
~~~

回归包含并行发布进程退出排空、写入受阻、损失计数、七个 UTC 日期、容量、残行恢复、空闲清理、非日志保护、请求关联、隔离导入及固定升级路由拒绝日志请求。测试不得触发用户真实转存或升级。


## 语音回执扩展

2.9.10 的 X-Voice-Outcome 只供配对电视回传当前轮数值和枚举。PC 端原有 voice.tool 仍仅统计模型实际调用，可能为零。电视主动选片见 voice.decision。文字对话仅进入经本机单独授权的[加密记录](../../../tools/living_agent/VOICE_HISTORY.md)，不进入本协议和 voice-last.json。
