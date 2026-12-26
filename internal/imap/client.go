package imap

import (
	"bufio"
	"crypto/tls"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
	"unicode/utf16"

	"github.com/shibanyu333/maildeck/internal/mimeutil"
	"github.com/shibanyu333/maildeck/internal/models"
)

type Client struct {
	conn           net.Conn
	br             *bufio.Reader
	tag            int
	selectedFolder string
	lastExists     int
}

type taggedResp struct {
	lines    []string
	literals [][]byte
	status   string
}

var (
	reUID   = regexp.MustCompile(`(?i)UID\s+(\d+)`)
	reFlags = regexp.MustCompile(`(?i)FLAGS\s*\(([^)]*)\)`)
	reLit   = regexp.MustCompile(`\{(\d+)\}$`)
)

func ConnectAndLogin(acc models.Account, password string) (*Client, error) {
	if acc.IMAPSecurity != "" && acc.IMAPSecurity != models.SecuritySSL {
		return nil, fmt.Errorf("IMAP 当前仅支持 SSL/TLS（端口 993）")
	}
	dialer := &net.Dialer{Timeout: 15 * time.Second}
	conn, err := tls.DialWithDialer(dialer, "tcp", models.JoinAddr(acc.IMAPHost, acc.IMAPPort), &tls.Config{
		ServerName: acc.IMAPHost,
		MinVersion: tls.VersionTLS12,
	})
	if err != nil {
		return nil, fmt.Errorf("连接 IMAP 失败：%w", err)
	}
	c := &Client{conn: conn, br: bufio.NewReaderSize(conn, 65536)}
	_ = conn.SetDeadline(time.Now().Add(25 * time.Second))

	greeting, err := c.readLine()
	if err != nil {
		_ = c.Close()
		return nil, fmt.Errorf("读取 IMAP 握手失败：%w", err)
	}
	if !strings.Contains(strings.ToUpper(greeting), "OK") && !strings.HasPrefix(greeting, "*") {
		_ = c.Close()
		return nil, fmt.Errorf("IMAP 握手异常：%s", greeting)
	}

	tag := c.nextTag()
	cmd := fmt.Sprintf("%s LOGIN %s %s\r\n", tag, quote(acc.EffectiveUsername()), quote(password))
	if err := c.send(cmd); err != nil {
		_ = c.Close()
		return nil, err
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		_ = c.Close()
		return nil, err
	}
	if !strings.HasPrefix(strings.ToUpper(resp.status), tag+" OK") {
		_ = c.Close()
		return nil, fmt.Errorf("IMAP 登录失败：%s", resp.status)
	}
	return c, nil
}

func (c *Client) Logout() {
	if c.conn == nil {
		return
	}
	tag := c.nextTag()
	_ = c.send(tag + " LOGOUT\r\n")
	_ = c.Close()
}

func (c *Client) Close() error {
	if c.conn != nil {
		err := c.conn.Close()
		c.conn = nil
		return err
	}
	return nil
}

func (c *Client) nextTag() string {
	c.tag++
	return fmt.Sprintf("A%04d", c.tag)
}

func (c *Client) send(s string) error {
	_ = c.conn.SetWriteDeadline(time.Now().Add(20 * time.Second))
	_, err := io.WriteString(c.conn, s)
	return err
}

func (c *Client) readLine() (string, error) {
	_ = c.conn.SetReadDeadline(time.Now().Add(30 * time.Second))
	line, err := c.br.ReadString('\n')
	if err != nil {
		return "", err
	}
	line = strings.TrimSuffix(line, "\n")
	line = strings.TrimSuffix(line, "\r")
	return line, nil
}

func (c *Client) readTagged(tag string) (taggedResp, error) {
	var resp taggedResp
	for {
		line, err := c.readLine()
		if err != nil {
			return resp, err
		}
		resp.lines = append(resp.lines, line)
		if m := reLit.FindStringSubmatch(line); len(m) == 2 {
			size, err := strconv.Atoi(m[1])
			if err == nil && size >= 0 && size < 25_000_000 {
				buf := make([]byte, size)
				_ = c.conn.SetReadDeadline(time.Now().Add(30 * time.Second))
				if _, err := io.ReadFull(c.br, buf); err != nil {
					return resp, err
				}
				resp.literals = append(resp.literals, buf)
			}
		}
		if strings.HasPrefix(line, tag+" ") {
			resp.status = line
			return resp, nil
		}
	}
}

