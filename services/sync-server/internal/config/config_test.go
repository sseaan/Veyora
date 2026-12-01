package config_test

import (
	"strings"
	"testing"

	"github.com/sseaan/Veyora/services/sync-server/internal/config"
)

func TestLoopbackWithoutTLSIsAllowed(t *testing.T) {
	cfg := config.Default()
	if err := cfg.Validate(); err != nil {
		t.Fatalf("default config rejected: %v", err)
	}
	cfg.Listen = "[::1]:8787"
	if err := cfg.Validate(); err != nil {
		t.Fatalf("ipv6 loopback rejected: %v", err)
	}
	cfg.Listen = "localhost:8787"
	if err := cfg.Validate(); err != nil {
		t.Fatalf("localhost rejected: %v", err)
	}
}

func TestPublicBindWithoutTLSIsRefused(t *testing.T) {
	cfg := config.Default()
	cfg.Listen = "0.0.0.0:8787"
	if err := cfg.Validate(); err == nil {
		t.Fatal("expected public plain-HTTP bind to be refused")
	}
	cfg.AllowInsecureHTTP = true
	if err := cfg.Validate(); err != nil {
		t.Fatalf("explicit insecure opt-in rejected: %v", err)
	}
}

func TestTLSPairRequired(t *testing.T) {
	cfg := config.Default()
	cfg.Listen = "0.0.0.0:8787"
	cfg.TLSCert = "/tmp/cert.pem"
	if err := cfg.Validate(); err == nil {
		t.Fatal("expected half-configured TLS to be refused")
	}
	cfg.TLSKey = "/tmp/key.pem"
	if err := cfg.Validate(); err != nil {
		t.Fatalf("complete TLS config rejected: %v", err)
	}
	if !cfg.TLSEnabled() {
		t.Fatal("TLSEnabled must be true")
	}
}

func TestFromEnvParsesHashesAndLimits(t *testing.T) {
	hash := strings.Repeat("ab", 32)
	t.Setenv("VEYORA_TOKEN_HASH", hash+","+strings.Repeat("cd", 32))
	t.Setenv("VEYORA_MAX_BATCH", "250")
	t.Setenv("VEYORA_MAX_PULL", "1000")
	t.Setenv("VEYORA_LISTEN", "127.0.0.1:9999")
	cfg, err := config.FromEnv()
	if err != nil {
		t.Fatal(err)
	}
	if len(cfg.TokenHashes) != 2 || cfg.TokenHashes[0] != hash {
		t.Fatalf("hashes = %v", cfg.TokenHashes)
	}
	if cfg.MaxBatch != 250 || cfg.MaxPull != 1000 || cfg.Listen != "127.0.0.1:9999" {
		t.Fatalf("config = %+v", cfg)
	}
}

func TestFromEnvRejectsMalformedHash(t *testing.T) {
	t.Setenv("VEYORA_TOKEN_HASH", "not-a-hash")
	if _, err := config.FromEnv(); err == nil {
		t.Fatal("expected malformed hash to be rejected")
	}
}

func TestDatabasePath(t *testing.T) {
	cfg := config.Default()
	cfg.DataDir = "/var/lib/veyora"
	if got := cfg.DatabasePath(); got != "/var/lib/veyora/veyora.db" {
		t.Fatalf("database path = %s", got)
	}
}
