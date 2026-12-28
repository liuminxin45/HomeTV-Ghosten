# 本机 Codex 用量

直接问当前电脑上的 Codex「今天电视用了多少 token」「本月语音查资料消耗多少」「最近一周按天看」即可。查询时请在本仓库执行下面的 Python 3.11+ 脚本，默认仅汇总电视任务。该脚本只读，不会调用模型，也不需要开启电视。在其他目录可将脚本路径写成 `D:\Leo\HomeTV-Ghosten\tools\living_agent\codex_usage.py`。

```powershell
python -B tools/living_agent/codex_usage.py
python -B tools/living_agent/codex_usage.py --period today
python -B tools/living_agent/codex_usage.py --period month --task voice
python -B tools/living_agent/codex_usage.py --start 2026-12-17 --end 2026-12-23 --daily
```

默认本月。支持 `today`、`yesterday`、`week`（本周一至今）、`month` 和 `all`。自选区间含首尾，按电脑本地日期，以命令结束日入账。按任务筛选支持 `identify` 疑难片名整理、`catalog` 公开查名、`follow` 追剧（含增量、试查）、`rescue` 按需查找夸克候选和 `voice` 语音委托的 Codex 后台核验。实时语音走当前选定的千问或豆包，按[实时语音账本](../../docs/living/v276/SPEC.md)另行核算。

## 统计口径

- 只取 [Codex CLI 的完成事件](https://developers.openai.com/codex/noninteractive/) `turn.completed.usage`。输入含命中缓存的部分，输出含推理。总量只加输入和输出，不能再加缓存、推理字段。部分 CLI 版本没有细分数据，这些字段按 0 展示。
- `calls` 为执行次数，`turns` 为收到用量的完成轮数。完成、失败、取消和超时指 CLI 进程状态，与业务是否成功分开。即使后续校验未通过也纳入已报告用量。`unreported` 是没有收到用量的执行次数，这些消耗未知。返回时有缺报应注明为已知合计，不能视作免费。Token 数不直接换算订阅额度或金额。
- 自 2.7.5 首次运行这些任务后，在当前用户 `%LOCALAPPDATA%\GhostenTV\living-agent-v1\codex-usage.sqlite3` 按日期、固定任务类型、执行状态累加，仅存数值。没有提示词、片名、查询词、回复、音频、会话标识或密钥。电脑没有对电视端开放用量接口。统计写入异常不阻断任务，进程异常终止、磁盘不可用时可能漏记。旧版任务使用临时会话，历史消耗无法补算。空表的 `first_recorded_day` 为空。

## 可选的本机会话核对

只有用户明确要查开发会话或本机用量时再扩大范围。

```powershell
python -B tools/living_agent/codex_usage.py --scope current --period today
python -B tools/living_agent/codex_usage.py --scope sessions --period today
python -B tools/living_agent/codex_usage.py --scope machine --period month
```

`current` 按当前进程的 `CODEX_THREAD_ID` 查询当前线程，不含独立子线程。`sessions` 只读当前用户 `CODEX_HOME`（默认 `~/.codex`）保留下来的会话与归档，包含各自保留的子线程。`machine` 合并以上保留会话和使用 `--ephemeral` 的电视任务，分别列出来源。使用本地 `event_msg.token_count` 累计值逐次求差去重，不复制聊天或生成额外索引。大范围统计可能需要数十秒。日志格式改变、缺失、清理或尚未写入，非当前用户以及其他无日志的临时任务都可能造成缺口。此项仅为可观测用量，不代表账号总账。