func quote(s string) string {
	s = strings.ReplaceAll(s, `\`, `\\`)
	s = strings.ReplaceAll(s, `"`, `\"`)
	return `"` + s + `"`
}

func (c *Client) ListFolders() ([]models.Folder, error) {
	tag := c.nextTag()
	if err := c.send(tag + " LIST \"\" \"*\"\r\n"); err != nil {
		return nil, err
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return nil, err
	}
	seen := map[string]bool{}
	var folders []models.Folder
	for _, line := range resp.lines {
		if !strings.HasPrefix(line, "* LIST ") || strings.Contains(strings.ToLower(line), `\noselect`) {
			continue
		}
		name := parseFolderName(line)
		if name == "" || seen[name] {
			continue
		}
		seen[name] = true
		folders = append(folders, models.Folder{
			Name:        name,
			DisplayName: folderDisplayName(name),
		})
	}
	if len(folders) == 0 {
		return []models.Folder{{Name: "INBOX", DisplayName: "收件箱"}}, nil
	}
	sort.Slice(folders, func(i, j int) bool {
		if strings.EqualFold(folders[i].Name, "INBOX") {
			return true
		}
		if strings.EqualFold(folders[j].Name, "INBOX") {
			return false
		}
		return folders[i].DisplayName < folders[j].DisplayName
	})
	return folders, nil
}

func parseFolderName(line string) string {
	if strings.HasSuffix(line, `"`) {
		trimmed := line[:len(line)-1]
		if idx := strings.LastIndex(trimmed, `"`); idx >= 0 {
			return trimmed[idx+1:]
		}
	}
	parts := strings.Fields(line)
	if len(parts) == 0 {
		return ""
	}
	return parts[len(parts)-1]
}

func folderDisplayName(name string) string {
	l := strings.ToLower(name)
	switch {
	case l == "inbox":
		return "收件箱"
	case strings.Contains(l, "sent"):
		return "已发送"
	case strings.Contains(l, "draft"):
		return "草稿箱"
	case strings.Contains(l, "deleted"), strings.Contains(l, "trash"), strings.Contains(l, "bin"):
		return "已删除"
	case strings.Contains(l, "junk"), strings.Contains(l, "spam"):
		return "垃圾邮件"
	case strings.Contains(l, "archive"):
		return "归档"
	case strings.Contains(l, "starred"), strings.Contains(l, "flagged"):
		return "星标"
	default:
		return decodeModifiedUTF7(name)
	}
}

func decodeModifiedUTF7(s string) string {
	var out strings.Builder
	for i := 0; i < len(s); i++ {
		if s[i] != '&' {
			out.WriteByte(s[i])
			continue
		}
		if i+1 < len(s) && s[i+1] == '-' {
			out.WriteByte('&')
			i++
			continue
		}
		end := strings.IndexByte(s[i+1:], '-')
		if end < 0 {
			out.WriteByte(s[i])
			continue
		}
		b64 := strings.ReplaceAll(s[i+1:i+1+end], ",", "/")
		if pad := (4 - len(b64)%4) % 4; pad > 0 {
			b64 += strings.Repeat("=", pad)
		}
		raw, err := base64.StdEncoding.DecodeString(b64)
		if err != nil || len(raw)%2 != 0 {
			out.WriteString(s[i : i+1+end+1])
		} else {
			u16 := make([]uint16, len(raw)/2)
			for j := range u16 {
				u16[j] = uint16(raw[2*j])<<8 | uint16(raw[2*j+1])
			}
			out.WriteString(string(utf16.Decode(u16)))
		}
		i += end + 1
	}
	return out.String()
}

func (c *Client) selectFolder(folder string) (int, error) {
	return c.selectFolderForce(folder, false)
}

func (c *Client) selectFolderForce(folder string, force bool) (int, error) {
	if !force && c.selectedFolder == folder && c.selectedFolder != "" {
		return c.lastExists, nil
	}
	tag := c.nextTag()
	if err := c.send(fmt.Sprintf("%s SELECT %s\r\n", tag, quote(folder))); err != nil {
		return 0, err
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return 0, err
	}
	if !strings.HasPrefix(strings.ToUpper(resp.status), tag+" OK") {
		return 0, fmt.Errorf("无法打开文件夹 %s：%s", folder, resp.status)
	}
	exists := 0
	for _, line := range resp.lines {
		if strings.HasSuffix(strings.ToUpper(line), " EXISTS") {
			fields := strings.Fields(line)
			if len(fields) >= 2 {
				if n, err := strconv.Atoi(fields[1]); err == nil {
					exists = n
				}
			}
		}
	}
	c.selectedFolder = folder
	c.lastExists = exists
	return exists, nil
}

func (c *Client) Noop() error {
	tag := c.nextTag()
	if err := c.send(tag + " NOOP\r\n"); err != nil {
		return err
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return err
	}
	for _, line := range resp.lines {
		if strings.HasSuffix(strings.ToUpper(line), " EXISTS") {
			fields := strings.Fields(line)
			if len(fields) >= 2 {
				if n, err := strconv.Atoi(fields[1]); err == nil {
					c.lastExists = n
				}
			}
		}
	}
	if !strings.HasPrefix(strings.ToUpper(resp.status), tag+" OK") {
		return fmt.Errorf("NOOP 失败：%s", resp.status)
	}
	return nil
}

func (c *Client) FetchRecent(acc models.Account, folder string, limit int) ([]models.MessageSummary, int, error) {
	if limit <= 0 {
		limit = 35
	}
	// Always refresh SELECT when listing recent mail so EXISTS reflects newly arrived messages immediately.
	exists, err := c.selectFolderForce(folder, true)
	if err != nil {
		return nil, 0, err
	}
	if exists == 0 {
		return []models.MessageSummary{}, 0, nil
	}
	start := exists - limit + 1
	if start < 1 {
		start = 1
	}
	seqs := make([]int, 0, exists-start+1)
	for i := start; i <= exists; i++ {
		seqs = append(seqs, i)
	}
	msgs, err := c.fetchHeaders(acc, folder, seqs)
	return msgs, exists, err
}

func (c *Client) Search(acc models.Account, folder, query string, limit int) ([]models.MessageSummary, int, error) {
	if limit <= 0 {
		limit = 35
	}
	q := strings.TrimSpace(query)
	if q == "" {
		return c.FetchRecent(acc, folder, limit)
	}
	if _, err := c.selectFolder(folder); err != nil {
		return nil, 0, err
	}

	isASCII := true
	for _, r := range q {
		if r > 127 {
			isASCII = false
			break
		}
	}

	var rawMatches []int
	if isASCII {
		tag := c.nextTag()
		qq := quote(q)
		cmd := fmt.Sprintf("%s SEARCH OR (OR SUBJECT %s FROM %s) TEXT %s\r\n", tag, qq, qq, qq)
		if err := c.send(cmd); err != nil {
			return nil, 0, err
		}
		resp, err := c.readTagged(tag)
		if err != nil {
			return nil, 0, err
		}
		if !strings.HasPrefix(strings.ToUpper(resp.status), tag+" OK") {
			return nil, 0, fmt.Errorf("服务器搜索失败：%s", resp.status)
		}
		rawMatches = parseSearchNums(resp.lines)
	} else {
		subj, err := c.searchUTF8Field("SUBJECT", q)
		if err != nil {
			return nil, 0, err
		}
		rawMatches = append(rawMatches, subj...)
		if from, err := c.searchUTF8Field("FROM", q); err == nil {
			rawMatches = append(rawMatches, from...)
		}
	}

	uniq := map[int]bool{}
	var sorted []int
	for _, n := range rawMatches {
		if !uniq[n] {
			uniq[n] = true
			sorted = append(sorted, n)
		}
	}
	sort.Ints(sorted)
	if len(sorted) == 0 {
		return []models.MessageSummary{}, 0, nil
	}
	total := len(sorted)
	if len(sorted) > limit {
		sorted = sorted[len(sorted)-limit:]
	}
	msgs, err := c.fetchHeaders(acc, folder, sorted)
	return msgs, total, err
}

func (c *Client) searchUTF8Field(field, query string) ([]int, error) {
	tag := c.nextTag()
	if err := c.send(fmt.Sprintf("%s SEARCH CHARSET UTF-8 %s {%d}\r\n", tag, field, len(query))); err != nil {
		return nil, err
	}
	cont, err := c.readLine()
	if err != nil {
		return nil, err
	}
	if strings.HasPrefix(cont, "+") {
		if err := c.send(query + "\r\n"); err != nil {
			return nil, err
		}
		resp, err := c.readTagged(tag)
		if err != nil {
			return nil, err
		}
		if !strings.HasPrefix(strings.ToUpper(resp.status), tag+" OK") {
			return nil, fmt.Errorf("服务器搜索失败：%s", resp.status)
		}
		return parseSearchNums(resp.lines), nil
	}
	if strings.HasPrefix(cont, tag+" ") {
		if strings.HasPrefix(strings.ToUpper(cont), tag+" OK") {
			return nil, nil
		}
		return nil, fmt.Errorf("服务器搜索失败：%s", cont)
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return nil, err
	}
	if !strings.HasPrefix(strings.ToUpper(resp.status), tag+" OK") {
		return nil, fmt.Errorf("服务器搜索失败：%s", resp.status)
	}
	lines := append([]string{cont}, resp.lines...)
	return parseSearchNums(lines), nil
}

func parseSearchNums(lines []string) []int {
	var nums []int
	for _, line := range lines {
		if !strings.HasPrefix(strings.ToUpper(line), "* SEARCH") {
			continue
		}
		fields := strings.Fields(line)
		for i := 2; i < len(fields); i++ {
			if n, err := strconv.Atoi(fields[i]); err == nil {
				nums = append(nums, n)
			}
		}
	}
	return nums
}

func (c *Client) fetchHeaders(acc models.Account, folder string, seqs []int) ([]models.MessageSummary, error) {
	if len(seqs) == 0 {
		return []models.MessageSummary{}, nil
	}
	var seqSet string
	if seqs[len(seqs)-1]-seqs[0]+1 == len(seqs) {
		seqSet = fmt.Sprintf("%d:%d", seqs[0], seqs[len(seqs)-1])
	} else {
		parts := make([]string, len(seqs))
		for i, n := range seqs {
			parts[i] = strconv.Itoa(n)
		}
		seqSet = strings.Join(parts, ",")
	}
	tag := c.nextTag()
	cmd := fmt.Sprintf("%s FETCH %s (UID FLAGS BODY.PEEK[HEADER.FIELDS (SUBJECT FROM TO CC DATE)])\r\n", tag, seqSet)
	if err := c.send(cmd); err != nil {
		return nil, err
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return nil, err
	}

	var msgs []models.MessageSummary
	litIdx := 0
	for _, line := range resp.lines {
		if !strings.HasPrefix(line, "* ") || !strings.Contains(strings.ToUpper(line), " FETCH ") {
			continue
		}
		fields := strings.Fields(line)
		seq, _ := strconv.Atoi(fields[1])
		uid := strconv.Itoa(seq)
		if m := reUID.FindStringSubmatch(line); len(m) == 2 {
			uid = m[1]
		}
		isRead := false
		if m := reFlags.FindStringSubmatch(line); len(m) == 2 {
			isRead = strings.Contains(strings.ToLower(m[1]), `\seen`)
		}
		headerRaw := ""
		if strings.HasSuffix(line, "}") && litIdx < len(resp.literals) {
			headerRaw = string(resp.literals[litIdx])
			litIdx++
		}
		hdrs := mimeutil.ParseHeaders(headerRaw)
		subject := mimeutil.DecodeHeader(hdrs["subject"])
		if subject == "" {
			subject = "(无主题)"
		}
		from := mimeutil.DecodeHeader(hdrs["from"])
		senderName, senderEmail := models.ParseSender(from)
		rawDate := hdrs["date"]
		parsedDate := mimeutil.ParseDate(rawDate)
		unix := int64(0)
		if !parsedDate.IsZero() {
			unix = parsedDate.Unix()
		}
		msgs = append(msgs, models.MessageSummary{
			AccountID:      acc.ID,
			Folder:         folder,
			UID:            uid,
			SequenceNumber: seq,
			Subject:        subject,
			From:           from,
			SenderName:     senderName,
			SenderEmail:    senderEmail,
			To:             mimeutil.DecodeHeader(hdrs["to"]),
			Cc:             mimeutil.DecodeHeader(hdrs["cc"]),
			RawDate:        rawDate,
			FormattedDate:  models.FormatDisplayDate(parsedDate, rawDate),
			UnixDate:       unix,
			IsRead:         isRead,
		})
	}

	// Sort strictly by IMAP UID descending (exact server arrival order) so messages never jump
	// out of order due to sender timezone/clock skew or missing Date headers.
	sort.Slice(msgs, func(i, j int) bool {
		ui, ei := strconv.Atoi(msgs[i].UID)
		uj, ej := strconv.Atoi(msgs[j].UID)
		if ei == nil && ej == nil && ui != uj {
			return ui > uj
		}
		if msgs[i].SequenceNumber != msgs[j].SequenceNumber {
			return msgs[i].SequenceNumber > msgs[j].SequenceNumber
		}
		return msgs[i].UnixDate > msgs[j].UnixDate
	})
	return msgs, nil
}

func (c *Client) FetchBody(folder, uid string) (plain, html string, err error) {
	if _, err := c.selectFolder(folder); err != nil {
		return "", "", err
	}
	tag := c.nextTag()
	if err := c.send(fmt.Sprintf("%s UID FETCH %s (BODY.PEEK[])\r\n", tag, uid)); err != nil {
		return "", "", err
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return "", "", err
	}
	if len(resp.literals) == 0 {
		return "", "", fmt.Errorf("未读取到邮件正文")
	}
	p, h := mimeutil.ExtractBody(string(resp.literals[0]))
	return p, h, nil
}

func (c *Client) MarkRead(folder, uid string) error {
	if _, err := c.selectFolder(folder); err != nil {
		return err
	}
	tag := c.nextTag()
	if err := c.send(fmt.Sprintf("%s UID STORE %s +FLAGS (\\Seen)\r\n", tag, uid)); err != nil {
		return err
	}
	_, err := c.readTagged(tag)
	return err
}
