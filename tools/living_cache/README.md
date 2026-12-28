# 家庭缓存

## V3.11 的临时读取

POST /v1/page 对符合条件的在途任务可附带一次性媒体代次 window。电视仅在成功建立既有 /v1/hold 作品租约后，用同一 TLS 身份访问 GET 或 HEAD /v1/window/{id}，HLS 另带 index.m3u8 或六位序号 .ts。X-Ghosten-Session 为租约，X-Ghosten-Window 为本次代次。禁止将二者写入业务日志或持久队列。文件中途换版、对象更新、租约消失、环境异常均停止读取。旧 /v1/media 只处理 ready。

内存短时热区总量不超过 24 MiB，单 TS 片最多 8 MiB，MP4 每块 1 MiB，最多两路按需读取及其中一路预读。校验强 ETag、Content-Range、实际长度。顺序下载仍只有原写入者。冷启动要重新建立目标签名与已核验区间。正式资源沿用原有校验、原子提交、回收和容量规则。

通过 python -B tools/living_cache/window_probe.py 用 FFmpeg 生成静音测试片。jellyfin_probe.py 是隔离回环验证，使用测试环境的 jellyfin-apiclient-python，绝不能在生产中开放测试库接口。

## V3.1.6 基线

3.1 起正式部署采用专用媒体卷及独立账号，见[生产规则与验收](../../docs/living/v310/SPEC.md)。以下原单目录命令保留给未迁移的开发实例。家庭部署不复用个人主目录。

群晖只需要 Python 3.8+ 和包含系统根证书的标准库。PC 只在配对和更新时需要在线。服务单独占用一个私有目录，不访问 NAS 媒体库、夸克、账号 Cookie、AI 模型或升级服务。只有获得用户授权且来源允许下载的内容才能进入队列，授权判断在电视提交前完成。服务无法从文件格式判断版权或付费权限。

## 配对与启动

1. 在已配对的 PC 上使用 Living Agent 的 Python 环境。先准备本地私有目录，不能在仓库、同步盘、DSM 公共共享或静态 Web 目录中生成凭据。Windows 使用本地 NTFS，凭据文件仅向运行配对程序的用户授权。

```powershell
$stage = Join-Path $env:LOCALAPPDATA 'GhostenTV\nas-media-29'
& "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe" -I -B tools\living_cache\provision.py --root $stage
```

程序读取 `%LOCALAPPDATA%\GhostenTV\living-agent-v1\config.json` 中当前有效的 `grantRef`，在同级写入 `cache-profile.json`。该配置含令牌，禁止打印、上传或写入状态接口。PC 通过已有的授权通道向配对电视提供证书、地址和令牌。该通道仍检查识别和资料权限，脚本不修改授权开关。可用 `--agent-root` 指定隔离的配对目录。

再次执行会复用原凭据。脚本拒绝残缺材料、证书与 IP 不匹配、私钥不匹配、令牌不同或证书过期。仅在授权重建或端口变更时使用 `--rebind`，该选项保留证书、密钥和令牌。更换 NAS 地址、凭据泄露、电视丢失或证书到期时，停服务并在新目录生成一套材料，明确撤下旧的 PC 配置，替换 NAS 三个凭据文件，重启后重新配对。撤销 PC 配对不自动撤销已下发的 NAS 令牌。

2. 在 NAS 以普通服务账号建立权限为 0700 的独立目录。通过受保护的传输复制 `nas_cache.py`、`server.crt`、`server.key` 和 `token.txt`。三个凭据文件权限设为 0600。禁止复制 PC 配对配置或任何其他账号文件。仅允许家庭网段访问 TCP 18766，禁止外网转发。将以下命令加入 DSM 开机任务，路径替换为实际路径。

```sh
/路径/python3 -I -B /缓存目录/nas_cache.py --root /缓存目录 --bind 192.168.0.250 --port 18766 --quota-gib 200 --reserve-gib 100 --rate-mib 8
```

服务启动时等待本机地址最长约三分钟。NAS 地址必须是 `192.168.0.0/24` 内可用主机地址，和证书 SAN 一致。在同一设备首次启动前应确认公网 HTTPS 根证书可用。启动入口通过文件锁避免重复运行。外部守护进程可在异常退出时重新启动本命令。

## 客户端契约

全部请求使用 TLS 1.2+，校验服务端证书和主机名，携带 `Authorization: Bearer <token>`。令牌禁止进入 URL、播放器、字幕、第三方代理和日志。电视播放器经本机回环代理按固定路径取流。请求不接受任意代理目标。POST 必须带单个 `Content-Length`，JSON 使用 UTF-8 且不超过 8192 字节。GET 同样支持 HEAD。

