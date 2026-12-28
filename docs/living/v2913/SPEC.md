# 2.9.13 异常操作与恢复验收

本轮在雷鸟客厅版 2.9.12（62）上排查。交互以用户最后一次有效操作为准。主动返回立即取消等待。确认、播放和跳转失败后保留当前可操作的上下文。避免无关提示、跳转和干扰性重试。

| 场景 | 故障注入或操作 | 应有结果 | 自动回归入口 |
| --- | --- | --- | --- |
| 首页焦点 | 按下确定后刷新精选、长按时进入后台 | 松键不打开另一部作品，回到前台不弹出旧菜单 | living_resilience |
| 遥控器 | 家庭与儿童各固定种子 160 次方向、返回、反转，常规和减弱动效各一路 | 焦点仍可达，无意外播放，儿童不出现成人片库 | living_resilience |
| 路由 | 启动前推入又弹出其他页面，再单独测正常确认 | 旧请求作废，正常确认只进入一个播放器 | living_resilience |
| 选集 | 按住第 3 集时插入第 2 集，另一次撤下第 3 集 | 重排保留第 3 集，撤下则取消，不能误播第 1 集 | instant_detail_274 |
| 详情 | 等待写入时返回、重新选择、释放第一笔请求 | 重试不被旧任务锁住，迟到请求无副作用。等待初次片库确认最多 8 秒 | instant_detail_274 |
| 搜索 | 传输层在有结果后中断、超时或抛出取消异常，AI 推荐不含合法片名 | 保留已有结果，区分部分失败和全部失败。无有效查询时不发请求 | living_resilience、instant_search_274、living_search |
| 隔离 | 退出网盘、撤回联网、切换成员 | 旧结果不能重新进入新页面，过期语音不能执行播放 | living_cloud_search、voice_search_275、voice_player_283 |
| 打断 | 新一句已开始，随后注入旧字幕、旧音频和旧结束事件 | 不覆盖新输入，不抢播。使用协议消息和模拟通道 | voice_search_275 |
| 快进 | 从 20 秒右移，原生拒绝，再右移 | 两次请求位置都是 30 秒。失败的预览不能充当可信进度 | playback_session、voice_player_283 |
| 媒体键 | 单独暂停或播放连按，慢暂停期间按播放 | 重复同一意图不反转，迟到的暂停确认后只执行一次有效播放 | playback_session |
| 等待与后台 | 切档案时完成加载、进入后台后上报片尾进度和结束事件 | 不串音，不跳下一集，已有进度由真实时间线决定 | playback_session、playback_resilience_29 |
| 故障恢复 | 解码失败时反复返回、切换版本、按住重试，连续卡顿 | 焦点有唯一归属，可重试退出，切源需核验时长和续播点 | cinema_remote_recovery、cinema_player、playback_resilience_29 |
| 绘制 | 首进、复测、连按、侧栏、片库和详情 | 复用首页纯色背景，预合成卡片的底部遮罩和进度在同一绘制器内完成，保留圆角、焦点和无障碍进度值 | tv_frames、tv_compare、tv_report |

表中 Dart 入口位于 test/ 下同名的 _test.dart。表格描述验收条件，具体实测结果见 [验证记录](verification.md)。单元与组件测试、设备实测以及未覆盖条件分别记录。

## 复测

```powershell
dart analyze lib/pages_tv/living lib/main_living.dart test
flutter test --no-pub --flavor living -r expanded --dart-define=LIVE_CATALOG=true
python -B tools/trial_schema.py --check
python -B -m unittest discover -s tools/living_agent
python -B -m unittest discover -s tools/living_cache
python -B -m unittest tools.test_trial_log tools.test_trial_report tools.test_tv_frames tools.test_tv_compare tools.test_tv_playback
```

电脑端测试使用家庭代理所在的虚拟环境。伴随包离线构建执行更新助手 JVM 和发布端测试。安装前检查签名、版本、内嵌 APK 和群晖回读摘要。设备上核对实际版本和两个包的摘要。

使用 tools/living_cache/verify_lan.py 准备专用公开样片。仅在客厅版首页、无媒体且无人使用电视时，按 tools/tv_playback.py 的 controlled 场景做受控中断，保留原始时间线。校验恢复点相对本地最后进度差不超过 2 秒，并在备用线路继续稳定播放至少 3 秒。结束后使用 verify_lan.py --clean 只清理两个专用任务。不得通过中断整台 NAS、关闭语音助手或更改全局系统动画掩盖问题。
