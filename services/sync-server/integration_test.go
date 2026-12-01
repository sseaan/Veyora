// Package integration_test wires the real store, API handler and merge engine
// together and replays the shared fixtures end to end.
package main_test

import (
	"bytes"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"testing"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/services/sync-server/internal/api"
	"github.com/sseaan/Veyora/services/sync-server/internal/config"
	"github.com/sseaan/Veyora/services/sync-server/internal/store"
)

type fixtureScenario struct {
	Name       string                   `json:"name"`
	Devices    map[string]string        `json:"devices"`
	Operations []domain.ChangeOperation `json:"operations"`
	Expected   struct {
		Games struct {
			Total int `json:"total"`
			Live  int `json:"live"`
		} `json:"games"`
		Sessions struct {
			Total int `json:"total"`
			Live  int `json:"live"`
		} `json:"sessions"`
		ConflictCount int `json:"conflictCount"`
	} `json:"expected"`
}

func fixturePath(t *testing.T, name string) string {
	t.Helper()
	_, file, _, _ := runtime.Caller(0)
	return filepath.Join(filepath.Dir(file), "..", "..", "tests", "fixtures", "sync", name)
}

// TestOfflineDevicesConvergeThroughServer replays a fixture through the real
// HTTP surface: each device pushes its own operations, a third device pulls the
// full stream and materializes it, and the merge result must match the fixture.
func TestOfflineDevicesConvergeThroughServer(t *testing.T) {
	ctx := t.Context()
	dir := t.TempDir()
	st, err := store.Open(ctx, filepath.Join(dir, "veyora.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()

	token, _, err := st.CreateToken(ctx, "integration")
	if err != nil {
		t.Fatal(err)
	}
	cfg := config.Default()
	cfg.DataDir = dir
	server := httptest.NewServer(api.New(st, cfg, slog.New(slog.NewTextHandler(io.Discard, nil))).Handler())
	defer server.Close()

	data, err := os.ReadFile(fixturePath(t, "two-device-offline-sessions.json"))
	if err != nil {
		t.Fatal(err)
	}
	var sc fixtureScenario
	if err := json.Unmarshal(data, &sc); err != nil {
		t.Fatal(err)
	}

	byDevice := map[domain.DeviceID][]domain.ChangeOperation{}
	for _, op := range sc.Operations {
		byDevice[op.DeviceID] = append(byDevice[op.DeviceID], op)
	}

	for _, s := range sc.Devices {
		device := domain.DeviceID(s)
		post(t, server.URL, token, "/v1/devices/register", map[string]string{
			"deviceId": string(device), "displayName": "Device " + s, "platform": "macos",
		})
	}
	for device, ops := range byDevice {
		body := domain.PushRequest{
			SchemaVersion: domain.SchemaVersion,
			DeviceID:      device,
			Operations:    ops,
		}
		resp := post(t, server.URL, token, "/v1/sync/push", body)
		var pushResp domain.PushResponse
		decode(t, resp, &pushResp)
		if len(pushResp.Accepted) != len(ops) || len(pushResp.Rejected) != 0 {
			t.Fatalf("push for %s = %+v", device, pushResp)
		}
	}

	observer := domain.DeviceID("33333333-3333-4333-8333-333333333333")
	post(t, server.URL, token, "/v1/devices/register", map[string]string{
		"deviceId": string(observer), "displayName": "Observer", "platform": "harmonyos",
	})

	cursor := domain.SyncCursor{}
	resume := ""
	mat := domain.NewMaterializer(observer)
	for page := 0; page < 20; page++ {
		body := domain.PullRequest{
			SchemaVersion: domain.SchemaVersion,
			DeviceID:      observer,
			Cursor:        cursor,
			Resume:        resume,
		}
		resp := post(t, server.URL, token, "/v1/sync/pull", body)
		var pullResp domain.PullResponse
		decode(t, resp, &pullResp)
		for _, op := range pullResp.Operations {
			if _, err := mat.Apply(op); err != nil {
				t.Fatalf("apply pulled op: %v", err)
			}
		}
		cursor = pullResp.Cursor
		resume = pullResp.Resume
		if !pullResp.HasMore {
			break
		}
	}

	if got := len(mat.Entities(domain.EntityGame)); got != sc.Expected.Games.Total {
		t.Errorf("games = %d, want %d", got, sc.Expected.Games.Total)
	}
	if got := len(mat.Entities(domain.EntitySession)); got != sc.Expected.Sessions.Total {
		t.Errorf("sessions = %d, want %d", got, sc.Expected.Sessions.Total)
	}
	if got := len(mat.Conflicts()); got != sc.Expected.ConflictCount {
		t.Errorf("conflicts = %d, want %d", got, sc.Expected.ConflictCount)
	}
	if cursor[domain.DeviceID(sc.Devices["A"])] == 0 || cursor[domain.DeviceID(sc.Devices["B"])] == 0 {
		t.Errorf("cursor = %v", cursor)
	}
}

func post(t *testing.T, baseURL, token, path string, body any) []byte {
	t.Helper()
	payload, err := json.Marshal(body)
	if err != nil {
		t.Fatal(err)
	}
	req, err := http.NewRequest(http.MethodPost, baseURL+path, bytes.NewReader(payload))
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	if resp.StatusCode != 200 {
		t.Fatalf("%s: status %d: %s", path, resp.StatusCode, data)
	}
	return data
}

func decode(t *testing.T, data []byte, out any) {
	t.Helper()
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(out); err != nil {
		t.Fatalf("decode %s: %v", data, err)
	}
}
