# 3.9.9 电视视频与 YouTube

本版的代码和电脑验证覆盖 3.9.6 至 3.9.9。交付状态、试验与未完成项见[验收记录](verification.md)。电视实测和个人授权各自验收。

## 使用

从「视频」顶栏的来源按钮切到 YouTube，打开右侧「账号」，选择「扫码添加账号」。二维码只包含 Google 返回的验证网址。用已登录的设备访问该网址，核对页面后输入电视显示的短码。如果登录设备也需要经电脑的 Clash 访问，直接用已确认代理的电脑浏览器输入网址。电视不能替手机选择网络。

- 每个家庭成员在 YouTube 最多保存 10 个账号。用方向键移焦，选择后按确定才核验。相同 Google 身份和频道的重复授权更新原账号。相同频道、不同身份的记录各自保存。长按账号移除本机记录。在 [Google 第三方授权管理](https://myaccount.google.com/connections) 可以另行撤销云端权限，撤销前核对是否还要在其他设备使用本项目。
- 精选与热门取公开榜单，当前使用 TW 与 US 两个榜单。没有把它作为 Google 的个人推荐。订阅以频道为单位，按确定进入投稿，长按可将最多五个频道放在精选首张视频之后。账号菜单进入云端播放列表。续看、观看历史、置顶和稍后看只在本机保存。
- 顶栏搜索沿用当前平台。普通影视查询不自动请求 YouTube。可在全局搜索视频区域主动点「在 YouTube 搜索」，也可以说「在 YouTube 搜 Deep Sky」「打开油管订阅」「切换 YouTube 账号」。同一账号正在执行的相同目录请求合并。翻页会用额外额度。
- 只用官方可嵌入播放。确定键暂停或继续，左右各跳 10 秒，上下进入官方控件，返回先退出控件、再退出播放。离开播放页停止媒体。只读数据授权不等于网页播放器登录，不保证 Premium、私有视频、会员视频、后台音乐或云端历史同步。不下载媒体，不借用第三方身份，不提取媒体地址。

## 首次准备 Google 项目

1. 在本人管理的 [Google Cloud 项目](https://console.cloud.google.com/projectselector2/home/dashboard) 启用 [YouTube Data API v3](https://console.cloud.google.com/apis/library/youtube.googleapis.com)。在 Google Auth Platform 设定应用信息、支持邮箱与受众。外部应用在 Testing 期间把需要登录的 Google 账号加入测试用户。
2. 在[客户端](https://console.cloud.google.com/auth/clients)选择电视和输入受限的设备，创建本项目的 OAuth 客户端并下载 JSON。不要把文件或密钥发到聊天、提交到仓库、放进 APK 或更新站点。Google 的 installed 数据结构本身不足以区分电视客户端和桌面客户端，必须在控制台选对类型。
3. 在电脑项目根目录运行下面的命令。导入器验证白名单字段，用当前 Windows 用户的 DPAPI 加密，回读验证成功才替换本机配置。无参数只输出是否已就绪。原始下载文件归用户保管，工具不改动原件。可选的受限公开读取密钥仅用于未登录访客，已登录流程无需另填 API Key。

~~~powershell
$runtime = Join-Path $env:LOCALAPPDATA 'GhostenTV\agent-venv\Scripts\python.exe'
& $runtime -B tools\living_agent\youtube_gateway.py --import-client (Join-Path $HOME 'Downloads\实际文件名.json')
& $runtime -B tools\living_agent\youtube_gateway.py
~~~

4. 已运行 3.9.9 网关时，首次添加账号按确定重试即可读取新凭据。如更换已有项目客户端，重新进入来源并重新授权。授权范围限定为 openid 和 youtube.readonly。Google 外部应用在测试状态下，含 YouTube 权限的刷新令牌通常 7 天后失效。长期使用需核对项目发布状态与 Google 要求。[设备授权协议](https://developers.google.com/identity/protocols/oauth2/limited-input-device)和[令牌失效条件](https://developers.google.com/identity/protocols/oauth2#expiration)是实现依据。

## 运行边界

- 只在已配对的成人成员开启联网且电脑允许 metadata 时发起连接。服务端验证客户端证书、配对授权和路径。电视在本机持有独立的 YouTube 加密档案，刷新令牌与 B 站 Cookie 分开。访问令牌和短码留在内存。换人、换号和撤销联网时停止旧请求。读取档案时清理超过 30 天的本地视频元数据。失败不能回退到其他账号或其他源。
- 电视目录、图片和官方播放器均使用 127.0.0.1 上的动态端口。只允许给定 HTTPS 域名和 443 端口，通过 AgentTransport 加密连接到配对电脑的 17854。电脑不解密 Google TLS。3.12 起网关与电视均最多 16 个并发通道，新连接最多等待旧通道释放 450 毫秒。电脑电视端监听池另留 6 个工作位，管理端独立。隧道有空闲和最长连接上限，不能转发任意地址。电脑通过本机 Clash for Windows 的 7890 端口出站。限定本机回环、Rule 和明确代理节点。事前检查规则，核验实际连接后才应答，转发期间复查授权和路由。失败断开，不开放 Allow LAN，不改 Clash、NAS、电视全局代理或其他平台网络。
- 原提案的第二个应用包调整为同一签名 APK 内不导出的独立进程。只传视频 ID、时间、代理端口和静音标记。要求 Android 9 及以上、单独 WebView 数据目录、代理覆盖功能和设置成功回调。禁用 Cookie、文件、定位、外部导航和后台播放。播放器使用官方 [IFrame API](https://developers.google.com/youtube/iframe_api_reference)。独立进程仍共享应用 UID。回环地址和允许域名约束不能替代 UID 访问控制或系统级流量证明。
- 拒绝不能确认状态、受限和不允许嵌入的内容。清晰区分本机缺配置、电脑离线、代理失败、账号过期、配额耗尽与平台拒绝。只有播放器状态为播放、时钟持续推进才保存进度。IFrame 计时与 Media3 原生首帧分开。遵守 [YouTube 开发者政策](https://developers.google.com/youtube/terms/developer-policies)。

## 发布条件

先构建签名客厅包、Lab、内嵌相同客厅包的助手，走 PC 私有测试通道核对摘要。电视更新任务与电脑侧服务版本须显式绑定，只有设备回执、授权、程序和安装包摘要全匹配时才切换。导入 Google 凭据不会自动触发设备更新。未确认空闲、音量为零及本次前台测试许可时，仅运行电脑验证。真实登录、播放器画面、系统旁路、连续播放与 60 FPS 的判定见验收记录。
