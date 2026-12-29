# 故障排查

## 无法连接

1. 核对 Zeabur Service 是否 `RUNNING`。
2. 核对 Public TCP 主机和端口是否改变。
3. 请求 `/healthz`、`/proxy.pac` 和规则集，区分服务故障与客户端故障。
4. 运行 `minbot-proxy check` 检查本地 sing-box 配置。
5. 确认没有同时开启 Chrome 扩展、系统 PAC 和 TUN 客户端。

## 列表里已有网站，浏览器仍提示连接重置

先确认正在运行 Wayline 1.4.3 或 CLI 1.5.10 及以上版本。首次升级后断开再连接，按提示授权后台服务。检查 `scutil --dns` 中该根域名的解析器是否为 `172.19.0.2`。修改列表后等一分钟再发起新连接。旧连接、浏览器自带的加密 DNS 或其他 VPN 可能影响结果。

公开的 `/domains.sing-box.json` 不提供共享域名。查看 `minbot-proxy logs` 中的同步错误。断网时沿用最近一次有效快照。如果首次同步失败，仅内置规则和默认 IP 段可用。请勿分享配置文件、口令或完整分流列表。

## 反复提示账号密码

- Chrome：确认扩展启用，代理地址与当前 Public TCP 一致，并重新保存账号。
- macOS CLI：运行 `minbot-proxy configure` 更新 Keychain。
- 系统 PAC：认证保存因 App 而异，优先改用 Chrome 扩展或设备级客户端。

若 `enable` 后日志出现 `initialize cache-file: open cache.db: read-only file system`，升级
到 v1.4.0 后重新执行 `minbot-proxy enable`。该版本关闭磁盘 cache-file，并在停止旧服务
后删除遗留的 `cache.db`、WAL 和 SHM 文件。
执行前先用 `minbot-proxy version` 确认实际安装的是 v1.4.0；`git pull` 本身不会更新
Homebrew bin 中的命令。新版会在 bootstrap 前恢复 launchd 启用状态并清空历史日志。

## 域名仍无法访问

1. 在 Chrome 扩展或 `GET /api/domains` 中确认根域名存在。
2. 检查页面是否依赖额外的一方 API 或 CDN 域名。
3. 只添加确认属于目标服务的域名，不添加通用 Cloudflare、Akamai 或 CloudFront
   根域名。
4. sing-box 和 Karing 最长可能等待 5 分钟刷新远程规则。

v1.3.5 起，认证成功后服务端允许任意公网域名、公网 IP 和 TCP 端口。公网目标仍返回
`403 Forbidden` 说明客户端或服务端尚未升级：停止旧进程，执行 `minbot-proxy update`
和 `minbot-proxy enable`，并确认生产代理已部署 v1.3.5。私网、回环、链路本地、保留
和其他非全局地址仍会返回 403，这是保留的 SSRF 防护。

若看到 `read: connection reset by peer`，先确认服务端 `PROXY_MAX_CONNECTIONS` 不低于
`128`。v1.0.2 会在容量耗尽时返回明确的 `503 Service Unavailable`，并并行尝试已经
通过公网校验的 IPv4/IPv6 地址，避免单个不可达地址阻塞 CONNECT。

安装器在“sing-box is already installed”后不应再静默等待。v1.0.2 会显示四阶段进度，
优先安装正在执行的本地脚本，保留已有 Keychain 凭据；从私有 GitHub 仓库更新但未认证
时会立即给出错误。

若中国网络中出现针对 Google 等域名的快速 `connection reset by peer`，确认已升级到
v1.1.0。该版本使用 TLS 加密客户端到代理的 CONNECT 请求，并拒绝 allowlist 的 QUIC
流量以触发 TCP 回退；旧版明文入口会暴露 CONNECT 目标，可能被链路中间设备重置。

若出现 `only IP queries are supported by fakeip`，或 HTTPS 查询本地 DNS 超时，升级
到 v1.1.2。该版本只把 A/AAAA 查询交给 FakeIP，并统一对 HTTPS/SVCB 查询返回空的
成功响应，避免浏览器在 DNS 阶段失败、等待超时或使用 HTTPS 记录中的真实 IP 绕过
域名代理。

若 Codex/ChatGPT 能加载但连接远程任务很慢，升级客户端到 v1.3.6 并重新启用后台
服务。该版本将两个桌面进程的所有 TCP 连接交给代理，不再局限于 443，也不依赖域名
allowlist 或 TLS SNI；大陆飞书域名和 Apple App Attest 端点仍优先直连。协议识别仅
用于 TCP/443，且最长为 300ms，非标准端口不再承担全局 1 秒嗅探开销。

