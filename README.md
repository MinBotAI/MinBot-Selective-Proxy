# Wayline

MinBot AI 的代理客户端和服务端。macOS 按需模式代理共享网站、内置网站、指定应用和 IP，其他流量保持直连。Codex、ChatGPT 和 Antigravity 的公网 TCP 连接统一走代理。通过认证后，服务端允许任意公网目标和
TCP 端口，但始终拒绝私网、回环、链路本地和保留地址。TLS 链路固定服务端公钥。

本仓库包含：

- Python 代理服务与 Docker 镜像
- Chrome 扩展及图形化 allowlist 管理
- macOS 图形客户端和 sing-box 命令行安装脚本
- iPhone / iPad 的 Karing 配置模板
- 测试、部署、安全与运维文档

代理代码不依赖 SnapCrabBE，也不会访问 SnapCrab 的数据库、Redis 或业务 API。

## 快速使用

### 网站管理权限

Wayline 1.4.3 和 Mac CLI 1.5.10 起，所有已登录账号都能同步共享分流规则。只有 `LQQ` 和 `michelle` 可以打开网站管理、添加或移除域名。普通账号的面板隐藏列表和数量，但同步的只读规则包含域名。匿名下载和公开 PAC 不提供域名。

**升级后请断开再连接一次，按系统提示授权。** 旧版后台服务会继续使用原来的分流方式，直到重新连接。之后，后台服务每分钟检查一次更新。列表变化会同时更新分流和系统 DNS，无需重启。同步失败时继续使用最近一次有效规则。
Wayline 的按需模式内置 Google 搜索、账号、Gmail、Drive、Gemini、YouTube、Wikipedia、Reddit、Cloudflare 控制台和 Bright Horizons 等常用服务的网页规则。需要代理所有公网 TCP 时，请开启「全局模式」。

### macOS 图形客户端

[下载 Wayline 1.4.3](https://github.com/MinBotAI/MinBot-Selective-Proxy/releases/download/v1.5.10/Wayline-1.4.3.dmg)（macOS 13 及以上，Apple 芯片和 Intel 芯片）。

**1.4.1 及更早版本需手动升级一次。** 退出旧版，打开安装包，将 Wayline 拖入「应用程序」并替换已有版本。打开 Wayline 后重新连接，按提示授权以更新分流规则。

从 1.4.2 版起，已启用自动更新的客户端会在启动时和运行期间每 6 小时检查更新。新版本会在后台下载，待面板空闲并切到后台后自动安装和重启。也可以从应用菜单选择「检查更新…」。

**首次从源码安装**需要 macOS 13 或更高版本、Xcode 命令行工具和 Homebrew。
缺少命令行工具时，可运行 `xcode-select --install`，等待安装完成。使用 Wayline 1.4.3 源码，在包含 `README.md` 的仓库根目录运行以下命令。首次连接时，客户端会通过 Homebrew 安装缺少的 sing-box。

```bash
bash clients/macos/build.sh
open "$HOME/Applications/Wayline.app"
```

1. 点击圆形电源键连接或断开。下方的「全局模式」开关关闭时按需代理，连接后也可直接切换。按需模式适合 Google 搜索、Codex、ChatGPT、Antigravity 和指定 IP。全局模式会代理公网 TCP，局域网直连。
2. 首次连接时，输入代理服务提供的用户名和密码，点击「保存并连接」。代理密码保存在 macOS 登录钥匙串中。
3. 首次使用时，请用 Mac 管理员账号授权安装后台服务。此后同一 Mac 用户可直接连接、断开和切换模式。重新保存代理账号或更换 Mac 用户后，需要再次授权。Wayline 显示「已连接」后，代理会在后台运行，关闭面板也会保持连接。

点击右上角的设置图标，可切换浅色、跟随系统或深色，也可检查更新或编辑代理账号。外观会自动保存。已连接时保存账号或密码会按当前模式立即重连，未连接时只保存账号。

点击「连接详情」可查看接口、分流 DNS 和节点状态。复制诊断信息时会排除用户名和账号。通过验证的管理员可从底部「代理网站」打开抽屉，点域名原位编辑，按回车保存或 Esc 取消。悬停时点击右侧垃圾桶，在原行确认移除。「＋」可粘贴多个域名，「多选」可批量编辑或移除。

Wayline 每 250 毫秒读取一次流量，以最近三次采样间隔计算网速。后台服务状态每两秒刷新一次。蓝色实线表示下载，紫色虚线表示上传。将指针移到曲线上可查看最近一分钟的速率。累计值来自当前隧道接口。节点 TCP 连接数统计本机到节点端口的已建立连接，空闲时可以为零。「已连接」表示本地进程和接口已就绪，无法保证目标网站可用。

首次同步前，内置网页规则仍然生效。点击「连接详情」里的「打开 Google」可验证访问。TUN 上传和下载速度包含直连流量。

### macOS 命令行客户端

在同一仓库根目录运行以下命令，安装 `minbot-proxy` 并启用后台服务。

```bash
bash install-macos.sh install
minbot-proxy enable
```

服务会立即启动，并在开机后自动运行。TUN 需要系统权限，因此启用时会请求一次
管理员密码；生成的私密配置仅保存为 root 可读（权限 `600`），不会写入仓库。

```bash
minbot-proxy status    # 实时状态面板，每 2 秒刷新，q 退出
minbot-proxy logs      # 最近 100 行重要日志
minbot-proxy add-domain example.com  # 仅限网站管理员
minbot-proxy disable   # 停止并禁用自动启动
minbot-proxy run       # 需要调试时在前台运行
```

客户端日志默认使用 `warn` 级别，仅保留告警和错误，避免输出每条连接记录。动态新增域名
会复用本机已保存的用户名和 Keychain 密码。更新脚本或修改账号后，再执行一次 `minbot-proxy enable`，即可刷新后台配置并
重启服务。

### Chrome

在 `chrome://extensions` 开启开发者模式，加载
[`clients/chrome`](clients/chrome) 目录。扩展可配置账号、启停代理。公开 PAC 只返回直连规则。

### iPhone / iPad

使用开源 Karing 导入 [`clients/karing/karing.template.yaml`](clients/karing/karing.template.yaml)
的个人副本。不要把已填写密码的配置上传或提交到仓库。

完整步骤见 [客户端配置](docs/client-setup.md)。

## 本地开发

```bash
python3.12 -m venv .venv
. .venv/bin/activate
python -m pip install -e '.[test]'
pytest -q
```

本地运行前，至少设置 `PROXY_USERNAME` 和 `PROXY_PASSWORD`：

```bash
set -a
. ./.env.local
set +a
python -m minbot_selective_proxy.server
```

不要把 `.env.local`、真实账号或密码提交到 Git。

## 文档

- [架构与安全边界](docs/architecture-security.md)
- [客户端配置](docs/client-setup.md)
- [Allowlist 管理](docs/allowlist-operations.md)
- [Zeabur 部署](docs/deployment-zeabur.md)
- [版本发布与安装分发](docs/release-distribution.md)
- [故障排查](docs/troubleshooting.md)

## License

MIT
