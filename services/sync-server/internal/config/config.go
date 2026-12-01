// Package config loads the sync server configuration from environment
// variables. A personal instance must stay easy to run, so every value has a
// safe default and there is no config file format to maintain.
package config

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Config is the resolved server configuration.
type Config struct {
	Listen            string
	DataDir           string
	TokenHashes       []string
	TLSCert           string
	TLSKey            string
	AllowInsecureHTTP bool
	MaxBatch          int
	MaxPull           int64
	MaxBodyBytes      int64
	ReadHeaderTimeout time.Duration
	WriteTimeout      time.Duration
	IdleTimeout       time.Duration
}

// Default returns the built-in defaults.
func Default() Config {
	return Config{
		Listen:            "127.0.0.1:8787",
		DataDir:           "./data",
		MaxBatch:          1000,
		MaxPull:           5000,
		MaxBodyBytes:      8 << 20,
		ReadHeaderTimeout: 10 * time.Second,
		WriteTimeout:      60 * time.Second,
		IdleTimeout:       120 * time.Second,
	}
}

// FromEnv builds a configuration from the environment.
func FromEnv() (Config, error) {
	cfg := Default()
	if v := strings.TrimSpace(os.Getenv("VEYORA_LISTEN")); v != "" {
		cfg.Listen = v
	}
	if v := strings.TrimSpace(os.Getenv("VEYORA_DATA_DIR")); v != "" {
		cfg.DataDir = v
	}
	if v := strings.TrimSpace(os.Getenv("VEYORA_TOKEN_HASH")); v != "" {
		for _, part := range strings.Split(v, ",") {
			hash := strings.ToLower(strings.TrimSpace(part))
			if hash == "" {
				continue
			}
			if len(hash) != 64 || !isHex(hash) {
				return cfg, fmt.Errorf("VEYORA_TOKEN_HASH must be a 64 character hex SHA-256 digest")
			}
			cfg.TokenHashes = append(cfg.TokenHashes, hash)
		}
	}
	cfg.TLSCert = strings.TrimSpace(os.Getenv("VEYORA_TLS_CERT"))
	cfg.TLSKey = strings.TrimSpace(os.Getenv("VEYORA_TLS_KEY"))
	cfg.AllowInsecureHTTP = envBool("VEYORA_ALLOW_INSECURE_HTTP")
	if err := envInt("VEYORA_MAX_BATCH", &cfg.MaxBatch); err != nil {
		return cfg, err
	}
	if err := envInt64("VEYORA_MAX_PULL", &cfg.MaxPull); err != nil {
		return cfg, err
	}
	if err := cfg.Validate(); err != nil {
		return cfg, err
	}
	return cfg, nil
}

// Validate rejects configurations that would expose sync data in clear text.
func (c Config) Validate() error {
	if c.Listen == "" {
		return fmt.Errorf("VEYORA_LISTEN must not be empty")
	}
	if c.DataDir == "" {
		return fmt.Errorf("VEYORA_DATA_DIR must not be empty")
	}
	if c.MaxBatch < 1 || c.MaxBatch > 10000 {
		return fmt.Errorf("VEYORA_MAX_BATCH must be between 1 and 10000")
	}
	if c.MaxPull < 1 || c.MaxPull > 20000 {
		return fmt.Errorf("VEYORA_MAX_PULL must be between 1 and 20000")
	}
	if c.MaxBodyBytes < 1<<20 || c.MaxBodyBytes > 256<<20 {
		return fmt.Errorf("request body limit must be between 1 MiB and 256 MiB")
	}
	hasCert := c.TLSCert != "" || c.TLSKey != ""
	if hasCert && (c.TLSCert == "" || c.TLSKey == "") {
		return fmt.Errorf("VEYORA_TLS_CERT and VEYORA_TLS_KEY must be set together")
	}
	if !hasCert && !c.AllowInsecureHTTP && !c.isLoopback() {
		return fmt.Errorf("refusing to serve plain HTTP on %q: set VEYORA_TLS_CERT/VEYORA_TLS_KEY, bind to a loopback address, or explicitly set VEYORA_ALLOW_INSECURE_HTTP=1 for a trusted LAN", c.Listen)
	}
	return nil
}

// TLSEnabled reports whether the server terminates TLS itself.
func (c Config) TLSEnabled() bool { return c.TLSCert != "" && c.TLSKey != "" }

// DatabasePath is the SQLite file inside the data directory.
func (c Config) DatabasePath() string { return filepath.Join(c.DataDir, "veyora.db") }

func (c Config) isLoopback() bool {
	host, _, err := net.SplitHostPort(c.Listen)
	if err != nil {
		return false
	}
	if host == "" {
		return false
	}
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}

func envBool(name string) bool {
	v := strings.ToLower(strings.TrimSpace(os.Getenv(name)))
	return v == "1" || v == "true" || v == "yes"
}

func envInt(name string, out *int) error {
	v := strings.TrimSpace(os.Getenv(name))
	if v == "" {
		return nil
	}
	n, err := strconv.Atoi(v)
	if err != nil {
		return fmt.Errorf("%s must be an integer: %w", name, err)
	}
	*out = n
	return nil
}

func envInt64(name string, out *int64) error {
	v := strings.TrimSpace(os.Getenv(name))
	if v == "" {
		return nil
	}
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil {
		return fmt.Errorf("%s must be an integer: %w", name, err)
	}
	*out = n
	return nil
}

func isHex(s string) bool {
	for _, r := range s {
		if (r < '0' || r > '9') && (r < 'a' || r > 'f') {
			return false
		}
	}
	return true
}
