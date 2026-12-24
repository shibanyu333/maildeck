# MailDeck（Go 跨平台邮箱客户端 + CLI）

使用 Go 标准库编写的零外部依赖跨平台邮箱客户端，单二进制可执行文件，支持 **macOS / Linux / Windows**。

## 功能

- **预设主流邮箱**：QQ 邮箱、QQ 企业邮、163、126、Gmail、Outlook、iCloud、阿里企业邮、飞书邮箱、自定义 SMTP/IMAP
- **收发信协议**：纯 Go 实现 `IMAP (SSL/TLS 993)` 与 `SMTP (SSL/TLS 465 & STARTTLS 587)`，无需 `curl` 等外部依赖
- **反追踪与隐私保护（默认开启）**：
  - 默认纯文本阅读邮件（可在偏好设置切换）
  - HTML 模式下使用 `<iframe sandbox="" referrerpolicy="no-referrer">` 沙盒渲染 + 严格 `CSP`
  - 自动拦截远程图片、1x1 追踪像素、CSS `background-image: url(...)`、`srcset`、`<script>`、`<iframe>`、`<form>`、`<svg>`、`on*` 事件与 `ping` 属性
  - 顶部显示拦截统计与「仅此封显示远程图片」开关
- **配置导出与多邮箱批量导入**：
  - 导出完整 JSON（可选是否包含授权码/密码与偏好设置，文件权限 `600`）
  - 导入支持 MailDeck JSON、账号数组 JSON 及「`邮箱,授权码` / `邮箱:授权码` / `邮箱----授权码`」CSV/TXT 批量导入，同邮箱自动合并更新
- **跨平台数据目录**（自动复用已有配置，不保存在源码仓库中）：
  - macOS：`~/Library/Application Support/MailDeck/`
  - Linux：`~/.config/maildeck/`
  - Windows：`%APPDATA%\MailDeck\`

## 构建（含跨平台编译）

```bash
# 编译当前平台
bash scripts/build_go.sh

# 同时交叉编译 macOS (arm64/amd64)、Linux (amd64)、Windows (amd64)
bash scripts/build_go.sh --all

# 打包 macOS 独立桌面应用 MailDeck.app（内置 Go 核心 + 原生 WKWebView 窗口）
bash scripts/package_mac_app.sh
```

## 使用

```bash
# 启动本地 Web 界面（仅监听 127.0.0.1，带随机访问 Token，自动打开浏览器）
maildeck

# CLI 命令
maildeck accounts [--json]
maildeck list [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]
maildeck search <关键词> [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]
maildeck read <UID> [--account <邮箱>] [--folder <文件夹>] [--html] [--json]
maildeck send --to <收件人> [--cc <抄送>] --subject <主题> (--body <正文> | --body-file <文件>)
maildeck test [--account <邮箱>]
maildeck export <输出文件.json> [--no-passwords] [--no-settings]
maildeck import <配置文件.json|csv|txt>
```

> 注：早期 SwiftUI macOS 原生版保存在 git 历史提交 `fa118a3` 中，可随时查阅。
