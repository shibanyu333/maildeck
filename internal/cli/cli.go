package cli

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/shibanyu333/maildeck/internal/imap"
	"github.com/shibanyu333/maildeck/internal/models"
	"github.com/shibanyu333/maildeck/internal/privacy"
	"github.com/shibanyu333/maildeck/internal/smtp"
	"github.com/shibanyu333/maildeck/internal/store"
	"github.com/shibanyu333/maildeck/internal/transfer"
	"github.com/shibanyu333/maildeck/internal/web"
)

const Version = "2.0.0-go"

type parsedOpts struct {
	pos    []string
	values map[string]string
	flags  map[string]bool
}

var valuedFlags = map[string]bool{
	"--account": true, "--folder": true, "--limit": true,
	"--to": true, "--cc": true, "--subject": true,
	"--body": true, "--body-file": true, "--addr": true,
}

func parseArgs(args []string) parsedOpts {
	o := parsedOpts{
		values: map[string]string{},
		flags:  map[string]bool{},
	}
	for i := 0; i < len(args); i++ {
		a := args[i]
		if valuedFlags[a] && i+1 < len(args) {
			o.values[a] = args[i+1]
			i++
		} else if strings.HasPrefix(a, "-") {
			o.flags[a] = true
		} else {
			o.pos = append(o.pos, a)
		}
	}
	return o
}

func Run(args []string) error {
	st, err := store.New()
	if err != nil {
		return err
	}
	if len(args) == 0 {
		return web.Serve(st, "127.0.0.1:0", true)
	}

	cmd := args[0]
	rest := args[1:]
	switch cmd {
	case "help", "--help", "-h":
		printUsage()
		return nil
	case "version", "--version", "-v":
		fmt.Printf("MailDeck %s\n", Version)
		return nil
	case "gui", "serve":
		o := parseArgs(rest)
		addr := o.values["--addr"]
		if addr == "" {
			addr = "127.0.0.1:0"
		}
		openBrowser := cmd == "gui" && !o.flags["--no-open"]
		return web.Serve(st, addr, openBrowser)
	case "accounts":
		return cmdAccounts(st, rest)
	case "list":
		return cmdList(st, rest)
	case "search":
		return cmdSearch(st, rest)
	case "read":
		return cmdRead(st, rest)
	case "send":
		return cmdSend(st, rest)
	case "test":
		return cmdTest(st, rest)
	case "export":
		return cmdExport(st, rest)
	case "import":
		return cmdImport(st, rest)
	default:
		printUsage()
		return fmt.Errorf("未知命令：%s", cmd)
	}
}

func printJSON(v any) error {
	data, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	fmt.Println(string(data))
	return nil
}

func cmdAccounts(st *store.Store, args []string) error {
	o := parseArgs(args)
	accounts, err := st.LoadAccounts()
	if err != nil {
		return err
	}
	creds, _ := st.LoadCredentials()
	if o.flags["--json"] {
		rows := make([]map[string]any, 0, len(accounts))
		for _, a := range accounts {
			rows = append(rows, map[string]any{
				"id":          a.ID,
				"email":       a.Email,
				"displayName": a.DisplayName,
				"provider":    a.Provider,
				"imap":        models.JoinAddr(a.IMAPHost, a.IMAPPort),
				"smtp":        models.JoinAddr(a.SMTPHost, a.SMTPPort),
				"hasPassword": creds[a.ID] != "",
			})
		}
		return printJSON(rows)
	}
	if len(accounts) == 0 {
		fmt.Println("尚未配置任何邮箱账号。")
		return nil
	}
	for _, a := range accounts {
		status := "缺少凭据"
		if creds[a.ID] != "" {
			status = "已配置凭据"
		}
		fmt.Printf("- %s (%s, %s)  IMAP %s  SMTP %s\n",
			a.Email, a.ProviderName(), status,
			models.JoinAddr(a.IMAPHost, a.IMAPPort),
			models.JoinAddr(a.SMTPHost, a.SMTPPort),
		)
	}
	return nil
}

