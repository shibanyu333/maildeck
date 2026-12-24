package notify

import (
	"fmt"
	"os/exec"
	"runtime"
	"strings"
)

// Send dispatches a local OS desktop notification using built-in platform tools.
// Only sender and subject are shown to avoid exposing message bodies.
func Send(title, body string, withSound bool) error {
	title = strings.TrimSpace(title)
	if title == "" {
		title = "MailDeck"
	}
	body = strings.TrimSpace(body)
	if body == "" {
		body = "(无主题)"
	}

	switch runtime.GOOS {
	case "darwin":
		script := fmt.Sprintf(
			`display notification %q with title %q`,
			body,
			title,
		)
		if withSound {
			script += ` sound name "default"`
		}
		return exec.Command("osascript", "-e", script).Run()
	case "linux":
		args := []string{"-a", "MailDeck", title, body}
		return exec.Command("notify-send", args...).Run()
	case "windows":
		ps := fmt.Sprintf(
			`[void][System.Reflection.Assembly]::LoadWithPartialName('System.Windows.Forms');$n=New-Object System.Windows.Forms.NotifyIcon;$n.Icon=[System.Drawing.SystemIcons]::Information;$n.Visible=$true;$n.ShowBalloonTip(5000,%q,%q,[System.Windows.Forms.ToolTipIcon]::Info)`,
			title,
			body,
		)
		return exec.Command("powershell", "-NoProfile", "-Command", ps).Start()
	default:
		return nil
	}
}
