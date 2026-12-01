package api_test

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/services/sync-server/internal/api"
	"github.com/sseaan/Veyora/services/sync-server/internal/config"
	"github.com/sseaan/Veyora/services/sync-server/internal/store"
)

type testEnv struct {
	server *httptest.Server
	store  *store.Store
	token  string
}

func newEnv(t *testing.T) *testEnv {
	t.Helper()
	dir := t.TempDir()
	st, err := store.Open(context.Background(), filepath.Join(dir, "veyora.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	token, _, err := st.CreateToken(context.Background(), "test")
	if err != nil {
		t.Fatal(err)
	}
	cfg := config.Default()
	cfg.DataDir = dir
	cfg.MaxBatch = 50
	cfg.MaxPull = 50
	logger := slog.New(slog.NewTextHandler(io.Discard, nil))
	ts := httptest.NewServer(api.New(st, cfg, logger).Handler())
	t.Cleanup(ts.Close)
	return &testEnv{server: ts, store: st, token: token}
}

func (e *testEnv) do(t *testing.T, method, path string, body any, token string) (*http.Response, []byte) {
	t.Helper()
	var reader io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		reader = bytes.NewReader(b)
	}
	req, err := http.NewRequest(method, e.server.URL+path, reader)
	if err != nil {
		t.Fatal(err)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := e.server.Client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	data, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if err != nil {
		t.Fatal(err)
	}
	return resp, data
}

func (e *testEnv) register(t *testing.T, id domain.DeviceID, name string) {
	t.Helper()
	resp, body := e.do(t, http.MethodPost, "/v1/devices/register", map[string]string{
		"deviceId": string(id), "displayName": name, "platform": "macos",
	}, e.token)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("register failed: %d %s", resp.StatusCode, body)
	}
}

func TestHealthIsPublic(t *testing.T) {
	env := newEnv(t)
	resp, body := env.do(t, http.MethodGet, "/v1/health", nil, "")
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("health status = %d: %s", resp.StatusCode, body)
	}
	var health domain.HealthResponse
	if err := json.Unmarshal(body, &health); err != nil {
		t.Fatal(err)
	}
	if health.Status != "ok" || health.SchemaVersion != domain.SchemaVersion {
		t.Fatalf("health = %+v", health)
	}
	if resp.Header.Get("X-Request-Id") == "" {
		t.Fatal("missing request id header")
	}
}

func TestAuthRequired(t *testing.T) {
	env := newEnv(t)
	resp, body := env.do(t, http.MethodGet, "/v1/sync/status", nil, "")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("status = %d: %s", resp.StatusCode, body)
	}
	if !strings.Contains(resp.Header.Get("WWW-Authenticate"), "Bearer") {
		t.Fatal("missing WWW-Authenticate header")
	}
	var errResp domain.Error
	if err := json.Unmarshal(body, &errResp); err != nil {
		t.Fatal(err)
	}
	if errResp.Code != domain.CodeUnauthorized {
		t.Fatalf("error code = %q", errResp.Code)
	}

	resp, body = env.do(t, http.MethodGet, "/v1/sync/status", nil, "wrong-token")
	if resp.StatusCode != http.StatusUnauthorized {
		t.Fatalf("wrong token status = %d: %s", resp.StatusCode, body)
	}

	resp, body = env.do(t, http.MethodGet, "/v1/sync/status", nil, env.token)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("valid token status = %d: %s", resp.StatusCode, body)
	}
}

