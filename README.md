# MailDeck 邮箱（macOS 原生应用）

基于 SwiftUI + Network.framework 构建的原生 macOS 邮箱客户端，支持多账号收发邮件。

## 功能

- **预设主流邮箱**：QQ 邮箱、QQ 企业邮、163 邮箱、126 邮箱、Gmail、Outlook、iCloud、阿里企业邮、飞书邮箱、自定义 SMTP/IMAP
- **收信（IMAP SSL/TLS）**：拉取文件夹列表、同步收件箱最新邮件、解码 UTF-8 / GB18030 / GBK / Big5 / Quoted-Printable / Base64、支持 HTML 与纯文本切换、自动标记已读
- **反追踪与隐私保护（默认开启）**：
  - 默认拦截所有远程图片（含 1x1 追踪像素、`display:none` 隐藏图、CSS `background-image: url(...)`、`srcset`）
  - 注入严格 `Content-Security-Policy` 并关闭 `WKWebView` JavaScript，移除 `<script>`、`<iframe>`、`<form>`、`<object>`、`<embed>`、`<link>`、`<meta http-equiv="refresh">`、`<svg>`、`on*` 事件与 `ping` 属性
  - 顶部显示拦截数量与疑似追踪像素提示，支持「仅此封显示远程图片」
  - 点击外部链接时自动剔除 `utm_*`、`fbclid`、`gclid`、`mc_eid`、`mkt_tok` 等常见追踪参数，并设置 `no-referrer`
- **发信（SMTP SSL/TLS 与 STARTTLS）**：支持多收件人、抄送、回复、连接测试（独立测试 IMAP 与 SMTP）
- **配置导出与多邮箱批量导入**：在「偏好设置（`⌘,`）」中支持导出完整 JSON 配置（可选是否包含授权码/密码及偏好设置，文件权限 `600`）；导入时支持 MailDeck JSON、账号数组 JSON 及「`邮箱,授权码` / `邮箱:授权码` / `邮箱----授权码`」CSV/TXT 批量导入，同邮箱自动合并更新，常见域名自动匹配 IMAP/SMTP 参数
- **搜索**：支持列表即时本地筛选，按回车或点击「搜索全部邮件」走 IMAP 服务器全量搜索（支持英文和中文 UTF-8）
- **凭据隔离**：项目源码与 `.app` 内**不保存任何授权码**；账号配置与授权码存储在 `~/Library/Application Support/MailDeck/`（目录权限 `700`，文件权限 `600`）

## 目录结构

- `Sources/MailDeck/` — SwiftUI 应用源码与 IMAP/SMTP 协议实现
- `scripts/build_app.sh` — 编译 release 并打包生成 `MailDeck.app`（含图标与本地签名）
- `scripts/setup_qq.py` — 从桌面 `QQ邮箱授权码.md` 导入 QQ 邮箱配置到应用数据目录
- `MailDeck.app` — 编译生成的 macOS 应用，可直接双击运行

## 常用命令

```bash
# 构建并打包 MailDeck.app
bash scripts/build_app.sh

# 导入桌面 QQ邮箱授权码.md 中的账号配置
python3 scripts/setup_qq.py

# 启动应用
open MailDeck.app
```

## CLI 命令行调用

打包后已支持无界面 CLI 调用（可软链到 `~/.local/bin/maildeck`）：

```bash
# 查看已配置账号
maildeck accounts --json

# 查看最近邮件 / 服务器搜索（支持中文 UTF-8）
maildeck list --limit 20
maildeck search "验证码" --limit 20

# 读取邮件正文（默认纯文本；--html 输出已清洗防追踪的 HTML）
maildeck read <UID>
maildeck read <UID> --html --json

# 发送邮件
maildeck send --to "target@example.com" --subject "测试" --body "你好"

# 测试所有账号 IMAP / SMTP 连通性
maildeck test

# 导出 / 导入配置文件（支持 JSON、数组 JSON、CSV/TXT 批量导入）
maildeck export ~/Desktop/maildeck-backup.json
maildeck import ~/Desktop/maildeck-backup.json
```

## 快捷键

- `⌘N`：写新邮件
- `⌘R`：刷新当前文件夹
- `⌘,`：偏好设置（默认纯文本、拉取数量、配置导入/导出）
- `⇧⌘A`：添加邮箱账号