若日志对 Dropbox、X 等公网 IP 持续显示 `502 Bad Gateway`，并且单次失败耗时数秒，
升级客户端与生产代理到 v1.4.0。旧客户端虽然能用域名决定分流，但可能把大陆 DNS
缓存的单一真实 IP 放进 CONNECT；该 IP 从新加坡不可达时就会反复等待。v1.4.0 对所有
A/AAAA 查询使用内存 FakeIP 保留域名（不改变 allowlist 分流），并由服务端从公网
IP:443 的 TLS SNI 恢复域名、重新并行尝试公网地址。升级后重新启用后台服务，并重启
Chrome、Dropbox、Codex 等长驻 App 以清除旧连接。

若同一时期出现 `ccm-frontier-hl.feishu.cn:443` 等飞书大陆域名通过
`outbound/http[minbot-egress]`，说明客户端仍是旧版。v1.3.5 会让 `feishu.cn` 与
`feishucdn.com` 在进程规则之前直连，避免失败重试和不必要的跨境绕行。

若日志显示 `dial udp 223.5.5.5:53: i/o timeout`，升级客户端到 v1.3.4 并重新启用
后台服务。该版本将普通域名解析改为阿里公共 DNS 的 DoH/443，避免 UDP/53 丢包阻塞；
allowlist 域名仍由 FakeIP 保留域名信息，不会因此改为直连。

多个国内 IP 的 `:51090` 同时直连超时通常来自测速客户端探测不可用节点。它不是代理
端口限制；不要将这些 IP 加入代理 allowlist。停止测速后日志应自然消失。

## 修改在重建后消失

这是默认临时状态路径的预期行为。为 `PROXY_DOMAINS_STATE_PATH` 挂载独立持久卷，
或把确认后的完整列表同步到 `PROXY_DOMAINS`。

## 安装脚本下载失败

安装器只接受 HTTPS。先检查 GitHub 是否可访问；若已发布官方 HTTPS 镜像，核对版本
和 SHA-256 后使用镜像。不要改用 HTTP 下载并直接执行。

## RackNerd 洛杉矶节点的首字节与下载速度

从国内同一条线路分别测代理端口和目标网站。macOS 开着 TUN 时，下面的命令通过物理网卡直接请求节点，并用客户端固定的公钥验证 TLS。将 `en0` 换成 `scutil --nwi` 显示的实际网卡。三个时间均从请求起点累计，单位为秒。

```bash
curl --interface 'if!en0' --noproxy '*' --connect-timeout 5 --max-time 10 \
  --resolve minbot-egress.local:31528:142.11.254.133 \
  -k --pinnedpubkey 'sha256//2HGoXxSoaE3HNrzMSMQclnrhQHss0+3ZDa9Axhcfdt8=' \
  -sS -o /dev/null -w 'HTTP=%{http_code} TCP=%{time_connect} TLS=%{time_appconnect} TTFB=%{time_starttransfer}\n' \
  https://minbot-egress.local:31528/healthz
```

