# 客厅版 2.9.6 验收记录

日期为 2026-12-23。源码位于 HomeTV-Ghosten。构建成功、家庭服务器已上线、电视端待安装验收。

## 发布

| 对象 | 结果 |
| --- | --- |
| 客厅版 | 2.9.6，56，ARMv7，161324898 字节 |
| 更新助手 | 1.2.54，20466，163391788 字节 |
| 官方播放器 | 保留 2.4.7，20407 |
| 群晖升级源 | 原子发布成功。按 latest.json 从 18765 端口下载完整助手 APK，SHA-256 与本机构建和清单三方一致，见[回读结果](release.json) |
| PC 家庭助手 | 更新启动，状态返回 rescue29 已启用。语音供应商仍为千问。设备已配对，媒体配置与当前授权一致 |
| 群晖缓存服务 | 家庭专用目录 GhostenCache，DSM 普通用户启动，开机任务已启用，启动脚本校验程序摘要，运行时 Python 3.8.15。HTTPS 18766 已认证请求成功，未授权访问被拒绝 |

第一轮发布 55 后增加原生连续码率采样、配对变更与联网搜索撤回保护。最终以 56 为准。两次发布均已完整回读。测试样片已清理。

客厅版 SHA-256 为 df8173a31d6f1048867f813f099b59322fb3c44f97dc0538a257be5ec8d6c8c0。助手 SHA-256 为 18cbd86218f271d20720a4d5b4b4e7b54c8de25bb0b7d42c6d95040efe9fa74e。APK 内嵌版本、签名、包名、电视入口及架构已由发布脚本复核。

## 实际运行的数据

- 群晖下载了两段公开测试短片。脚本分别在文件头尾交替请求 64 KiB，10 次 HTTPS Range 均为 206，耗时 15 至 78 毫秒。见[样片读数](nas_ranges.json)。这项数据仅衡量 PC 到群晖的请求，不能推算电视起播耗时。
- 已在真实 NAS 的非夜间时段验证排队、切到立即下载、播放优先和恢复。排队期间与让路期间字节数均为零，解除暂停后下载 788493 字节，随后仅删除该测试任务。见[队列记录](nas_queue.json)。跨 01:00 与 07:00 的边界用模拟时钟测试，未等待整晚或重启家庭 NAS。
- 在独立客户端读取 1 MiB 后主动关闭连接，再发 Range 接上剩余内容。和重新完整下载的 4372373 字节逐字节相同。PC 的 FFmpeg 对 52.21 秒 H.264/AAC 短片完整解码并跳到 20 秒继续解码通过，见[解码结果](desktop_decode.json)。这次测试没有调用电视解码器。
- 本机真实 Codex CLI 只查公开动画短片 Sintel，耗时 56.7 秒，返回无匹配，见[隔离检索结果](agent_sample.json)。没有转存或改动真实夸克账号。已确认 CLI 和结构化空结果链路。真实命中、转存、入库及接续尚未串联验收。

## 回归

- Dart 静态检查覆盖 lib/pages_tv/living、lib/main_living.dart 和 test，零问题。最终全套 Flutter 用例 540 项通过，开启真实片库构建开关，包含真实配对档案读取群晖样片、回环转发、HEAD、Range 和撤销租约。
- Python 共 233 项通过，其中家庭助手 161、缓存服务和配对 25、发布服务 28、帧统计、播放验收和视觉数据 19。助手 Android release 单元测试与正式构建成功。两个项目内技能均通过 quick_validate.py。
- 断流、重试、卡顿判定、手动锁定、不跨版本、替代源失败回滚、重复授权、过期任务、目录和容量异常均使用受控样本和模拟平台通道覆盖。具体播放器判定见[player.md](player.md)。

## 真机状态与复测步骤

雷鸟鹤 7 Plus 26 款显示助手 20464、客厅版 54。另一个应用处于前台播放，未发送按键、启动助手、切换前台或修改系统音量。已只读确认 local.hometv/.IdleCheck 任务 18765 注册，每六小时调度，受系统空闲、联网、熄屏和无音频等条件约束。安装分两个检查周期，先升级助手，再升级内置客厅版。不能保证待机时刻和自动安装结果。

以下步骤限已确认空闲的设备。先核对安装后的包名、版本与 APK 摘要。执行 tools/living_cache/verify_lan.py 准备两个固定样片。首页前台按顺序逐次执行诊断，每次等待样片结束并确认回到首页。使用 Android DUMP 权限已有的 PROFILE 接收器，不能指定地址、个人文件或任意媒体标识。

| mask | 目的 |
| --- | --- |
| 63 | 经真实电视端凭据、加密局域网及回环代理读取完整样片 |
| 95 | 同一公开样片直接在线冷启动 |
| 79 | 在固定副本中段阻塞 18 秒，等待转到对应公网样片 |
| 111 | 相同阻塞，使用独立正常传输的同一内容验证离线回退 |

~~~powershell
adb -s $device shell am broadcast -a local.ghosten.living.PROFILE -p local.ghosten.living --ei mask 63
adb -s $device logcat -d -v time -s flutter:I | Select-String TVPLAY
~~~

也可用隔离测试脚本一次执行一种场景。脚本检查前台、播放状态、版本和本次采样边界，默认不覆盖已有验收记录。它不发送遥控器按键，不修改网络，不能代替操作人员确认已在空闲首页。

~~~powershell
python -B tools/tv_playback.py $device cache docs/living/v296/cache56.json
python -B tools/tv_playback.py $device online docs/living/v296/online56.json
python -B tools/tv_playback.py $device recover docs/living/v296/recover56.json
python -B tools/tv_playback.py $device controlled docs/living/v296/controlled56.json
~~~

按模式核对 first、since、resume、断流前后 pos，记录恢复是否继续前进。first 是解码器测得的启动延时，since 从请求播放开始，排除事先的样片就绪查询。控制回退须确认切换前已有至少两秒的进度，恢复点误差不超过两秒，恢复后继续推进至少三秒。采集真实码率和掉帧用 adb logcat -s LivingMedia:I。确认后执行 verify_lan.py --clean 清除指定样片。使用 tools/tv_frames.py --featured、--shelf、tools/tv_compare.py 和 tools/tv_report.py 检查最终上屏间隔和焦点边界。复核实际遥控器、家庭语音、真实账号和后台结果提示。本版尚无电视端首帧、跨源恢复或稳定 60 FPS 结论。
