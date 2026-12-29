# 客户端配置

默认出口位于洛杉矶。`142.11.254.133:31528` 提供固定公钥的 TLS 代理；
`142.11.254.133:31456` 用于 HTTP 兼容客户端和规则下载。新加坡节点继续提供备用入口。

| 目标 | 推荐客户端 | 覆盖范围 |
| --- | --- | --- |
| macOS，包含 Codex、终端和桌面 App | Wayline 或 sing-box CLI | 按需或全局模式 |
| Chrome | 本仓库扩展 | 当前 Chrome Profile |
| iPhone / iPad | Karing | App、Wi-Fi 和蜂窝网络 |
| 不安装客户端 | 系统 PAC | 仅遵循系统代理的 App |

## macOS 全 App

打开 Wayline，点击圆形电源键。首次连接时输入代理账号和密码，点「保存并连接」，按提示授权。密码保存在登录钥匙串。
默认按需代理，需要时可以打开「全局模式」。1.4.1 及更早版本请先手动安装 Wayline 1.4.3，再重新连接。之后可自动更新。

升级至 1.4.3 后断开再连接，按提示授权一次。所有账号通过 TLS 自动同步共享网站，每分钟检查一次，面板退出后仍然有效。普通账号看不到管理入口和数量，但可从只读分流规则中读取域名。

连接期间，macOS 会将共享网站、Codex、Google、YouTube、Wikipedia、Reddit、Instagram、Antigravity 及常用 CDN 的系统 DNS 查询交给 TUN，并阻断 853 端口（DoT/DoQ）使其回退到 TUN DNS；Antigravity、Codex、ChatGPT 的全部公网 UDP 会被拒绝以防泄露本地出口。即使 Wi-Fi 下发了局域网 DNS，客户端也能保留这些站点的域名，由代理出口解析。断开连接时，这组临时解析规则自动释放。按需模式也覆盖 `Antigravity.app` 内的语言服务器和 `antigravity` / `codex` CLI。
若 Google 底部显示本地地址并标注「来自您的设备」，需在 macOS 定位服务或 Chrome 网站权限中关闭对 `google.com` 的定位授权；若 Google 首页跳到香港，可在「连接详情」点击「打开 Google」，
允许浏览器保存 Google 的地区偏好；搜索结果地区可在 Google 搜索设置中选择美国。

```bash
curl --fail --silent --show-error --location \
  --proto '=https' --tlsv1.2 \
  https://raw.githubusercontent.com/MinBotAI/MinBot-Selective-Proxy/v1.5.10/install-macos.sh \
  | bash
```

脚本会安装 sing-box 和 `minbot-proxy`，然后在终端提示用户名，并通过 macOS
Keychain 提示录入密码。

```bash
minbot-proxy enable     # 后台运行，并在开机后自动启动
minbot-proxy status     # 每 2 秒刷新状态面板，按 q 或 Ctrl-C 退出
minbot-proxy status --once  # 输出一次可读状态
minbot-proxy status --raw   # 原始 launchd 诊断信息
minbot-proxy logs       # 最近 100 行告警和错误
minbot-proxy add-domain example.com  # 仅限 LQQ 和 michelle
minbot-proxy disable    # 停止并禁用自动启动
minbot-proxy run        # 仅调试时前台运行；Ctrl-C 停止
minbot-proxy check      # 检查配置
minbot-proxy configure  # 更换账号
minbot-proxy update     # 从本仓库 main 更新 CLI
minbot-proxy version    # 核对实际执行的已安装版本
```

`add-domain` 只接受根域名，不要包含协议、端口、路径或通配符。命令复用本地用户名文件与
macOS Keychain 密码，通过校验固定公钥的 TLS 管理入口提交修改；密码不会写入 shell
history。公开规则下载不包含共享域名。

`enable` 使用系统级 `launchd`，因为 TUN 网络接口需要 root 权限。命令会请求一次
管理员密码，将生成后的配置保存到
`/Library/Application Support/MinBot Selective Proxy/config.json`，并限制为仅 root
可读。客户端禁用磁盘 cache-file，远程规则与 DNS 只在内存中缓存，不会产生持续增长的
`cache.db`；升级时会清理旧版本留下的缓存数据库。更新脚本或修改代理账号后，需要再次
执行 `minbot-proxy enable` 刷新配置。

在仓库中执行 `git pull` 只更新工作区，不会替换 Homebrew bin 中的已安装命令。仓库更新
后可执行 `bash ./install-macos.sh _install-cli-current` 安装当前脚本，或直接运行
`minbot-proxy update` 从远端更新。

`status` 优先显示代理是否运行、当前连接数（代理 / 直连 / 其他）、实时上传与下载
速率，以及 sing-box 本次运行的累计流量。顶部单独显示代理持续连接的转发速率，
有增量时显示“正在转发”，没有活跃代理连接时显示“空闲”。总速率与累计量包含 TUN 中的代理和直连流量，
不等于跨境代理流量。下方单独列出 `minbot-egress` 的代理目标、每条连接上传 / 下载速率
与该连接累计下载量，按本次采样流量排序。连接速率只统计连续两次采样都存在的连接；
新连接显示 `--`，短于采样间隔的连接可能不出现在列表中。累计量在 sing-box 重启后重置。

