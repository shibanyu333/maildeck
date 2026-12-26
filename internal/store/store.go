package store

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"

	"github.com/shibanyu333/maildeck/internal/models"
)

type Store struct {
	mu          sync.Mutex
	dir         string
	accounts    string
	credentials string
	settings    string
}

func New() (*Store, error) {
	dir, err := defaultDataDir()
	if err != nil {
		return nil, err
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	_ = os.Chmod(dir, 0o700)
	return &Store{
		dir:         dir,
		accounts:    filepath.Join(dir, "accounts.json"),
		credentials: filepath.Join(dir, "credentials.json"),
		settings:    filepath.Join(dir, "settings.json"),
	}, nil
}

func defaultDataDir() (string, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	switch runtime.GOOS {
	case "darwin":
		return filepath.Join(home, "Library", "Application Support", "MailDeck"), nil
	case "windows":
		if appData := os.Getenv("APPDATA"); appData != "" {
			return filepath.Join(appData, "MailDeck"), nil
		}
		return filepath.Join(home, "AppData", "Roaming", "MailDeck"), nil
	default:
		if cfg := os.Getenv("XDG_CONFIG_HOME"); cfg != "" {
			return filepath.Join(cfg, "maildeck"), nil
		}
		return filepath.Join(home, ".config", "maildeck"), nil
	}
}

func (s *Store) Dir() string {
	return s.dir
}

func writeSecure(path string, data []byte) error {
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, data, 0o600); err != nil {
		return err
	}
	if err := os.Rename(tmp, path); err != nil {
		_ = os.Remove(tmp)
		return err
	}
	_ = os.Chmod(path, 0o600)
	return nil
}

func (s *Store) LoadAccounts() ([]models.Account, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := os.ReadFile(s.accounts)
	if os.IsNotExist(err) {
		return []models.Account{}, nil
	}
	if err != nil {
		return nil, err
	}
	var accounts []models.Account
	if err := json.Unmarshal(data, &accounts); err != nil {
		return nil, err
	}
	return accounts, nil
}

func (s *Store) SaveAccounts(accounts []models.Account) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := json.MarshalIndent(accounts, "", "  ")
	if err != nil {
		return err
	}
	return writeSecure(s.accounts, data)
}

func (s *Store) LoadCredentials() (map[string]string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := os.ReadFile(s.credentials)
	if os.IsNotExist(err) {
		return map[string]string{}, nil
	}
	if err != nil {
		return nil, err
	}
	var creds map[string]string
	if err := json.Unmarshal(data, &creds); err != nil {
		return nil, err
	}
	if creds == nil {
		creds = map[string]string{}
	}
	return creds, nil
}

func (s *Store) SaveCredentials(creds map[string]string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	data, err := json.MarshalIndent(creds, "", "  ")
	if err != nil {
		return err
	}
	return writeSecure(s.credentials, data)
}

func (s *Store) Password(accountID string) (string, error) {
	creds, err := s.LoadCredentials()
	if err != nil {
		return "", err
	}
	return creds[accountID], nil
}

func (s *Store) SetPassword(accountID, password string) error {
	creds, err := s.LoadCredentials()
	if err != nil {
		return err
	}
	creds[accountID] = password
	return s.SaveCredentials(creds)
}

func (s *Store) DeletePassword(accountID string) error {
	creds, err := s.LoadCredentials()
	if err != nil {
		return err
	}
	delete(creds, accountID)
	return s.SaveCredentials(creds)
}

func (s *Store) LoadSettings() models.Settings {
	s.mu.Lock()
	defer s.mu.Unlock()
	def := models.DefaultSettings()
	data, err := os.ReadFile(s.settings)
	if err != nil {
		return def
	}
	st := def
	if err := json.Unmarshal(data, &st); err != nil {
		return def
	}
	if st.FetchLimit <= 0 {
		st.FetchLimit = def.FetchLimit
	}
	if strings.TrimSpace(st.TranslateTargetLang) == "" {
		st.TranslateTargetLang = def.TranslateTargetLang
	}
	return st
}

func (s *Store) SaveSettings(st models.Settings) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if st.FetchLimit <= 0 {
		st.FetchLimit = models.DefaultSettings().FetchLimit
	}
	data, err := json.MarshalIndent(st, "", "  ")
	if err != nil {
		return err
	}
	return writeSecure(s.settings, data)
}

func (s *Store) ResolveAccount(emailOpt string) (models.Account, string, error) {
	accounts, err := s.LoadAccounts()
	if err != nil {
		return models.Account{}, "", err
	}
	if len(accounts) == 0 {
		return models.Account{}, "", fmt.Errorf("尚未配置任何邮箱账号，请先在界面添加或运行 maildeck import")
	}
	var acc models.Account
	target := strings.TrimSpace(strings.ToLower(emailOpt))
	if target == "" {
		acc = accounts[0]
	} else {
		found := false
		for _, a := range accounts {
			if strings.ToLower(a.Email) == target {
				acc = a
				found = true
				break
			}
		}
		if !found {
			return models.Account{}, "", fmt.Errorf("未找到账号：%s", emailOpt)
		}
	}
	pw, err := s.Password(acc.ID)
	if err != nil {
		return models.Account{}, "", err
	}
	if pw == "" {
		return models.Account{}, "", fmt.Errorf("账号 %s 缺少授权码或密码", acc.Email)
	}
	return acc, pw, nil
}

func NewID() string {
	var b [16]byte
	_, _ = rand.Read(b[:])
	b[6] = (b[6] & 0x0f) | 0x40
	b[8] = (b[8] & 0x3f) | 0x80
	h := strings.ToUpper(hex.EncodeToString(b[:]))
	return fmt.Sprintf("%s-%s-%s-%s-%s", h[0:8], h[8:12], h[12:16], h[16:20], h[20:32])
}