在代理已启用时，再访问同一网站或下载同一文件，记录状态码、首字节时间、字节数和总时长。对照时固定节点、网络、代理模式和文件大小，在相同时段交替采样。比较候选机房可使用 [RackNerd Looking Glass](https://lg-lax03.racknerd.com/) 的测试 IP、下载文件及双向路由工具；同城机房也可能使用不同运营商路由。[RackNerd 的机房比较说明](https://blog.racknerd.com/what-is-a-looking-glass/)

若握手稳定而持续下载慢，在 VPS 上传输期间查看客户端方向套接字的 RTT、重传与拥塞窗口，同时核对内核允许的拥塞控制算法。Docker 端口映射部署应在代理进程的网络命名空间检查内部监听端口。

```bash
sysctl net.ipv4.tcp_congestion_control net.ipv4.tcp_allowed_congestion_control
ss -tin state established '( sport = :31528 or sport = :8443 )'
tc -s qdisc show
```

当 Linux 允许代理进程使用 BBR 时，可在该服务的环境中设置 `PROXY_CLIENT_TCP_CONGESTION=bbr`，重启服务后用相同文件复测下载。启动日志会显示设置成功的监听端口；若内核或进程权限不支持，服务记录告警并沿用系统设置。移除变量并重启即可还原。此设置作用于 VPS 发往客户端的 TCP 流量，整机路由和其他服务沿用各自配置。若公网 TCP 由前置负载均衡器终止，应在实际终止连接的一端测量。[Linux TCP 套接字选项](https://man7.org/linux/man-pages/man7/tcp.7.html) · [Google BBR 说明](https://github.com/google/bbr/blob/master/Documentation/bbr-quick-start.md)

## Antigravity 提示地区不受支持时，如何核对实际出站

在 Antigravity 发起请求期间，读取本机 sing-box 的活动连接。下面的命令显示模型和账号接口的进程、域名、规则、出站和双向字节数。浏览器可能代为打开登录页，需结合发起登录的时间辨认这次连接。配置中的认证密钥只用于访问本机控制端口。

```bash
sudo /usr/bin/python3 - <<'PY'
import http.client
import json
from pathlib import Path

config = json.loads(Path("/Library/Application Support/MinBot Selective Proxy/config.json").read_bytes())
api = config["experimental"]["clash_api"]
assert api["external_controller"] == "127.0.0.1:19090"
node = next(o for o in config["outbounds"] if o["tag"] == "minbot-egress")
print("minbot-egress", node["server"], node["server_port"])
conn = http.client.HTTPConnection("127.0.0.1", 19090, timeout=3)
conn.request("GET", "/connections", headers={"Authorization": "Bearer " + api["secret"]})
response = conn.getresponse()
if response.status != 200:
    raise SystemExit(f"读取连接失败，HTTP {response.status}")
targets = {
    "aicode.googleapis.com", "daily-cloudcode-pa.googleapis.com", "cloudcode-pa.googleapis.com",
    "accounts.google.com", "oauth2.googleapis.com", "www.googleapis.com",
    "openidconnect.googleapis.com", "myaccount.google.com",
}
for item in json.load(response).get("connections") or []:
    meta = item["metadata"]
    host = meta.get("host") or meta.get("sniffHost")
    process = meta.get("processPath") or meta.get("process") or ""
    if host in targets:
        print(process or "未知进程", host, item.get("rule"), item.get("chains"), item.get("upload"), item.get("download"))
conn.close()
PY
```

若只有节点地址，说明本次采样没有匹配的活动连接，可在请求期间再采样。出站为 `direct` 表示观察到了直连；出站为 `minbot-egress` 且有双向流量，表示该连接已经通过配置的节点收发数据。

2026-12-08 的 macOS 按需模式实测中，Antigravity 的 `language_server` 对 `aicode.googleapis.com` 和 `daily-cloudcode-pa.googleapis.com` 都命中 `minbot-domains`，经 `minbot-egress` 发往 RackNerd 节点，并收到回包。同一时段配置接口仍报告 `Detected location: CN`。该字段记录 Google 返回的地区判定；具体连接的网络路径可用上面的出站记录核对。

同一出口的未登录对照中，Google Video 回显公网地址 `142.11.254.133`，未登录的 Google 条款页在相同 URL、相同出口下重复返回过 `China` 和 `United States`。三组对照中，无参数条款页两次显示中国、一次显示美国，带 `hl=en` 的页面三次显示美国。Play 显示美国，YouTube 返回 `US`，Google 搜索首页跳转香港站。单个产品的一次响应不足以确定 Antigravity 对该 IP 的地区判定。核对账号时，可用 Antigravity 的同一账号登录 Google 条款页，查看页首的「国家/地区版本」。Google 说明未登录时该字段取决于使用地点，登录后显示账号关联地区。Antigravity 的资格要求也包含账号关联地区。[Google 条款中的地区说明](https://policies.google.com/terms?hl=en#footnote-country-version) · [Antigravity 资格要求](https://antigravity.google/docs/faq/)

登录页面、OAuth 令牌交换和用户资料查询可能分属不同进程或复用已有 HTTPS 连接。复核时分别记录浏览器、Antigravity 和诊断工具的出站；用诊断工具访问同一域名只能验证当时的分流规则。单次快照可能错过短连接。

若浏览器访问 Google 时页脚显示本地真实城市并标注「来自您的设备」，说明 macOS 定位服务（Wi-Fi 定位）直接将物理位置上报给了浏览器，与代理出站无关。在 macOS「系统设置 → 隐私与安全性 → 定位服务」中关闭 Chrome（及如存在则关闭 Antigravity）的定位权限，并在 `chrome://settings/content/location` 禁止 `google.com` 读取位置后，再点击 Google 页脚「更新位置信息」或使用无痕窗口复测。