统计通过带随机认证密钥的 `127.0.0.1:19090` Clash API 读取，不监听局域网。
升级旧版后，需要执行一次 `minbot-proxy enable` 生成统计配置并重启本机代理（现有连接
可能短暂中断）；只更新 CLI 不会自动改动运行中的代理。端口已被其他程序占用时，
需先解决冲突。缺少统计配置或接口不可用时显示“未知”及操作提示，不显示虚假的零流量。
监控需要 Python 3，安装命令会在缺少时通过 Homebrew 安装。

“运行中”仅表示本机进程存在；有连接或流量不保证所有目标可达，面板不主动探测外网。
`--once` 会采样约 1 秒后输出速率；管道、重定向和非交互终端自动使用该模式，不输出终端
控制字符。进程未运行或服务状态不可读时返回非零退出码。统计不可用不会改变进程状态。

示例（演示数据，不是当前机器的实测值）：

```text
Wayline | 14:32:08
代理服务  运行中
运行时长  02:18:36   PID 4281
当前连接  18   代理 6 / 直连 12 / 其他 0
代理转发  正在转发   ↑ 48.0 KiB/s   ↓ 920.0 KiB/s
          速率仅含持续连接，完整总量见下方 TUN 统计。

TUN 总流量（包含代理与直连）
实时速率  ↑ 128.0 KiB/s   ↓ 2.4 MiB/s
累计流量  ↑ 86.2 MiB   ↓ 1.8 GiB（sing-box 本次运行）

代理连接（minbot-egress，按本次采样流量排序）
目标                                  上传/s       下载/s       连接累计↓
chatgpt.com:443                      12.0 KiB    640.0 KiB      28.4 MiB
```

默认日志级别为 `warn`，不会再输出每条连接的 INFO 记录。

交给 TUN 的 A/AAAA 查询由 FakeIP DNS 保留原始域名。按需模式下，匹配内置网站、应用或 IP 规则的连接通过固定服务端公钥的 TLS HTTP 代理发送，出口可按域名解析多个地址；直连出站使用阿里公共 DNS DoH/443 解析。远程 IP 规则每 5 分钟刷新。

对于现代浏览器发出的 HTTPS/SVCB DNS 查询，客户端会统一返回空的成功响应，使其
立即回退到 A/AAAA；既不会把不支持的查询类型送入 FakeIP，也不会因本地 DNS 对这类
扩展查询超时而拖慢页面。

两种模式均直接连接节点 IP 的规则端口 31456 和认证 TLS 端口 31528，避免面板刷新规则或管理账号时先通过同一节点建立另一条隧道。

全局模式下，局域网直连，公网 UDP/443 快速拒绝，促使浏览器通过 TCP 使用代理；其他公网 UDP 直连。按需模式下，代理网站、代理应用和只有 IP 的公网 UDP/443 都会快速拒绝。已知域名的非代理网站仍可直连使用 QUIC。即使一次页面加载触发大量 QUIC 请求，拒绝规则也会继续快速响应。

Codex、ChatGPT 与 Antigravity 桌面进程的公网 TCP 连接可以使用加密代理，包括 App 在代理启动前缓存的真实 IP 和非标准端口。服务端验证账号后允许任意公网目标，不再做域名、SNI 或
端口 allowlist 校验；私网、回环、链路本地和保留地址仍被拒绝。`feishu.cn` 和
`feishucdn.com` 以及精确的 Apple App Attest 端点会在这条进程规则之前保持大陆直连，
避免不必要的跨境绕行。

按需模式只对缺少域名的公网 TCP/443 执行 TLS 域名识别，最长等待 300ms，用于在桌面应用进程
规则前识别飞书直连流量。全局模式的公网 TCP 直接进入代理，跳过客户端 TLS 识别。

## Chrome

安装步骤见 [`clients/chrome/README.md`](../clients/chrome/README.md)。Chrome
扩展会自动响应指定代理主机的认证挑战，适合不希望反复输入账号密码的场景。

## iPhone / iPad

安装 Karing 后，复制并填写
[`clients/karing/karing.template.yaml`](../clients/karing/karing.template.yaml)。详细步骤见
[`clients/karing/README.md`](../clients/karing/README.md)。

iOS 上普通命令行程序不能常驻接管设备网络，因此需要具备 Apple Network Extension
能力的客户端；系统 PAC 只作用于当前 Wi-Fi，不能完整覆盖蜂窝网络和所有 App。

## 系统 PAC 备选

PAC 地址：`http://142.11.254.133:31456/proxy.pac`

macOS：

```bash
networksetup -setautoproxyurl "Wi-Fi" \
  "http://142.11.254.133:31456/proxy.pac"
networksetup -getautoproxyurl "Wi-Fi"
```

关闭：

```bash
networksetup -setautoproxystate "Wi-Fi" off
```

iOS：`设置 → 无线局域网 → 当前网络右侧 ⓘ → 配置代理 → 自动`，填入 PAC 地址。

PAC 不能安全携带密码，部分 App 也会忽略系统代理；全设备使用优先选择 sing-box 或
Karing。全局客户端与 Chrome 扩展不要同时启用。

## 上游项目

- [sing-box Homebrew 安装](https://sing-box.sagernet.org/installation/package-manager/)
- [sing-box TUN 配置](https://sing-box.sagernet.org/configuration/inbound/tun/)
- [sing-box HTTP 出站](https://sing-box.sagernet.org/configuration/outbound/http/)
- [Karing](https://github.com/KaringX/karing)
