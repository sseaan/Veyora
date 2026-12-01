package syncfile_test

import (
	"bytes"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"testing"

	"github.com/sseaan/Veyora/internal/syncfile"
)

const testIterations = 12_000

func mustSalt(t *testing.T, hexSalt string) []byte {
	t.Helper()
	salt, err := hex.DecodeString(hexSalt)
	if err != nil {
		t.Fatalf("bad salt: %v", err)
	}
	return salt
}

func TestEnvelopeRoundTrip(t *testing.T) {
	plaintext := []byte(`{"schemaVersion":1,"format":"sync-v1","hello":"世界"}`)
	salt := mustSalt(t, "00112233445566778899aabbccddeeff")
	nonce := mustSalt(t, "0102030405060708090a0b0c")
	aad := syncfile.ObjectAAD("veyora-sync", syncfile.ManifestPath())

	object, err := syncfile.Encrypt(plaintext, "correct horse battery staple", aad, salt, nonce, testIterations)
	if err != nil {
		t.Fatalf("encrypt: %v", err)
	}
	if len(object) < 20+16+12+16 {
		t.Fatalf("object too short: %d", len(object))
	}
	env, err := syncfile.ParseEnvelope(object)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if env.Iterations != testIterations {
		t.Fatalf("iterations = %d", env.Iterations)
	}
	if !bytes.Equal(env.Nonce, nonce) || !bytes.Equal(env.Salt, salt) {
		t.Fatal("salt/nonce not preserved")
	}

	opened, err := syncfile.Decrypt(object, "correct horse battery staple", aad)
	if err != nil {
		t.Fatalf("decrypt: %v", err)
	}
	if !bytes.Equal(opened, plaintext) {
		t.Fatal("plaintext changed")
	}
}

func TestEnvelopeDeterministic(t *testing.T) {
	// AAD and salt/nonce fully determine the ciphertext: the fixture vectors rely
	// on this, and so does the byte-for-byte parity test between clients.
	salt := mustSalt(t, "0f0e0d0c0b0a09080706050403020100")
	nonce := mustSalt(t, "aaaabbbbccccddddeeeeffff")
	aad := syncfile.ObjectAAD("veyora-sync", "changes/11111111-1111-4111-8111-111111111111/0000000001-0000000002.json.enc")
	first, err := syncfile.Encrypt([]byte("hello"), "pass", aad, salt, nonce, testIterations)
	if err != nil {
		t.Fatalf("encrypt: %v", err)
	}
	second, err := syncfile.Encrypt([]byte("hello"), "pass", aad, salt, nonce, testIterations)
	if err != nil {
		t.Fatalf("encrypt: %v", err)
	}
	if !bytes.Equal(first, second) {
		t.Fatal("encryption is not deterministic for fixed salt/nonce/aad")
	}
}

func TestEnvelopeRejectsWrongInputs(t *testing.T) {
	salt := mustSalt(t, "00112233445566778899aabbccddeeff")
	nonce := mustSalt(t, "0102030405060708090a0b0c")
	aad := syncfile.ObjectAAD("veyora-sync", syncfile.ManifestPath())
	object, err := syncfile.Encrypt([]byte("payload"), "pass", aad, salt, nonce, testIterations)
	if err != nil {
		t.Fatalf("encrypt: %v", err)
	}

	if _, err := syncfile.Decrypt(object, "wrong", aad); !errors.Is(err, syncfile.ErrDecryption) {
		t.Fatalf("wrong passphrase: %v", err)
	}
	if _, err := syncfile.Decrypt(object, "pass", aad+"x"); !errors.Is(err, syncfile.ErrDecryption) {
		t.Fatalf("wrong aad: %v", err)
	}

	tampered := append([]byte(nil), object...)
	tampered[len(tampered)-1] ^= 0x01
	if _, err := syncfile.Decrypt(tampered, "pass", aad); !errors.Is(err, syncfile.ErrDecryption) {
		t.Fatalf("tampered tag: %v", err)
	}

	future := append([]byte(nil), object...)
	future[0] = 0x02
	if _, err := syncfile.ParseEnvelope(future); !errors.Is(err, syncfile.ErrSchemaUnsupported) {
		t.Fatalf("future version: %v", err)
	}
	if _, err := syncfile.Encrypt([]byte("x"), "pass", aad, salt, nonce, 100); err == nil {
		t.Fatal("expected low iteration count to be rejected")
	}
}

func TestObjectAAD(t *testing.T) {
	cases := []struct {
		prefix string
		path   string
		want   string
	}{
		{"veyora-sync", "manifest.v1.enc", "veyora-sync/manifest.v1.enc"},
		{"/veyora-sync/", "/changes/a/0000000001-0000000002.json.enc", "veyora-sync/changes/a/0000000001-0000000002.json.enc"},
		{"", "manifest.v1.enc", "manifest.v1.enc"},
		{"", "", "/"},
	}
	for _, tc := range cases {
		if got := syncfile.ObjectAAD(tc.prefix, tc.path); got != tc.want {
			t.Fatalf("ObjectAAD(%q, %q) = %q, want %q", tc.prefix, tc.path, got, tc.want)
		}
	}
}

func TestChunkPaths(t *testing.T) {
	device := "11111111-1111-4111-8111-111111111111"
	path := syncfile.ChunkPath(device, 1, 500)
	if path != "changes/"+device+"/0000000001-0000000500.json.enc" {
		t.Fatalf("ChunkPath = %q", path)
	}
	gotDevice, start, end, err := syncfile.ParseChunkPath(path)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if gotDevice != device || start != 1 || end != 500 {
		t.Fatalf("parsed %q %d %d", gotDevice, start, end)
	}
	for _, bad := range []string{
		"changes/" + device + "/1-500.json.enc",
		"snapshots/x.json.enc",
		"changes/" + device + "/0000000500-0000000001.json.enc",
		"changes/" + device + "/0000000000-0000000500.json.enc",
	} {
		if _, _, _, err := syncfile.ParseChunkPath(bad); err == nil {
			t.Fatalf("expected %q to be rejected", bad)
		}
	}
}