func cmdList(st *store.Store, args []string) error {
	o := parseArgs(args)
	acc, pw, err := st.ResolveAccount(o.values["--account"])
	if err != nil {
		return err
	}
	folder := o.values["--folder"]
	if folder == "" {
		folder = "INBOX"
	}
	limit := st.LoadSettings().FetchLimit
	if v, err := strconv.Atoi(o.values["--limit"]); err == nil && v > 0 {
		limit = v
	}

	c, err := imap.ConnectAndLogin(acc, pw)
	if err != nil {
		return err
	}
	defer c.Logout()

	msgs, total, err := c.FetchRecent(acc, folder, limit)
	if err != nil {
		return err
	}
	if o.flags["--json"] {
		return printJSON(msgs)
	}
	fmt.Printf("[%s / %s] 共 %d 封，显示最新 %d 封：\n", acc.Email, folder, total, len(msgs))
	for _, m := range msgs {
		mark := "*"
		if m.IsRead {
			mark = " "
		}
		fmt.Printf("%s [UID %s] %s | %s | %s\n", mark, m.UID, m.FormattedDate, m.SenderName, m.Subject)
	}
	return nil
}

func cmdSearch(st *store.Store, args []string) error {
	o := parseArgs(args)
	if len(o.pos) == 0 || strings.TrimSpace(o.pos[0]) == "" {
		return fmt.Errorf("用法：maildeck search <关键词> [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]")
	}
	query := o.pos[0]
	acc, pw, err := st.ResolveAccount(o.values["--account"])
	if err != nil {
		return err
	}
	folder := o.values["--folder"]
	if folder == "" {
		folder = "INBOX"
	}
	limit := st.LoadSettings().FetchLimit
	if v, err := strconv.Atoi(o.values["--limit"]); err == nil && v > 0 {
		limit = v
	}

	c, err := imap.ConnectAndLogin(acc, pw)
	if err != nil {
		return err
	}
	defer c.Logout()

	msgs, total, err := c.Search(acc, folder, query, limit)
	if err != nil {
		return err
	}
	if o.flags["--json"] {
		return printJSON(msgs)
	}
	fmt.Printf("[%s / %s] 搜索「%s」匹配 %d 封，显示最新 %d 封：\n", acc.Email, folder, query, total, len(msgs))
	for _, m := range msgs {
		mark := "*"
		if m.IsRead {
			mark = " "
		}
		fmt.Printf("%s [UID %s] %s | %s | %s\n", mark, m.UID, m.FormattedDate, m.SenderName, m.Subject)
	}
	return nil
}

func cmdRead(st *store.Store, args []string) error {
	o := parseArgs(args)
	if len(o.pos) == 0 || strings.TrimSpace(o.pos[0]) == "" {
		return fmt.Errorf("用法：maildeck read <UID> [--account <邮箱>] [--folder <文件夹>] [--html] [--json]")
	}
	uid := o.pos[0]
	acc, pw, err := st.ResolveAccount(o.values["--account"])
	if err != nil {
		return err
	}
	folder := o.values["--folder"]
	if folder == "" {
		folder = "INBOX"
	}

	c, err := imap.ConnectAndLogin(acc, pw)
	if err != nil {
		return err
	}
	defer c.Logout()

	plain, html, err := c.FetchBody(folder, uid)
	if err != nil {
		return err
	}
	sanitized := privacy.SanitizeHTML(html, true)
	if o.flags["--json"] {
		out := map[string]any{
			"account": acc.Email,
			"folder":  folder,
			"uid":     uid,
			"plain":   plain,
		}
		if o.flags["--html"] && sanitized.SanitizedHTML != "" {
			out["html_sanitized"] = sanitized.SanitizedHTML
			out["blocked_remote_images"] = sanitized.BlockedRemoteImages
			out["suspected_pixels"] = sanitized.SuspectedPixels
		}
		return printJSON(out)
	}
	if o.flags["--html"] && sanitized.SanitizedHTML != "" {
		fmt.Println(sanitized.SanitizedHTML)
		return nil
	}
	fmt.Println(plain)
	return nil
}

