package smtp

import (
	"crypto/rand"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"fmt"
	"net"
	stdsmtp "net/smtp"
	"strings"
	"time"

	"github.com/shibanyu333/maildeck/internal/mimeutil"
	"github.com/shibanyu333/maildeck/internal/models"
)

type loginAuth struct {
	username, password string
}

func (a *loginAuth) Start(server *stdsmtp.ServerInfo) (string, []byte, error) {
	return "LOGIN", nil, nil
}

func (a *loginAuth) Next(fromServer []byte, more bool) ([]byte, error) {
	if !more {
		return nil, nil
	}
	prompt := strings.ToLower(string(fromServer))
	if strings.Contains(prompt, "user") {
		return []byte(a.username), nil
	}
	if strings.Contains(prompt, "pass") {
		return []byte(a.password), nil
	}
	return nil, fmt.Errorf("未知 SMTP 认证提示：%s", string(fromServer))
}

func dial(acc models.Account) (*stdsmtp.Client, error) {
	addr := models.JoinAddr(acc.SMTPHost, acc.SMTPPort)
	tlsCfg := &tls.Config{ServerName: acc.SMTPHost, MinVersion: tls.VersionTLS12}
	dialer := &net.Dialer{Timeout: 15 * time.Second}

	if acc.SMTPSecurity == models.SecuritySTARTTLS {
		conn, err := dialer.Dial("tcp", addr)
		if err != nil {
			return nil, fmt.Errorf("连接 SMTP 失败：%w", err)
		}
		_ = conn.SetDeadline(time.Now().Add(25 * time.Second))
		c, err := stdsmtp.NewClient(conn, acc.SMTPHost)
		if err != nil {
			_ = conn.Close()
			return nil, err
		}
		if err := c.Hello("maildeck.local"); err != nil {
			_ = c.Close()
			return nil, err
		}
		if err := c.StartTLS(tlsCfg); err != nil {
			_ = c.Close()
			return nil, fmt.Errorf("STARTTLS 协商失败：%w", err)
		}
		return c, nil
	}

	conn, err := tls.DialWithDialer(dialer, "tcp", addr, tlsCfg)
	if err != nil {
		return nil, fmt.Errorf("连接 SMTP(TLS) 失败：%w", err)
	}
	_ = conn.SetDeadline(time.Now().Add(25 * time.Second))
	c, err := stdsmtp.NewClient(conn, acc.SMTPHost)
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	if err := c.Hello("maildeck.local"); err != nil {
		_ = c.Close()
		return nil, err
	}
	return c, nil
}

func TestLogin(acc models.Account, password string) error {
	c, err := dial(acc)
	if err != nil {
		return err
	}
	defer c.Close()
	if err := c.Auth(&loginAuth{username: acc.EffectiveUsername(), password: password}); err != nil {
		return fmt.Errorf("SMTP 登录失败：%w", err)
	}
	_ = c.Quit()
	return nil
}

func Send(acc models.Account, password string, to, cc []string, subject, body string) error {
	all := make([]string, 0, len(to)+len(cc))
	for _, r := range append(append([]string{}, to...), cc...) {
		if t := strings.TrimSpace(r); t != "" {
			all = append(all, t)
		}
	}
	if len(all) == 0 {
		return fmt.Errorf("请至少填写一个收件人邮箱")
	}

	c, err := dial(acc)
	if err != nil {
		return err
	}
	defer c.Close()

	if err := c.Auth(&loginAuth{username: acc.EffectiveUsername(), password: password}); err != nil {
		return fmt.Errorf("SMTP 登录失败：%w", err)
	}
	if err := c.Mail(acc.Email); err != nil {
		return fmt.Errorf("发件人被拒绝：%w", err)
	}
	for _, rcpt := range all {
		if err := c.Rcpt(rcpt); err != nil {
			return fmt.Errorf("收件人 %s 被拒绝：%w", rcpt, err)
		}
	}
	w, err := c.Data()
	if err != nil {
		return err
	}
	msg := buildMessage(acc, to, cc, subject, body)
	if _, err := w.Write([]byte(msg)); err != nil {
		_ = w.Close()
		return err
	}
	if err := w.Close(); err != nil {
		return err
	}
	_ = c.Quit()
	return nil
}

func buildMessage(acc models.Account, to, cc []string, subject, body string) string {
	var randBuf [8]byte
	_, _ = rand.Read(randBuf[:])
	msgID := fmt.Sprintf("<%d.%s@maildeck.local>", time.Now().UnixNano(), hex.EncodeToString(randBuf[:]))

	fromHeader := fmt.Sprintf("%s <%s>", mimeutil.EncodeRFC2047(acc.EffectiveDisplayName()), acc.Email)
	encodedSubject := mimeutil.EncodeRFC2047(subject)
	b64 := base64.StdEncoding.EncodeToString([]byte(body))
	var wrapped strings.Builder
	for i := 0; i < len(b64); i += 76 {
		end := i + 76
		if end > len(b64) {
			end = len(b64)
		}
		wrapped.WriteString(b64[i:end])
		wrapped.WriteString("\r\n")
	}

	headers := []string{
		"From: " + fromHeader,
		"To: " + strings.Join(to, ", "),
	}
	if len(cc) > 0 {
		headers = append(headers, "Cc: "+strings.Join(cc, ", "))
	}
	headers = append(headers,
		"Subject: "+encodedSubject,
		"Date: "+time.Now().Format(time.RFC1123Z),
		"Message-ID: "+msgID,
		"MIME-Version: 1.0",
		"Content-Type: text/plain; charset=UTF-8",
		"Content-Transfer-Encoding: base64",
	)
	return strings.Join(headers, "\r\n") + "\r\n\r\n" + wrapped.String()
}