func TestPushAndPullRoundTrip(t *testing.T) {
	env := newEnv(t)
	device := domain.DeviceID("11111111-1111-4111-8111-111111111111")
	other := domain.DeviceID("22222222-2222-4222-8222-222222222222")
	env.register(t, device, "Mac")
	env.register(t, other, "Phone")

	entityID := domain.NewID()
	payload := map[string]json.RawMessage{
		"title":         json.RawMessage(`"Hades"`),
		"source":        json.RawMessage(`"local"`),
		"status":        json.RawMessage(`"backlog"`),
		"platformNames": json.RawMessage(`["Steam"]`),
	}
	versions := domain.FieldVersions{}
	for field := range payload {
		versions[field] = domain.VersionStamp{DeviceID: device, Counter: 1}
	}
	op := domain.ChangeOperation{
		OpID: domain.NewID(), DeviceID: device, Sequence: 1,
		EntityType: domain.EntityGame, EntityID: entityID, Operation: domain.OpCreate,
		Payload:       payload,
		FieldVersions: versions,
		CreatedAt:     time.Now().UTC(), SchemaVersion: domain.SchemaVersion,
	}
	pushReq := domain.PushRequest{
		SchemaVersion: domain.SchemaVersion, DeviceID: device,
		Operations: []domain.ChangeOperation{op},
	}
	resp, body := env.do(t, http.MethodPost, "/v1/sync/push", pushReq, env.token)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("push status = %d: %s", resp.StatusCode, body)
	}
	var pushResp domain.PushResponse
	if err := json.Unmarshal(body, &pushResp); err != nil {
		t.Fatal(err)
	}
	if len(pushResp.Accepted) != 1 || pushResp.Accepted[0].Sequence != 1 {
		t.Fatalf("push response = %+v", pushResp)
	}

	// Replaying the same batch must be a success with duplicates, not an error.
	resp, body = env.do(t, http.MethodPost, "/v1/sync/push", pushReq, env.token)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("replay status = %d: %s", resp.StatusCode, body)
	}
	pushResp = domain.PushResponse{}
	if err := json.Unmarshal(body, &pushResp); err != nil {
		t.Fatal(err)
	}
	if len(pushResp.Duplicates) != 1 || len(pushResp.Accepted) != 0 {
		t.Fatalf("replay response = %+v", pushResp)
	}

	pullReq := domain.PullRequest{SchemaVersion: domain.SchemaVersion, DeviceID: other, Cursor: domain.SyncCursor{}}
	resp, body = env.do(t, http.MethodPost, "/v1/sync/pull", pullReq, env.token)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("pull status = %d: %s", resp.StatusCode, body)
	}
	var pullResp domain.PullResponse
	if err := json.Unmarshal(body, &pullResp); err != nil {
		t.Fatal(err)
	}
	if len(pullResp.Operations) != 1 {
		t.Fatalf("pull returned %d operations", len(pullResp.Operations))
	}
	got := pullResp.Operations[0]
	if got.OpID != op.OpID || got.EntityID != entityID || got.Sequence != 1 {
		t.Fatalf("pull operation = %+v", got)
	}
	if string(got.Payload["title"]) != `"Hades"` {
		t.Fatalf("payload = %s", got.Payload["title"])
	}
	if pullResp.Resume == "" {
		t.Fatal("pull response must carry a resume token")
	}
	if len(pullResp.Devices) != 2 {
		t.Fatalf("devices = %+v", pullResp.Devices)
	}
}

func TestPullRequiresRegisteredDevice(t *testing.T) {
	env := newEnv(t)
	resp, body := env.do(t, http.MethodPost, "/v1/sync/pull", domain.PullRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      "44444444-4444-4444-8444-444444444444",
	}, env.token)
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("status = %d: %s", resp.StatusCode, body)
	}
}

func TestMalformedRequests(t *testing.T) {
	env := newEnv(t)
	cases := []struct {
		name   string
		method string
		path   string
		body   string
		code   string
		status int
	}{
		{"empty push", http.MethodPost, "/v1/sync/push", "", domain.CodeInvalidRequest, http.StatusBadRequest},
		{"bad json", http.MethodPost, "/v1/sync/push", `{"schemaVersion":`, domain.CodeInvalidRequest, http.StatusBadRequest},
		{"unknown field", http.MethodPost, "/v1/sync/push", `{"schemaVersion":1,"deviceId":"11111111-1111-4111-8111-111111111111","operations":[],"bogus":1}`, domain.CodeInvalidRequest, http.StatusBadRequest},
		{"wrong schema", http.MethodPost, "/v1/sync/pull", `{"schemaVersion":2,"deviceId":"11111111-1111-4111-8111-111111111111"}`, domain.CodeSchemaUnsupported, http.StatusUnprocessableEntity},
		{"bad device id", http.MethodPost, "/v1/sync/pull", `{"schemaVersion":1,"deviceId":"nope"}`, domain.CodeValidationFailed, http.StatusBadRequest},
		{"unknown endpoint", http.MethodGet, "/v1/nope", "", domain.CodeNotFound, http.StatusNotFound},
	}
	for _, c := range cases {
		req, err := http.NewRequest(c.method, env.server.URL+c.path, strings.NewReader(c.body))
		if err != nil {
			t.Fatal(err)
		}
		if c.body != "" {
			req.Header.Set("Content-Type", "application/json")
		}
		req.Header.Set("Authorization", "Bearer "+env.token)
		resp, err := env.server.Client().Do(req)
		if err != nil {
			t.Fatal(err)
		}
		data, _ := io.ReadAll(resp.Body)
		resp.Body.Close()
		if resp.StatusCode != c.status {
			t.Errorf("%s: status = %d, want %d (%s)", c.name, resp.StatusCode, c.status, data)
			continue
		}
		var errResp domain.Error
		if err := json.Unmarshal(data, &errResp); err != nil {
			t.Errorf("%s: response is not a typed error: %s", c.name, data)
			continue
		}
		if errResp.Code != c.code {
			t.Errorf("%s: code = %q, want %q", c.name, errResp.Code, c.code)
		}
	}
}

