# 版本发布与安装分发

## 决策

macOS 一键安装脚本的权威来源是本公开仓库。README 使用固定版本标签的 GitHub Raw
HTTPS 地址，避免执行会随 `main` 变化的脚本，也避免通过未加密 HTTP 下载可执行
内容。

推荐入口：

```text
https://raw.githubusercontent.com/MinBotAI/MinBot-Selective-Proxy/<tag>/install-macos.sh
```

禁止把 `http://<proxy-host>:<port>/...` 作为 shell 安装源。该端口没有为安装文件
提供 TLS，中间人可替换脚本。

## 发布流程

1. 更新版本、代码、测试和文档。
2. 运行 pytest、shell 语法检查、sing-box 配置检查和 Docker 构建。
3. 提交并推送 `main`。
4. 创建不可移动的语义化版本标签，例如 `v1.0.0`。
5. 从标签地址重新下载脚本，核对 SHA-256 与仓库文件一致。
6. 用全新临时目录验证一键安装流程。
7. 更新 README 中的固定标签，仅在需要更换推荐版本时发布新标签。

## 可选 HTTPS 镜像

若 GitHub 在某些网络中不稳定，可增加以下镜像，但不能替代本仓库作为源码：

| 方案 | 用途 | 要求 |
| --- | --- | --- |
| `minbotai.com` 静态文件 | 中国网络的稳定下载入口 | HTTPS、固定版本路径、发布时校验 SHA-256 |
| 独立 Zeabur 静态 Service | 与官网解耦 | HTTPS 域名、只读构建、固定版本路径 |
| GitHub Release asset | 固定二进制或脚本附件 | 标签、校验和、发布记录 |

任何镜像都必须从已发布标签生成，文件校验和必须一致。不得从 SnapCrabBE 构建目录
复制或维护第二份逻辑源码。

## 更新模型

初次安装使用固定标签；安装后的 `minbot-proxy update` 从本仓库 `main` 获取最新 CLI。
这一区分让首次执行可审计，同时保留主动更新能力。若未来面向更多用户，应把更新也
切换为签名 release，并在安装前验证校验和或签名。

## Wayline 自动更新

客户端使用 [Sparkle 2.11.1](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.1)。
构建脚本核验官方压缩包的 SHA-256，并将框架和许可证随应用分发。
Wayline 1.4.2 起，客户端在启动时和运行期间每 6 小时检查 GitHub 最新正式版的 `wayline.xml`。
1.4.1 及更早版本需手动安装一次新版。原更新地址 `appcast.xml` 保留 v1.5.8 的签名清单。不要用新密钥覆盖旧清单。
下载前核验更新清单，解压前核验 DMG 签名。更新包准备好后，面板在后台且没有未完成的操作时可自动重启，也可以在正常退出时安装。更新不会主动断开代理。

1. 在 `clients/macos/sparkle.sh` 同时递增 `mac_version` 和 `mac_build`。Sparkle 按整数构建号比较版本。
2. 在签名 Mac 的登录钥匙串中保留专用密钥，账号名为 `ai.minbot.wayline.sparkle`，应用标识符仍为 `ai.minbot.selective-proxy.panel`。不要把私钥写进仓库、脚本或发布附件。首次使用签名工具可能需要批准钥匙串访问。密钥丢失时旧客户端无法验证新密钥，需重新分发手动安装包。
3. 运行以下命令（示例使用 Git 标签 v1.5.9）。脚本核验 1.3.4 基础镜像的 SHA-256，保留双架构内核和许可证，为 Wayline 重新生成安装窗口。

```bash
mkdir -p dist/updates
python3.12 -m venv dist/dmg-env
source dist/dmg-env/bin/activate
python -m pip install dmgbuild==2.0.0
gh release download v1.5.8 -p MinBot-Selective-Proxy-1.3.4.dmg -D dist --skip-existing
dmg=dist/updates/Wayline-1.4.2.dmg
bash clients/macos/update-dmg.sh dist/MinBot-Selective-Proxy-1.3.4.dmg "$dmg"
bash clients/macos/sign-feed.sh v1.5.9 "$dmg"
python3 clients/macos/test-update.py
```

4. 发布前确认 Git 标签与清单链接一致。在 GitHub Release 草稿中同时上传 DMG、`wayline.xml`、`appcast.xml` 和 `SHA256SUMS`，再将草稿发布为最新正式版。每次发布都要带上这两份清单，包括仅更新 CLI 的版本（此时保留上一份已签名清单和原 DMG 链接）。
5. 从 `https://github.com/MinBotAI/MinBot-Selective-Proxy/releases/latest/download/wayline.xml` 回读并比对新清单及其指向的 DMG。确认同一路径下的 `appcast.xml` 与 v1.5.8 的清单逐字节一致。

本地端到端测试会使用临时应用、临时密钥和回环地址，执行一次真实替换和重启。该测试不操作系统代理或真实用户的代理设置。