func TestManifestChecksum(t *testing.T) {
	manifest := syncfile.Manifest{
		SchemaVersion: syncfile.SchemaVersion,
		Format:        syncfile.Format,
		Prefix:        "veyora-sync",
		CreatedAt:     "2026-02-01T09:00:00Z",
		UpdatedAt:     "2026-02-01T09:00:00Z",
		Revision:      1,
		Devices: []syncfile.ManifestDevice{
			{DeviceID: "11111111-1111-4111-8111-111111111111", DisplayName: "Mac", Platform: "macos", LastSeenAt: "2026-02-01T09:00:00Z"},
		},
		Chunks: []syncfile.ManifestChunk{
			{
				DeviceID:       "11111111-1111-4111-8111-111111111111",
				Start:          1,
				End:            2,
				Path:           syncfile.ChunkPath("11111111-1111-4111-8111-111111111111", 1, 2),
				OperationCount: 2,
				MaxSequence:    2,
				SHA256:         "aa",
			},
		},
	}
	if err := manifest.Seal(); err != nil {
		t.Fatalf("seal: %v", err)
	}
	if err := manifest.Verify(); err != nil {
		t.Fatalf("verify: %v", err)
	}
	if cursor := manifest.Cursor(); cursor["11111111-1111-4111-8111-111111111111"] != 2 {
		t.Fatalf("cursor = %v", cursor)
	}

	manifest.Revision = 2
	if err := manifest.Verify(); err == nil {
		t.Fatal("expected tampered revision to fail verification")
	}
}

func TestCheckedInManifestFixture(t *testing.T) {
	raw, err := os.ReadFile("../../tests/fixtures/file-sync/manifest.json")
	if err != nil {
		t.Fatalf("read fixture: %v", err)
	}
	var manifest syncfile.Manifest
	if err := json.Unmarshal(raw, &manifest); err != nil {
		t.Fatalf("decode fixture: %v", err)
	}
	if err := manifest.Verify(); err != nil {
		t.Fatalf("fixture manifest must verify: %v", err)
	}

	raw, err = os.ReadFile("../../tests/fixtures/file-sync/manifest.tampered.json")
	if err != nil {
		t.Fatalf("read tampered fixture: %v", err)
	}
	var tampered syncfile.Manifest
	if err := json.Unmarshal(raw, &tampered); err != nil {
		t.Fatalf("decode tampered fixture: %v", err)
	}
	if err := tampered.Verify(); !errors.Is(err, syncfile.ErrIntegrity) {
		t.Fatalf("tampered manifest: %v", err)
	}
}

type fixtureVectors struct {
	Cases []struct {
		Name                string `json:"name"`
		Passphrase          string `json:"passphrase"`
		Prefix              string `json:"prefix"`
		Path                string `json:"path"`
		Iterations          uint32 `json:"iterations"`
		SaltHex             string `json:"saltHex"`
		NonceHex            string `json:"nonceHex"`
		Plaintext           string `json:"plaintext"`
		PlaintextSHA256     string `json:"plaintextSha256"`
		EnvelopeHex         string `json:"envelopeHex"`
		TamperedEnvelopeHex string `json:"tamperedEnvelopeHex"`
	} `json:"cases"`
}

func TestCheckedInEnvelopeVectors(t *testing.T) {
	raw, err := os.ReadFile("../../tests/fixtures/file-sync/vectors.json")
	if err != nil {
		t.Fatalf("read vectors: %v", err)
	}
	var vectors fixtureVectors
	if err := json.Unmarshal(raw, &vectors); err != nil {
		t.Fatalf("decode vectors: %v", err)
	}
	if len(vectors.Cases) == 0 {
		t.Fatal("no vectors")
	}
	for _, tc := range vectors.Cases {
		salt, err := hex.DecodeString(tc.SaltHex)
		if err != nil {
			t.Fatalf("%s: salt: %v", tc.Name, err)
		}
		nonce, err := hex.DecodeString(tc.NonceHex)
		if err != nil {
			t.Fatalf("%s: nonce: %v", tc.Name, err)
		}
		aad := syncfile.ObjectAAD(tc.Prefix, tc.Path)
		object, err := syncfile.Encrypt([]byte(tc.Plaintext), tc.Passphrase, aad, salt, nonce, tc.Iterations)
		if err != nil {
			t.Fatalf("%s: encrypt: %v", tc.Name, err)
		}
		if got := hex.EncodeToString(object); got != tc.EnvelopeHex {
			t.Fatalf("%s: envelope mismatch\n got %s\nwant %s", tc.Name, got, tc.EnvelopeHex)
		}
		if got := syncfile.SHA256Hex([]byte(tc.Plaintext)); got != tc.PlaintextSHA256 {
			t.Fatalf("%s: plaintext sha mismatch", tc.Name)
		}
		tampered, err := hex.DecodeString(tc.TamperedEnvelopeHex)
		if err != nil {
			t.Fatalf("%s: tampered hex: %v", tc.Name, err)
		}
		if _, err := syncfile.Decrypt(tampered, tc.Passphrase, aad); !errors.Is(err, syncfile.ErrDecryption) {
			t.Fatalf("%s: tampered object must fail: %v", tc.Name, err)
		}
	}
}
