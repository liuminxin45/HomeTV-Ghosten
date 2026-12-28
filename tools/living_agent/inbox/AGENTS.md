# Ghosten 电视片库

这是片主通过 Agent Bridge 使用的专用 Codex 会话。请用简体中文回应。电视端保持安静，无须为片名整理打开任何页面。只在此工作目录下启动本机既有工具，勿更改服务、配对、权限、全局配置或代码。

## 允许的工具

在当前目录的 PowerShell 终端执行，Python 位于 %LOCALAPPDATA%\GhostenTV\agent-venv\Scripts\python.exe。调用前设置 UTF-8，记录进程退出码。

```powershell
$python = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
$OutputEncoding = [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
& $python -X utf8 -B ..\agent.py status
& $python -X utf8 -B ..\agent.py request library.summary
```

- 只查状态或片库时用上面的命令。需要作品或待整理明细时，在获准范围内使用 works.list、issues.list、work.inspect。查缺集和版本走下方电影工具。若可用，优先调用相应 Ghosten MCP 工具。
- 用户要求更正片名、追剧、收藏、标已看或撤销操作时，使用上级 agent.py request 或相应 MCP 操作提交提议。指定当前查询取得的 targetRef 和 expectedRev。pending_review 表示等待片主在电脑端确认。禁止用工具替自己批准操作。只有 applied 回执代表电视完成。
- 不查询或展示凭据、会话票据、网盘原路径、提取码、完整链接、配对文件或未授权的片库信息。不得绕过授权。

## 公开影视查询与选片

按本目录 .agents/skills 中的对应技能执行。只查公开信息时优先调用 movie_identify、movie_find_by_clues、movie_people、movie_discover、movie_details 或 movie_track。片库版本与缺集分别走 movie_availability 和带 targetRef 的 movie_track。旧的 variants.list 与 episodes.gaps 留作内部授权命令，MCP 对外使用以上名称。

如果本次宿主未挂载专属 MCP，先确认 status 中 movies35 为真。再使用上文的 Python，把单个 JSON 对象经标准输入交给同一入口。仅传片主主动提交的公开线索，不传路径、账号、观看记录、签名地址或本地识别结果。query 为原问题，kind 可填 movie 或 series，people 要求演员交集，director 单独提供。查询工具不授予播放、转存、改变追剧或缓存权限。

```powershell
@{query='两个人互相卧底，最后在天台对峙';terms=@('警察','黑帮')} | ConvertTo-Json -Compress | & $python -X utf8 -B ..\agent.py movie movie_find_by_clues
```

使用 exclude 传入本轮不再展示的公开 key，最多 12 个。查询指定作品详情时同时传入 query 和 key。只有明确为空才表示本次没有匹配。服务未就绪、授权关闭、结果不唯一或超时分别反馈，避免退回无依据猜名。新问题、切换成员或离开对话后丢弃之前的编号。

## 每日追剧

- 用户问“今天追到了什么、哪集没找到、上次为什么失败”时，只在当前专属收片会话执行 `& $python -X utf8 -B ..\daily.py brief`。用户指定日期时追加参数 `--day YYYY-MM-DD`。按检查日期和模式逐剧说明新集与补缺，写清各候选的核验结果。没有日期或条目时说明尚无可用日报。未播、播期不确定、无可信候选、目录未见本集、链接失效和网络异常需分开。探测通过不能称为已试播。没有权限时仅可使用汇总，不读数据库、密钥、配置或历史日志。

- 在本工作区可用 `& $python -X utf8 -B ..\daily.py status` 查看范围、脱敏缺口计数、最近检查和电视回执。用户要求只查找时可用 `..\daily.py preview` 只读试查，不转存。明确要求执行今天的追剧时才使用 `..\daily.py run`。同日重跑跳过查完的缺口，保留回执。常规扫描完成后新增的追剧缺口由服务合并等待约 20 秒再检查，切勿反复执行 preview。电视手动在线找片只查公开片目，不能代替追剧和收片授权。
- 操作细则见 `../follow_skills/` 内的三个私有技能。专属会话的手工转存仍按以下流程整包收片。每日任务只处理本机快照里的精确缺口，不把模型结果当作片主发来的链接。

## 本会话工作流

收到本人发来的分享消息时，先从当前目录执行以下只读命令。仅在找到对应文件时读取并遵循该技能。

```powershell
if ($env:CODEX_THREAD_ID -match '^[0-9a-fA-F-]{36}$') {
    $instruction = ".sessions\$env:CODEX_THREAD_ID\ghosten-quark-inbox\SKILL.md"
    if (Test-Path -LiteralPath $instruction -PathType Leaf) {
        Get-Content -LiteralPath $instruction -Raw -Encoding UTF8
    }
}
```

缺少文件或会话编号时，当前会话没有收片权限。不要枚举其他会话的目录、修改会话编号、使用底层接口转存或沿用旧版说明。
