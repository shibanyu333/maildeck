package imap

import (
	"context"
	"fmt"
	"strings"
	"time"
)

// SupportsIDLE checks server CAPABILITY for RFC 2177 IDLE support.
func (c *Client) SupportsIDLE() bool {
	tag := c.nextTag()
	if err := c.send(tag + " CAPABILITY\r\n"); err != nil {
		return false
	}
	resp, err := c.readTagged(tag)
	if err != nil {
		return false
	}
	for _, line := range resp.lines {
		up := strings.ToUpper(line)
		if strings.HasPrefix(up, "* CAPABILITY") && strings.Contains(" "+up+" ", " IDLE ") {
			return true
		}
	}
	return false
}

// IdleOnce enters RFC 2177 IDLE on folder and returns as soon as the server pushes
// an untagged EXISTS / RECENT event, or maxWait elapses (normal RFC 2177 recycle), or ctx is canceled.
// Returns (gotEvent, newExists, err).
func (c *Client) IdleOnce(ctx context.Context, folder string, maxWait time.Duration) (bool, int, error) {
	if _, err := c.selectFolder(folder); err != nil {
		return false, 0, err
	}
	if maxWait <= 0 {
		maxWait = 8 * time.Minute
	}

	tag := c.nextTag()
	if err := c.send(tag + " IDLE\r\n"); err != nil {
		return false, 0, err
	}
	cont, err := c.readLine()
	if err != nil {
		return false, 0, err
	}
	if !strings.HasPrefix(cont, "+") {
		return false, 0, fmt.Errorf("服务器不支持 IDLE：%s", cont)
	}

	type readResult struct {
		line string
		err  error
	}
	// Buffered so the reader goroutine can never block on exit.
	lineCh := make(chan readResult, 16)
	doneStop := make(chan struct{})

	go func() {
		defer close(doneStop)
		deadline := time.Now().Add(maxWait + 30*time.Second)
		for {
			_ = c.conn.SetReadDeadline(deadline)
			line, rerr := c.br.ReadString('\n')
			if rerr != nil {
				lineCh <- readResult{err: rerr}
				return
			}
			line = strings.TrimRight(line, "\r\n")
			lineCh <- readResult{line: line}
			up := strings.ToUpper(line)
			if strings.HasPrefix(line, tag+" ") || strings.HasSuffix(up, " EXISTS") || strings.HasSuffix(up, " RECENT") {
				return
			}
		}
	}()

	newExists := c.lastExists
	timer := time.NewTimer(maxWait)
	defer timer.Stop()

	consumeTagged := func() error {
		_ = c.conn.SetReadDeadline(time.Now().Add(8 * time.Second))
		for {
			line, err := c.readLine()
			if err != nil {
				return err
			}
			if strings.HasPrefix(line, tag+" ") {
				return nil
			}
		}
	}

	finishAfterReaderExit := func() error {
		if err := c.send("DONE\r\n"); err != nil {
			return err
		}
		return consumeTagged()
	}

	for {
		select {
		case <-ctx.Done():
			_ = c.Close()
			<-doneStop
			return false, newExists, ctx.Err()

		case <-timer.C:
			// Send DONE; server responds with tagged OK which wakes the reader goroutine cleanly.
			if err := c.send("DONE\r\n"); err != nil {
				_ = c.Close()
				<-doneStop
				return false, newExists, err
			}
			_ = c.conn.SetReadDeadline(time.Now().Add(8 * time.Second))
			<-doneStop
			// Drain any final lines buffered by reader.
			gotEvent := false
			for len(lineCh) > 0 {
				r := <-lineCh
				if r.err != nil {
					return gotEvent, newExists, r.err
				}
				up := strings.ToUpper(r.line)
				if strings.HasSuffix(up, " EXISTS") || strings.HasSuffix(up, " RECENT") {
					gotEvent = true
					if strings.HasSuffix(up, " EXISTS") {
						fields := strings.Fields(r.line)
						if len(fields) >= 2 {
							var n int
							if _, err := fmt.Sscanf(fields[1], "%d", &n); err == nil {
								newExists = n
								c.lastExists = n
							}
						}
					}
				}
				if strings.HasPrefix(r.line, tag+" ") {
					return gotEvent, newExists, nil
				}
			}
			// DONE was already sent above; if reader exited on EXISTS/RECENT before tagged OK, only consume tagged OK (never double-send DONE).
			return gotEvent, newExists, consumeTagged()

		case res := <-lineCh:
			if res.err != nil {
				<-doneStop
				return false, newExists, res.err
			}
			up := strings.ToUpper(res.line)
			if strings.HasPrefix(res.line, tag+" ") {
				<-doneStop
				return false, newExists, nil
			}
			if strings.HasSuffix(up, " EXISTS") {
				<-doneStop
				fields := strings.Fields(res.line)
				if len(fields) >= 2 {
					var n int
					if _, err := fmt.Sscanf(fields[1], "%d", &n); err == nil {
						newExists = n
						c.lastExists = n
					}
				}
				err := finishAfterReaderExit()
				return true, newExists, err
			}
			if strings.HasSuffix(up, " RECENT") {
				<-doneStop
				err := finishAfterReaderExit()
				return true, newExists, err
			}
		}
	}
}
