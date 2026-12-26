package imap

import (
	"fmt"
	"sync"
	"time"

	"github.com/shibanyu333/maildeck/internal/models"
)

type pooledConn struct {
	mu       sync.Mutex
	client   *Client
	key      string
	lastUsed time.Time
}

// Pool keeps separate warm TLS+IMAP connections per account ("interactive" vs "background")
// so user clicks never stall behind background prefetching or mark-read operations.
type Pool struct {
	mu    sync.Mutex
	conns map[string]*pooledConn
}

func NewPool() *Pool {
	return &Pool{
		conns: make(map[string]*pooledConn),
	}
}

func (p *Pool) entry(slotKey string) *pooledConn {
	p.mu.Lock()
	defer p.mu.Unlock()
	e, ok := p.conns[slotKey]
	if !ok {
		e = &pooledConn{}
		p.conns[slotKey] = e
	}
	return e
}

func connSignature(acc models.Account, password string) string {
	return fmt.Sprintf("%s|%d|%s|%s", acc.IMAPHost, acc.IMAPPort, acc.EffectiveUsername(), password)
}

// WithClient executes fn on the interactive connection for acc.
func (p *Pool) WithClient(acc models.Account, password string, fn func(*Client) error) error {
	return p.withSlot(acc.ID+"|ui", acc, password, fn)
}

// WithBackgroundClient executes fn on a separate background connection for acc so UI clicks are never blocked.
func (p *Pool) WithBackgroundClient(acc models.Account, password string, fn func(*Client) error) error {
	return p.withSlot(acc.ID+"|bg", acc, password, fn)
}

func (p *Pool) withSlot(slotKey string, acc models.Account, password string, fn func(*Client) error) error {
	e := p.entry(slotKey)
	e.mu.Lock()
	defer e.mu.Unlock()

	sig := connSignature(acc, password)
	// Evict stale connections or changed credentials.
	if e.client != nil && (e.key != sig || time.Since(e.lastUsed) > 4*time.Minute) {
		e.client.Logout()
		e.client = nil
	}

	// Verify connection liveness if idle for >25s.
	if e.client != nil && time.Since(e.lastUsed) > 25*time.Second {
		if err := e.client.Noop(); err != nil {
			_ = e.client.Close()
			e.client = nil
		}
	}

	reused := e.client != nil
	if e.client == nil {
		c, err := ConnectAndLogin(acc, password)
		if err != nil {
			return err
		}
		e.client = c
		e.key = sig
	}

	err := fn(e.client)
	if err != nil && reused {
		// Reconnect once transparently on broken pipe / server timeout.
		_ = e.client.Close()
		e.client = nil
		c, dialErr := ConnectAndLogin(acc, password)
		if dialErr != nil {
			return err
		}
		e.client = c
		e.key = sig
		err = fn(e.client)
	}
	if err != nil {
		_ = e.client.Close()
		e.client = nil
		return err
	}
	e.lastUsed = time.Now()
	return nil
}

// Drop closes and removes any cached connections for accountID.
func (p *Pool) Drop(accountID string) {
	p.mu.Lock()
	var dropped []*pooledConn
	for _, suffix := range []string{"|ui", "|bg"} {
		k := accountID + suffix
		if e, ok := p.conns[k]; ok {
			dropped = append(dropped, e)
			delete(p.conns, k)
		}
	}
	p.mu.Unlock()
	for _, e := range dropped {
		e.mu.Lock()
		if e.client != nil {
			e.client.Logout()
			e.client = nil
		}
		e.mu.Unlock()
	}
}

func (p *Pool) CloseAll() {
	p.mu.Lock()
	all := make([]*pooledConn, 0, len(p.conns))
	for id, e := range p.conns {
		all = append(all, e)
		delete(p.conns, id)
	}
	p.mu.Unlock()
	for _, e := range all {
		e.mu.Lock()
		if e.client != nil {
			e.client.Logout()
			e.client = nil
		}
		e.mu.Unlock()
	}
}