func TestBatchLimitEnforced(t *testing.T) {
	env := newEnv(t)
	device := domain.DeviceID("11111111-1111-4111-8111-111111111111")
	env.register(t, device, "Mac")

	ops := make([]domain.ChangeOperation, 0, 60)
	for i := uint64(1); i <= 60; i++ {
		id := domain.NewID()
		ops = append(ops, domain.ChangeOperation{
			OpID: domain.NewID(), DeviceID: device, Sequence: i,
			EntityType: domain.EntityGame, EntityID: id, Operation: domain.OpCreate,
			Payload: map[string]json.RawMessage{
				"title":         json.RawMessage(`"G` + strconv.FormatUint(i, 10) + `"`),
				"source":        json.RawMessage(`"local"`),
				"status":        json.RawMessage(`"backlog"`),
				"platformNames": json.RawMessage(`["Steam"]`),
			},
			FieldVersions: domain.FieldVersions{
				"title": {DeviceID: device, Counter: i}, "source": {DeviceID: device, Counter: i},
				"status": {DeviceID: device, Counter: i}, "platformNames": {DeviceID: device, Counter: i},
			},
			CreatedAt: time.Now().UTC(), SchemaVersion: domain.SchemaVersion,
		})
	}
	resp, body := env.do(t, http.MethodPost, "/v1/sync/push", domain.PushRequest{
		SchemaVersion: domain.SchemaVersion, DeviceID: device, Operations: ops,
	}, env.token)
	if resp.StatusCode != http.StatusRequestEntityTooLarge {
		t.Fatalf("status = %d: %s", resp.StatusCode, body)
	}
}

func TestDeviceRevocationBlocksPush(t *testing.T) {
	env := newEnv(t)
	device := domain.DeviceID("11111111-1111-4111-8111-111111111111")
	env.register(t, device, "Mac")

	resp, body := env.do(t, http.MethodPost, "/v1/devices/revoke", map[string]string{"deviceId": string(device)}, env.token)
	if resp.StatusCode != http.StatusOK {
		t.Fatalf("revoke status = %d: %s", resp.StatusCode, body)
	}
	resp, body = env.do(t, http.MethodPost, "/v1/sync/push", domain.PushRequest{
		SchemaVersion: domain.SchemaVersion, DeviceID: device,
		Operations: []domain.ChangeOperation{{
			OpID: domain.NewID(), DeviceID: device, Sequence: 1,
			EntityType: domain.EntityGame, EntityID: domain.NewID(), Operation: domain.OpCreate,
			Payload: map[string]json.RawMessage{
				"title": json.RawMessage(`"X"`), "source": json.RawMessage(`"local"`),
				"status": json.RawMessage(`"backlog"`), "platformNames": json.RawMessage(`["Steam"]`),
			},
			FieldVersions: domain.FieldVersions{
				"title": {DeviceID: device, Counter: 1}, "source": {DeviceID: device, Counter: 1},
				"status": {DeviceID: device, Counter: 1}, "platformNames": {DeviceID: device, Counter: 1},
			},
			CreatedAt: time.Now().UTC(), SchemaVersion: domain.SchemaVersion,
		}},
	}, env.token)
	if resp.StatusCode != http.StatusForbidden {
		t.Fatalf("push after revoke status = %d: %s", resp.StatusCode, body)
	}
}

func TestRateLimiterReturns429(t *testing.T) {
	env := newEnv(t)
	var last *http.Response
	for i := 0; i < 80; i++ {
		resp, _ := env.do(t, http.MethodGet, "/v1/sync/status", nil, env.token)
		last = resp
		if resp.StatusCode == http.StatusTooManyRequests {
			return
		}
	}
	t.Fatalf("expected 429 after burst, last status = %d", last.StatusCode)
}