func cmdSend(st *store.Store, args []string) error {
	o := parseArgs(args)
	toRaw := o.values["--to"]
	if toRaw == "" {
		return fmt.Errorf("用法：maildeck send --to <收件人> [--cc <抄送>] --subject <主题> (--body <正文> | --body-file <路径>) [--account <发件人>]")
	}
	var body string
	if bf := o.values["--body-file"]; bf != "" {
		b, err := os.ReadFile(expandHome(bf))
		if err != nil {
			return err
		}
		body = string(b)
	} else if b, ok := o.values["--body"]; ok {
		body = b
	} else {
		return fmt.Errorf("请通过 --body 或 --body-file 指定邮件正文")
	}

	acc, pw, err := st.ResolveAccount(o.values["--account"])
	if err != nil {
		return err
	}
	toList := models.SplitAddresses(toRaw)
	ccList := models.SplitAddresses(o.values["--cc"])
	if err := smtp.Send(acc, pw, toList, ccList, o.values["--subject"], body); err != nil {
		return err
	}
	fmt.Printf("发送成功：%s -> %s\n", acc.Email, strings.Join(toList, ", "))
	return nil
}

func cmdTest(st *store.Store, args []string) error {
	o := parseArgs(args)
	var targets []models.Account
	if emailOpt := o.values["--account"]; emailOpt != "" {
		acc, _, err := st.ResolveAccount(emailOpt)
		if err != nil {
			return err
		}
		targets = []models.Account{acc}
	} else {
		var err error
		targets, err = st.LoadAccounts()
		if err != nil {
			return err
		}
	}
	if len(targets) == 0 {
		return fmt.Errorf("尚未配置任何邮箱账号")
	}

	failed := false
	for _, acc := range targets {
		pw, _ := st.Password(acc.ID)
		if pw == "" {
			fmt.Printf("[%s] 缺少授权码/密码\n", acc.Email)
			failed = true
			continue
		}
		imapRes := "IMAP OK"
		if c, err := imap.ConnectAndLogin(acc, pw); err != nil {
			imapRes = "IMAP FAIL (" + err.Error() + ")"
			failed = true
		} else {
			c.Logout()
		}
		smtpRes := "SMTP OK"
		if err := smtp.TestLogin(acc, pw); err != nil {
			smtpRes = "SMTP FAIL (" + err.Error() + ")"
			failed = true
		}
		fmt.Printf("[%s] %s | %s\n", acc.Email, imapRes, smtpRes)
	}
	if failed {
		return fmt.Errorf("部分账号连接测试未通过")
	}
	return nil
}

func cmdExport(st *store.Store, args []string) error {
	o := parseArgs(args)
	if len(o.pos) == 0 {
		return fmt.Errorf("用法：maildeck export <输出文件.json> [--no-passwords] [--no-settings]")
	}
	outPath := expandHome(o.pos[0])
	data, count, err := transfer.Export(st, !o.flags["--no-passwords"], !o.flags["--no-settings"])
	if err != nil {
		return err
	}
	if err := transfer.WriteSecureFile(outPath, data); err != nil {
		return err
	}
	fmt.Printf("已导出 %d 个账号到 %s（权限 600）\n", count, outPath)
	return nil
}

func cmdImport(st *store.Store, args []string) error {
	o := parseArgs(args)
	if len(o.pos) == 0 {
		return fmt.Errorf("用法：maildeck import <配置文件.json|csv|txt>")
	}
	inPath := expandHome(o.pos[0])
	data, err := os.ReadFile(inPath)
	if err != nil {
		return err
	}
	summary, err := transfer.ImportBytes(st, data)
	if err != nil {
		return err
	}
	fmt.Println(summary.String())
	return nil
}

func expandHome(p string) string {
	if strings.HasPrefix(p, "~/") {
		if home, err := os.UserHomeDir(); err == nil {
			return filepath.Join(home, p[2:])
		}
	}
	return p
}

func printUsage() {
	fmt.Printf(`MailDeck %s（跨平台 Go 邮箱客户端 / CLI）

用法：
  maildeck                        启动本地 Web 界面并自动打开浏览器
  maildeck serve [--addr 127.0.0.1:0] [--no-open]
  maildeck accounts [--json]
  maildeck list [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]
  maildeck search <关键词> [--account <邮箱>] [--folder <文件夹>] [--limit <数量>] [--json]
  maildeck read <UID> [--account <邮箱>] [--folder <文件夹>] [--html] [--json]
  maildeck send --to <收件人[,收件人]> [--cc <抄送>] --subject <主题> (--body <正文> | --body-file <路径>) [--account <发件人>]
  maildeck test [--account <邮箱>]
  maildeck export <输出文件.json> [--no-passwords] [--no-settings]
  maildeck import <配置文件.json|csv|txt>
  maildeck help | version
`, Version)
}
