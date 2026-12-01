package main

import (
	"context"
	"os"
	"path/filepath"
	"testing"

	"github.com/sseaan/Veyora/services/sync-server/internal/store"
)

func TestInitCreatesDatabaseAndFirstToken(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	if err := run([]string{"init", "-data-dir", dir}); err != nil {
		t.Fatalf("init: %v", err)
	}
	if _, err := os.Stat(filepath.Join(dir, "veyora.db")); err != nil {
		t.Fatalf("database not created: %v", err)
	}
	st, err := store.Open(context.Background(), filepath.Join(dir, "veyora.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	count, err := st.TokenCount(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if count != 1 {
		t.Fatalf("token count = %d, want 1", count)
	}

	// Running init again must not mint another token.
	if err := run([]string{"init", "-data-dir", dir}); err != nil {
		t.Fatal(err)
	}
	count, err = st.TokenCount(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if count != 1 {
		t.Fatalf("token count after second init = %d, want 1", count)
	}
}

func TestTokenCreateListRevoke(t *testing.T) {
	dir := filepath.Join(t.TempDir(), "data")
	if err := run([]string{"init", "-data-dir", dir}); err != nil {
		t.Fatal(err)
	}
	if err := run([]string{"token", "create", "-label", "second", "-data-dir", dir}); err != nil {
		t.Fatalf("token create: %v", err)
	}
	if err := run([]string{"token", "list", "-data-dir", dir}); err != nil {
		t.Fatalf("token list: %v", err)
	}
	if err := run([]string{"status", "-data-dir", dir}); err != nil {
		t.Fatalf("status: %v", err)
	}
	if err := run([]string{"device", "list", "-data-dir", dir}); err != nil {
		t.Fatalf("device list: %v", err)
	}
}

func TestUnknownCommandFails(t *testing.T) {
	if err := run([]string{"nope"}); err == nil {
		t.Fatal("expected unknown command to fail")
	}
}

func TestExtractGlobalFlags(t *testing.T) {
	rest, dir, listen := extractGlobalFlags([]string{"serve", "-data-dir", "/tmp/x", "-listen=127.0.0.1:1"})
	if dir != "/tmp/x" || listen != "127.0.0.1:1" {
		t.Fatalf("dir=%q listen=%q", dir, listen)
	}
	if len(rest) != 1 || rest[0] != "serve" {
		t.Fatalf("rest = %v", rest)
	}
}
