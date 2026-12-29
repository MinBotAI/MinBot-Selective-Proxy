# Allowlist 管理

## 日常操作

使用 Wayline 1.4.3 登录 `LQQ` 或 `michelle` 后可查看完整域名列表，可新增或移除根域名。输入
`example.com` 即可，不要输入 `https://`、端口、路径或通配符。

已在 macOS CLI 登录时，也可以直接动态增加根域名：

```bash
minbot-proxy add-domain example.com
```

命令复用本地用户名文件和 Keychain 密码，通过固定公钥校验的 TLS 入口调用管理 API。
密码不会写入 shell history。公开下载不含任何共享域名。

Wayline 1.4.3 和 CLI 1.5.10 通过 `GET /api/routing` 同步只读后缀。此接口需要 TLS 和有效账号，普通账号也能读取规则，但不能管理。管理操作更新同一份持久化列表，客户端每分钟同步，热加载仅影响新连接。删除共享后缀不会移除内置站点、应用规则或仍匹配的父域名。

旧版导出入口如下。

- PAC：`/proxy.pac`
- 文本规则：`/domains.list`
- sing-box source ruleset：`/domains.sing-box.json`

三个入口只向通过认证的管理员返回域名。匿名 PAC 全部直连，匿名 sing-box 只保留 IP 规则。

## 默认覆盖范围

v1.3.6 的默认集合按服务维护，覆盖常见的 AI、Google/YouTube、社交通信、流媒体、
开发协作、海外新闻与知识站点。默认条目必须能在当前大陆代理规则中得到支持，或有
大陆节点的失败实测；根域名会自动覆盖其子域名。

2026-08-21 的审阅后共有 249 个根域名：246 个存在于每日更新的
[`proxy-list.txt`](https://github.com/Loyalsoldier/v2ray-rules-dat)，另外三个
`gamma.app`、`heygen.com`、`pkg.dev` 由大陆节点实测无法建立 HTTPS 连接。未命中规则
且可直连、已失效或无法证明仍有必要的 33 个条目已移除；仅供 Codex/ChatGPT 使用的
Apple App Attest 端点改由进程规则覆盖，不再扩大普通 App 的 allowlist。

“中国大陆不可访问”会随地区、运营商和时间变化，因此默认集合是常用服务基线，不是
对所有受限网站的永久穷举。缺失服务仍应通过管理 API 增加其第一方根域名。共享
基础设施规则会扩大代理流量与带宽消耗，不得仅因某个境外服务使用了某家 CDN、登录、
监控或客服供应商，就把该供应商的整个根域名加入默认集合。

### 2026-10-20 视频站补充

默认集合增加 22 个专用域名，共 271 个后缀。爱壹帆的 `iyf.tv` 覆盖首页、
`m10.iyf.tv` API、图片和相关接口；`pipecdn.vip` 覆盖本次浏览器实测的 HLS
播放列表和 TS 分片。补充 `yfsp.tv`，以及欧乐影院、泥巴/泥视频的专用域名。
后两组按 v2fly/domain-list-community 的 `olevod` 和 `mudvod` 列表核对，
并不表示每个备用域名或每部影片都完成播放验收。

来源：
- https://github.com/v2fly/domain-list-community/blob/master/data/iyf
- https://github.com/v2fly/domain-list-community/blob/master/data/olevod
- https://github.com/v2fly/domain-list-community/blob/master/data/mudvod

完整 Karing 新手恢复包使用静态自定义分流，不会因服务器 allowlist 更新自动变化。
可用 `clients/karing/update_backup_rules.py` 对私有原包进行增量更新：只替换
`karing_routing_group.json` 中唯一的 MinBot 代理组，保留其余 ZIP 条目原始内容。
发布时沿用原有分享 token、域名和下载路径；已导入的旧静态包需要重新恢复或手动
同步分流。恢复会覆盖 Karing 原配置，应先备份接收者自己的其他配置。

## API

请通过固定公钥的 TLS 入口管理域名。Mac CLI 对应命令如下。

```bash
minbot-proxy list-domains
minbot-proxy add-domain example.com
minbot-proxy remove-domain example.com
```

普通账号不能修改列表。不要通过明文 HTTP 提交管理员密码。

## 持久化

`PROXY_DOMAINS` 是部署时的初始 allowlist；管理 API 的修改写入
`PROXY_DOMAINS_STATE_PATH`。默认路径位于 `/tmp`，容器重建后会恢复初始值。

长期使用应选择一种方式：

1. 为状态路径挂载只供本服务使用的持久卷；或
2. 定期把确认后的列表同步到部署平台的 `PROXY_DOMAINS` Secret。

持久卷不得与 SnapCrabBE 或其他业务服务共享。
