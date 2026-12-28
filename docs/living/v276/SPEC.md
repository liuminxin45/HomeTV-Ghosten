# 2.7.6 · 客厅实时语音

在 [2.7.5](../v275/SPEC.md) 的成人公开搜索、主动开麦、配对、权限隔离和 [Codex 独立统计](../../../tools/living_agent/CODEX_USAGE.md) 基础上，以下约定替代旧版的单一供应商与普通识别降级行为。

## 本机选择

默认使用阿里云百炼北京的 `qwen3.8-omni-flash-realtime`。用户在 Codex 明确要求切到豆包时，才选择豆包 Seeduplex 3.0 全双工 `1.2.6.1`。选择持久保存在电脑端，后续会话沿用，直到明确改选。电视端没有模型选择器，语音模型和影视工具均不能改选。缺密钥、无权访问、服务故障和预算耗尽都保留键盘，不重传音频、不换模型。豆包普通流式识别已删除，只保留历史费用统计。

在家庭电脑双击仓库根目录的 [配置千问语音.cmd](../../../配置千问语音.cmd)，按提示输入北京业务空间 ID 和同空间 API Key。官方文档要求业务空间专属域名，业务空间 ID 通常以 llm- 开头。API Key 管理页面上的纯数字编号不能当作该域名。本机本次实际配置为 dashscope-beijing，显式指定北京公共接口。该选项只使用 wss://dashscope.aliyuncs.com/api-ws/v1/realtime，并且要求 session.created 返回所选模型全名。没有在两个地址之间自动重试。仅与千问握手并核对会话配置，不调用麦克风。成功后用当前用户的 Windows DPAPI 加密存储到本机专用目录。配置凭据不改变显式选择。不要把凭据放进会话、日志、命令行或 APK。

在仓库根目录通过已安装的代理环境执行以下命令。第一行设置当前终端的解释器，第二行查询选择、配置状态和账本。后续两条按明确指令择一执行。

```powershell
$python = "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe"
& $python -B tools/living_agent/voice_config.py
& $python -B tools/living_agent/voice_config.py --provider doubao
& $python -B tools/living_agent/voice_config.py --provider qwen
```

维护时可用 `--set-key doubao` 在本地隐藏输入火山语音密钥，`--budget 30` 设置两个实时模型合计的月上限。用量按电脑当地月、响应回执及未回执估算，不能代替厂商账单。千问统计包含文本和音频双向消耗。旧 duplex 行仍代表豆包，asr 行只供查旧账。切换供应商不能恢复预算。查询生效状态用同目录的 `agent.py status`，区分 voiceProvider、voiceConfigured、voice275 以及真实云端对话。

## 开发约束

- `voice_config.py` 读取选择和对应的凭据。每次连接只读取一次选择。`voice_cloud.py` 按配置分发，`voice_stream.py` 统一 PCM 节奏、取消、工具、限额、错误清理。两种供应商各自处理协议，不能访问影视库或直接调用 Codex。
- TV 在麦克风启动前校验授权和所选供应商，握手声明支持的模型。旧 TV 的提示限定豆包，不能连接千问。新 TV 收到 ready 时核对 provider 与 duplex，出现变化即停止并丢弃待发音频。PC 单次会话只连一个云端，禁止跨域重定向。
- 千问固定连接配置时验证的北京接口。session.created 后发送配置，session.updated 后才允许上传。输入 16 kHz，输出 24 kHz，单声道 PCM16。qwen3-asr-flash-realtime 是官方要求的会话内转写字段，没有第二条识别连接。使用服务端 VAD，停顿阈值 950 ms，转写预览按 text + stash 整句更新。每轮至多执行一次受限操作，工具只在转写确认及响应完成后下发。打断时使旧话轮失效，迟到回复不能播音或派发工具。主动播报只提交受限公开结果，禁止调用工具，模型朗读可能改写原文。
- 旧版与新版首轮升级需同步家庭电脑和电视。两端更新后，再次明确切换只需变更本机设置，下一次按麦克风时生效。在真实云端验证找片、问答、工具、打断和回执前，不能宣称端到端可用。

## 协议依据

[千问 WebSocket](https://help.aliyun.com/zh/model-studio/omni-realtime-websocket-access) · [客户端事件](https://help.aliyun.com/zh/model-studio/client-events) · [服务端事件](https://help.aliyun.com/zh/model-studio/server-events) · [文本输入](https://help.aliyun.com/zh/model-studio/omni-realtime-go-sdk) · [北京计价](https://help.aliyun.com/zh/model-studio/model-pricing) · [豆包 Seeduplex](https://docs.volcengine.com/docs/doubao-voice/end-to-end-real-time-voice-full-duplex-version?lang=zh) · [本次验证](verification.md)
