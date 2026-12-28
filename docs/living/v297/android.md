# 客厅版 2.9.7 · 电视与更新助手的运行记录

3.2 起增加 lab.session 与 lab.guard。session 记录限定输入租约开始、正常释放或撤销及耗时，guard.skip 表示当前不准开始。电视端不逐键落盘。控制与图像管道独立于已有只读日志 Provider，禁止借用 trial URI、在调试进程初始化正式插件或把图像写进日志。详见[调试协议](../v320/SPEC.md)。

## 入口和进程

- 共享实现放在 android/trial。客厅版通过 android/living-player.gradle 将其纳入仅供 living 使用的 Media3 插件构建，应用与插件共用同一写入器。更新助手通过 companion/app/build.gradle.kts 编译同一份源码，使用独立进程、沙盒、日志目录与进程随机号。禁止修改全局 Flutter 插件缓存。
- Dart 通过 MethodChannel 发送到 living/trial 的 batch 方法。每批最多 128 条，返回实际接收数量。原生通道在 Flutter 后台任务队列中解码。每个进程最多排队 512 条。每次唤醒合并至多 350 毫秒内的写入，队列满或字段无效时丢弃并在下一次可写时汇总 log/dropped 的 count。断电、系统强杀和磁盘故障可能丢失尚未写完的记录。
- 原生埋点使用 TrialLog.event。传入固定 module、event、status，按需传 ms、metrics、trace。不得记录异常正文、任意字符串、路径、地址、设备编号、账号、片名、语音和调试载荷。进程 run 是随机的十六位小写十六进制值。seq 在进程内递增。时长来自单调时钟，跨进程的安装结果使用持久化提交时间计算，并限制在零到七天。时间戳为 UTC Unix 毫秒。
- 字段白名单由 tools/trial_schema.py 生成到 android/trial/TrialSchema.kt。新增事件必须先改源协议并重新生成。原生端会验证事件组合和指标。指标最多 24 项，数值必须有限、非负且不超过 10¹²。禁止添加兜底文本字段。

## 空间与清理

每个应用使用 noBackupFilesDir/trial-v1 下自己的 trial-UTC日号-卷号.ndjson 文件。单卷上限 1 MiB，最多八卷。只保留当前 UTC 日和此前六日。体积先到时先删除最旧卷。启动、写入、导出及进程存活期间每十五分钟执行清理。进程退出或设备关机时没有常驻清理服务，下次启动重新核对。只对专属目录下命名严格匹配的普通文件操作，检查规范路径，跳过目录和符号链接。绝不清理网盘、缓存服务、应用更新文件或用户媒体。读取和续写跳过崩溃留下的不完整末行。

## 采集权限

两个 Provider 的清单均声明 android.permission.DUMP，禁止 URI 转授。只允许同应用 UID，或拥有 DUMP 的 shell 和 system UID。没有将 DUMP 作为应用自身申请的权限。只支持下面两个固定 URI 的只读打开，不接受查询参数、文件名、片段、目录遍历或写模式。导出通过后台管道读取固定快照，同一应用一次只允许一个读者，不写入共享目录或 logcat。

~~~powershell
adb -s $device shell content read --uri content://local.ghosten.living.trial/events
adb -s $device shell content read --uri content://local.hometv.trial/events
~~~

此处依赖 Android 的 [ContentProvider 文件与管道接口](https://developer.android.com/reference/android/content/ContentProvider)。AOSP 的 [content read 实现](https://android.googlesource.com/platform/frameworks/base/+/master/cmds/content/src/com/android/commands/content/Content.java) 使用 openFile。[Shell 清单](https://android.googlesource.com/platform/frameworks/base/+/master/packages/Shell/AndroidManifest.xml) 请求 DUMP。厂商固件可能限制客户端调用，必须在目标机单独验证，不能通过放宽导出权限绕过。

## 事件解释

- app/process 代表首个原生事件触发，app/resume、app/pause、app/stop 反映前后台转换。只读取日志不会人为生成一次启动。
- player/media 由 Media3 原有心跳采样，每约 30 秒或释放时汇总。delivery_kbps 是实际交付速率，transfer_kbps 来自符合样本长度要求的网络传输，video_kbps、audio_kbps 为轨道码率，未知为零。ahead_ms 是缓冲余量。rendered、dropped 是媒体解码计数，不能相加充当 UI 帧率，不能把多次累计样本直接求和。
- 59 起 player/init_error 代表原生视图初始化失败，失败发生时可能还未向媒体服务器发出真实播放请求。此事件单独计数，不和随后的 player/failure 相加。
- 58 起 player/media_error 记录 Media3 onPlayerError 的整数 code，若异常链可确认具体 HTTP 拒绝，再附 100 至 599 的 http。它与 Dart 的 player.failure 是不同观察点，不能把两条相加当作两次中断。无原生码时不可推断返回码。不得记录异常字符串。
- update/check、update/download、update/submit、update/install 覆盖版本检查、下载与校验、提交会话、收到系统结果。每轮自有 trace，无设备标识。target 为 1 表示更新助手、2 表示客厅版、3 表示官方播放器。automatic 为 1 表示自动流程。install 的 warn 表示系统需要人工判断，不能计入成功。bytes 表示准备下载的包体长度。提交成功不等于安装成功。
- 默认保留对照诊断的隔离入口。旧版 LivingMedia 和 TV-Updates 的应用日志由本协议替代。禁止在持续录制中打印逐帧明细。

## 回归

使用本项目工具链，在 android/ 中为 living 配置执行 :video_player:compileReleaseKotlin 与 :app:compileLivingReleaseKotlin，在 companion/ 下执行 :app:testReleaseUnitTest。TrialJournalTest 覆盖序列化、敏感字段拒收、不可用数值、队列溢出、权限与路径、按天和按容量清理、重启及半行恢复。两端合并 Manifest 需核对 Provider 权限、唯一地址、禁止授权和应用原权限清单。构建和 JVM 单测不能代替真机导出、授权拒绝或最终上屏帧率验证。