|请求|行为|
|---|---|
|GET /v1/health|返回 ok、版本号 1 和 rolling=1，旧服务无 rolling|
|GET /v1/jobs 或 /v1/ready|返回 jobs 数组，后者仅返回已就绪对象，最多 128 条|
|GET /v1/jobs/{id}|查询单个任务，未找到返回 404|
|POST /v1/page|新客户端用 cursor、revision 从 0 开始，每页 64 条。next 为 0 即完成。代次不符返回 409，重取完整快照。|
|POST /v1/hold|独立会话租约，传 session、work 及 0–90 秒 seconds。0 释放本会话。|
|POST /v1/jobs|新客户端传 work 和 priority。必填 id、url，可选 night 布尔值和 kind（auto、file、hls），返回单个任务|
|DELETE /v1/jobs/{id}|幂等取消和回收，播放中返回 409|
|POST /v1/play|seconds 取 0 到 90。正值暂停下载，零释放。可传 id 保护正在看的缓存，在线播放传空串。watched 为 true 时标记看完|
|GET /v1/media/{id}|仅就绪文件，支持单段字节 Range、206 和 416|
|GET /v1/media/{id}/index.m3u8|仅就绪 HLS，段名固定为相对路径 000000.ts 起，逐段鉴权，支持 Range|

ID 由电视根据成员、作品、版本、季和集生成，固定 64 位小写十六进制。NAS 仅处理不透明 ID，家庭共用一个令牌，不同成员的可见性由电视控制。相同 ID 已就绪时提交不会再次写盘。同一版本地址失效后可更新 URL 重投，地址改变会重新下载，防止混合不同资源。任务进行中再次提交相同地址可将夜间任务提升为立即任务。

单个任务只公开 `id,kind,night,state,bytes,total,error`。未知总长记 0。状态为 queued、downloading、retry、waiting_space、failed、ready。失败码包括 network、expired、storage、unsupported、integrity、refresh、interrupted。仅 ready 可以作为播放候选。该状态表示文件按预期完整写入，播放器仍须检查实际解码与首帧。

## 下载与回收规则

- 单任务下载，默认 8 MiB/s，128 KiB 分块。按北京时间 01:00 至 07:00 执行夜间队列，即时任务优先。前台应在播放期间续租，已发出的网络读取在下次分块时让路。网络错误隔 15、60、300 秒重试。
- 每次请求、重定向、播放列表和分片独立检查外部 HTTPS 地址，只使用 443、公网 IPv4、合法 TLS 证书。拒绝混合公网与私网 DNS、内网地址、用户名密码、请求头透传。包含查询或疑似签名的地址只保存在内存，重启后需电视重投。普通静态媒体路径仅在未完成期间持久化。
- 已知 Content-Length 的 MP4、MOV、MKV、WebM、TS 等按文件特征校验。仅在验证器、Range 和长度一致时续传。每个文件校验写入与回读 SHA-256，启动和播放检查大小与修改时间，未完成对象不可读。
- HLS 仅缓存有结束标记的普通 TS 点播清单。支持单层主清单，优先选 10 Mbps 内最高码率，否则选最低。单清单上限 1 MiB，最多 4096 片，单片最多 64 MiB，分片也要有 Content-Length。仅恢复同一清单已完成的片段。拒绝直播、加密、密钥、独立音轨、fMP4、字节范围和其他未列入白名单的特性。遇到不支持的格式保留在线播放路径。
- 禁止定时删除、看完后删除、按闲置时间或条目数淘汰。只在写入确有容量缺口时，按整部作品最近一次新增时间从早到晚回收，达到需求即停。当安全候选全部加起来都不够时保留原状。无作品标识的旧缓存不自动清理。
- 重新播放、轮询、同步和看完标记不刷新入库顺序。任一集有会话、读取、排队或写入时整部跳过。用户主动取消单个下载和诊断清理可继续调用 DELETE。自动计划不立即重下被回收的作品，手动点播或实播预取重新开启。

## 隔离验证

```powershell
& "$env:LOCALAPPDATA\GhostenTV\agent-venv\Scripts\python.exe" -B -X utf8 -m unittest discover -s tools/living_cache
```

测试生成临时配对配置和证书，使用合成媒体、本机 TLS 套接字和回环服务。不会触碰真实 NAS、生产凭据或外部媒体。PC 配对与 TLS 测试依赖项目虚拟环境内的 cryptography 44，NAS 运行时无需安装它。

## 3.0.6 夜间队列验收

工具 verify_lan.py 的 --night 使用独立标识的公开小样片。仅在北京时间 01:00 前不到 12 分钟或夜间窗口内运行。前者能对照任务的排队和完成时间，后者只能检验夜间受理和完成。运行时需核对 night、initial、final 和首尾字节范围。用 --night --clean 清掉本次夜间样片，默认两份播放样片另用 --clean 清理。不要用住户任务验收，也不要调系统时钟或解除播放让路。
