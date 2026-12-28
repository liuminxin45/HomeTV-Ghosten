# 2.7.5 · 一键语音与家庭电脑用量

[本机 Codex 统计](../../../tools/living_agent/CODEX_USAGE.md) · [麦克风硬件记录](microphone-hardware.md) · [搜索权限](../v274/SPEC.md) · [实测](verification.md)

> 本页记录 2.7.5 的历史行为。当前模型选择、配置和预算以 [2.7.6](../v276/SPEC.md) 为准，旧版普通识别降级已移除。

## 入口与反馈

搜索页只保留一颗麦克风按钮。仅限当前配对的成人档案、联网搜索开启、公开范围。焦点提示音频将交给豆包处理。明确按下才启动，第一次由 Android 申请录音授权。手机输入、键盘和本地搜索不依赖语音服务。系统小 T 键是否透传由电视固件决定。禁止热词常听与离线模型。

字幕、音量波形在独立的局部渐变层绘制，沿用 TvTween 和减少动态效果。支持插话时清空音轨，设备无法启用系统回声消除时，播报期间用静音帧隔离回授，按确定或返回可停止。待机无帧循环。离开页面、按键结束、切换成员、撤权、开始播放、进入后台和超时都要释放。首句等待约 10 秒，播完后约 8 秒追问，活动会话最长 115 秒。再次打开须重新校验授权。

## 数据与意图

- 电视以 16 kHz 单声道 PCM16、20 ms 帧经现有双向 TLS 和授权引用传输，电脑使用独立的 101 升级通道连接豆包。每个配对同时仅一条流。PC 向电视回送字幕、工具请求及 24 kHz PCM16。密钥只能在 Windows 当前用户 DPAPI 下解密。电脑及电视不持久化语音、转写、合成音频或工具参数。用户说话内容交给豆包，明确提交的公开片名会进入已启用的订阅，公开影视查证问题会交给 Codex。
- 中间结果只预查当前家庭片库。已确认的明确搜片命令或本机精确片名立即发起统一搜索，不等待语音回答。普通语音识别模式只搜片。全双工模式允许检索、推荐、观看记录、播放、公开资料核验、状态与取消。每轮至多一次操作。换轮、关闭、切换成员、过期回调均不能执行旧操作。
- 播放需最终转写明确要求播放或选择，按可见序号、精确作品或明确续看定位。选集以唯一季集为准。无匹配、同名歧义、缺集、跨季冲突留在界面确认。历史只在电视显示，禁止将私人片库、观看进度、账号、链接及路径作为上下文回传。
- 需要查更新、播出安排和画质时，家庭电脑独立执行受限的只读 Codex 网页检索，校验公开依据，最长 120 秒。任务可在关麦后继续。正在查询时会显示通知，搜索页关麦后按返回可取消。通过授权复验才显示结果，仍在对话且没有打断时可朗读。已播放时不唤醒麦克风。无网盘写入、自动追剧或任意命令调用权限。

## 维护

电脑使用 Python 3.11+，安装 tools/living_agent/requirements.txt。使用现有已配对服务。在 tools/living_agent 目录执行以下命令。密钥仅通过隐藏输入写入，不得放入命令行、APK、清单、截图或日志。

```powershell
python -B voice_config.py --set-key
python -B voice_config.py
python -B voice_config.py --budget 30 --mode auto
python -B voice_config.py --mode asr
python -B codex_usage.py --period today --daily
```

默认 30 元为全双工月预算。按 PC 当地月份依据用量回执和未回执的音频估算，服务商账单可能有差异，正在生成的回复可能跨过限额。低价 ASR 独立计费，需要另开资源权限。预算用尽或全双工建连失败后，下一次或未发音前可转普通识别。已经上传的音频不得重传。备用失败时保留手动输入。电脑的 voice-last.json 仅保存最近会话的相对时序、帧数、模式、AEC、工具次数和错误码。

[豆包全双工](https://docs.volcengine.com/docs/doubao-voice/end-to-end-real-time-voice-full-duplex-version?lang=zh) · [流式识别](https://docs.volcengine.com/docs/doubao-voice/bidirectional-streaming-automatic-speech-recognition-websocket?lang=zh) · [官方用量](https://docs.volcengine.com/docs/doubao-voice/billing-instructions?lang=zh)
