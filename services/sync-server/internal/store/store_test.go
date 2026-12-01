package store_test

import (
	"context"
	"database/sql"
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	_ "modernc.org/sqlite"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/services/sync-server/internal/store"
)

const (
	devA domain.DeviceID = "11111111-1111-4111-8111-111111111111"
	devB domain.DeviceID = "22222222-2222-4222-8222-222222222222"
)

func openStore(t *testing.T) *store.Store {
	t.Helper()
	st, err := store.Open(context.Background(), filepath.Join(t.TempDir(), "veyora.db"))
	if err != nil {
		t.Fatalf("open store: %v", err)
	}
	t.Cleanup(func() { st.Close() })
	return st
}

func registerDevice(t *testing.T, st *store.Store, id domain.DeviceID, name string) {
	t.Helper()
	d := domain.Device{DeviceID: id, DisplayName: name, Platform: domain.PlatformMacOS, LastSeenAt: time.Now().UTC()}
	if err := st.RegisterDevice(context.Background(), &d); err != nil {
		t.Fatalf("register device: %v", err)
	}
}

// gamePayload mirrors what a real client sends on create: a create must carry
// a complete entity, not just a title.
func gamePayload(title string) map[string]json.RawMessage {
	return map[string]json.RawMessage{
		"title":         mustRaw(title),
		"source":        mustRaw("local"),
		"status":        mustRaw("backlog"),
		"platformNames": mustRaw([]string{"Steam"}),
	}
}

func makeOp(device domain.DeviceID, seq uint64, entityID, title string, createdAt time.Time) domain.ChangeOperation {
	payload := gamePayload(title)
	versions := domain.FieldVersions{}
	for field := range payload {
		versions[field] = domain.VersionStamp{DeviceID: device, Counter: seq}
	}
	return domain.ChangeOperation{
		OpID:          domain.NewID(),
		DeviceID:      device,
		Sequence:      seq,
		EntityType:    domain.EntityGame,
		EntityID:      entityID,
		Operation:     domain.OpCreate,
		Payload:       payload,
		FieldVersions: versions,
		CreatedAt:     createdAt,
		SchemaVersion: domain.SchemaVersion,
	}
}

func mustRaw(v any) json.RawMessage {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}

func push(t *testing.T, st *store.Store, device domain.DeviceID, ops []domain.ChangeOperation) domain.PushResponse {
	t.Helper()
	resp, err := st.AppendBatch(context.Background(), domain.PushRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      device,
		Operations:    ops,
	}, 1000)
	if err != nil {
		t.Fatalf("push: %v", err)
	}
	return resp
}

func TestMigrationIsIdempotent(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "veyora.db")
	ctx := context.Background()
	st, err := store.Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	version, err := st.SchemaVersion(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if version != 1 {
		t.Fatalf("schema version = %d, want 1", version)
	}
	st.Close()

	st, err = store.Open(ctx, path)
	if err != nil {
		t.Fatalf("reopen: %v", err)
	}
	defer st.Close()
	version, err = st.SchemaVersion(ctx)
	if err != nil {
		t.Fatal(err)
	}
	if version != 1 {
		t.Fatalf("schema version after reopen = %d, want 1", version)
	}
}

func TestNewerSchemaIsRejected(t *testing.T) {
	path := filepath.Join(t.TempDir(), "veyora.db")
	ctx := context.Background()
	st, err := store.Open(ctx, path)
	if err != nil {
		t.Fatal(err)
	}
	st.Close()

	db, err := sql.Open("sqlite", path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, "PRAGMA user_version = 2"); err != nil {
		t.Fatal(err)
	}
	db.Close()

	if _, err := store.Open(ctx, path); err == nil || !strings.Contains(err.Error(), "newer") {
		t.Fatalf("expected a newer-schema rejection, got %v", err)
	}
}

func TestPushIsIdempotentAndPullPaginates(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Sean's Mac")
	registerDevice(t, st, devB, "Phone")

	entity := domain.NewID()
	now := time.Now().UTC()
	ops := []domain.ChangeOperation{
		makeOp(devA, 1, entity, "Hades", now),
		makeOp(devA, 2, entity, "Hades II", now),
	}
	resp := push(t, st, devA, ops)
	if len(resp.Accepted) != 2 || len(resp.Duplicates) != 0 || len(resp.Rejected) != 0 {
		t.Fatalf("first push = %+v", resp)
	}
	if resp.Cursor[devA] != 2 {
		t.Fatalf("cursor = %v", resp.Cursor)
	}

	resp = push(t, st, devA, ops)
	if len(resp.Accepted) != 0 || len(resp.Duplicates) != 2 {
		t.Fatalf("replayed push = %+v", resp)
	}

	pulled, err := st.Pull(context.Background(), domain.PullRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devB,
		Cursor:        domain.SyncCursor{},
	}, 5000)
	if err != nil {
		t.Fatal(err)
	}
	if len(pulled.Operations) != 2 {
		t.Fatalf("pulled %d operations, want 2", len(pulled.Operations))
	}
	if pulled.Cursor[devA] != 2 {
		t.Fatalf("pull cursor = %v", pulled.Cursor)
	}
	if pulled.Operations[0].Payload["title"] == nil {
		t.Fatal("payload lost in round trip")
	}
	if !jsonEqual(t, pulled.Operations[0].Payload["title"], `"Hades"`) {
		t.Fatalf("payload title = %s", pulled.Operations[0].Payload["title"])
	}

	again, err := st.Pull(context.Background(), domain.PullRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devB,
		Cursor:        pulled.Cursor,
		Resume:        pulled.Resume,
	}, 5000)
	if err != nil {
		t.Fatal(err)
	}
	if len(again.Operations) != 0 || again.HasMore {
		t.Fatalf("second pull returned %d operations (hasMore=%v)", len(again.Operations), again.HasMore)
	}
}

func TestPullPaginatesAndResumes(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Mac")
	registerDevice(t, st, devB, "Phone")

	now := time.Now().UTC()
	ops := make([]domain.ChangeOperation, 0, 5)
	for i := uint64(1); i <= 5; i++ {
		ops = append(ops, makeOp(devA, i, domain.NewID(), "Game", now))
	}
	push(t, st, devA, ops)

	cursor := domain.SyncCursor{}
	resume := ""
	var collected []domain.ChangeOperation
	for page := 0; page < 10; page++ {
		resp, err := st.Pull(context.Background(), domain.PullRequest{
			SchemaVersion: domain.SchemaVersion,
			DeviceID:      devB,
			Cursor:        cursor,
			Resume:        resume,
			Limit:         2,
		}, 5000)
		if err != nil {
			t.Fatal(err)
		}
		collected = append(collected, resp.Operations...)
		cursor = resp.Cursor
		resume = resp.Resume
		if !resp.HasMore {
			break
		}
	}
	if len(collected) != 5 {
		t.Fatalf("collected %d operations, want 5", len(collected))
	}
	for i := 1; i < len(collected); i++ {
		if collected[i].Sequence <= collected[i-1].Sequence {
			t.Fatalf("sequences out of order: %d then %d", collected[i-1].Sequence, collected[i].Sequence)
		}
	}
}

func TestPushRejectsSequenceReuse(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Mac")
	now := time.Now().UTC()
	push(t, st, devA, []domain.ChangeOperation{makeOp(devA, 1, domain.NewID(), "A", now)})

	resp := push(t, st, devA, []domain.ChangeOperation{makeOp(devA, 1, domain.NewID(), "B", now)})
	if len(resp.Rejected) != 1 || resp.Rejected[0].Code != domain.CodeSequenceConflict {
		t.Fatalf("expected sequence_conflict, got %+v", resp)
	}
	if len(resp.Accepted) != 0 {
		t.Fatal("rejected operation must not be stored")
	}
}

func TestPushRejectsOpIDReuseWithDifferentContent(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Mac")
	now := time.Now().UTC()
	op := makeOp(devA, 1, domain.NewID(), "Hades", now)
	push(t, st, devA, []domain.ChangeOperation{op})

	reused := op
	reused.Sequence = 2
	reused.Payload = gamePayload("Hades II")
	for field := range reused.Payload {
		reused.FieldVersions[field] = domain.VersionStamp{DeviceID: devA, Counter: 2}
	}
	resp := push(t, st, devA, []domain.ChangeOperation{reused})
	if len(resp.Rejected) != 1 || resp.Rejected[0].Code != domain.CodeConflict {
		t.Fatalf("expected conflict, got %+v", resp)
	}
}

func TestRevokedDeviceCannotPush(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Mac")
	if err := st.RevokeDevice(context.Background(), devA); err != nil {
		t.Fatal(err)
	}
	_, err := st.AppendBatch(context.Background(), domain.PushRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devA,
		Operations:    []domain.ChangeOperation{makeOp(devA, 1, domain.NewID(), "X", time.Now().UTC())},
	}, 1000)
	typed := domain.AsError(err)
	if typed == nil || typed.Code != domain.CodeForbidden {
		t.Fatalf("expected forbidden, got %v", err)
	}
}

func TestUnregisteredDeviceRequiresRegistration(t *testing.T) {
	st := openStore(t)
	now := time.Now().UTC()
	op := makeOp(devA, 1, domain.NewID(), "X", now)
	_, err := st.AppendBatch(context.Background(), domain.PushRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devA,
		Operations:    []domain.ChangeOperation{op},
	}, 1000)
	if typed := domain.AsError(err); typed == nil || typed.Code != domain.CodeForbidden {
		t.Fatalf("expected forbidden, got %v", err)
	}

	resp, err := st.AppendBatch(context.Background(), domain.PushRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devA,
		Operations:    []domain.ChangeOperation{op},
		Device: &domain.Device{
			DeviceID: devA, DisplayName: "Mac", Platform: domain.PlatformMacOS,
		},
	}, 1000)
	if err != nil {
		t.Fatal(err)
	}
	if len(resp.Accepted) != 1 {
		t.Fatalf("accepted = %d", len(resp.Accepted))
	}
}

func TestPullExcludesOwnOperationsByDefault(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Mac")
	now := time.Now().UTC()
	push(t, st, devA, []domain.ChangeOperation{makeOp(devA, 1, domain.NewID(), "Mine", now)})

	resp, err := st.Pull(context.Background(), domain.PullRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devA,
		Cursor:        domain.SyncCursor{},
	}, 5000)
	if err != nil {
		t.Fatal(err)
	}
	if len(resp.Operations) != 0 {
		t.Fatalf("own operations must be excluded, got %d", len(resp.Operations))
	}

	resp, err = st.Pull(context.Background(), domain.PullRequest{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      devA,
		Cursor:        domain.SyncCursor{},
		IncludeOwn:    true,
	}, 5000)
	if err != nil {
		t.Fatal(err)
	}
	if len(resp.Operations) != 1 {
		t.Fatalf("includeOwn returned %d operations", len(resp.Operations))
	}
}

func TestTokensAreStoredAsHashes(t *testing.T) {
	st := openStore(t)
	plaintext, hash, err := st.CreateToken(context.Background(), "mac")
	if err != nil {
		t.Fatal(err)
	}
	if plaintext == hash || len(hash) != 64 {
		t.Fatalf("unexpected token material")
	}
	active, err := st.ActiveTokens(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(active) != 1 || active[0] != hash {
		t.Fatalf("active tokens = %v", active)
	}
	if store.TokenHashOf(plaintext) != hash {
		t.Fatal("hash function is not stable")
	}
	if err := st.RevokeToken(context.Background(), hash); err != nil {
		t.Fatal(err)
	}
	active, err = st.ActiveTokens(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if len(active) != 0 {
		t.Fatalf("revoked token still active: %v", active)
	}
	if err := st.RevokeToken(context.Background(), hash); err == nil {
		t.Fatal("revoking twice must fail")
	}
}

func TestStatusReportsCounts(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "Mac")
	now := time.Now().UTC()
	deleteOp := domain.ChangeOperation{
		OpID: domain.NewID(), DeviceID: devA, Sequence: 2,
		EntityType: domain.EntityGame, EntityID: domain.NewID(),
		Operation: domain.OpDelete, CreatedAt: now, SchemaVersion: domain.SchemaVersion,
	}
	push(t, st, devA, []domain.ChangeOperation{
		makeOp(devA, 1, domain.NewID(), "X", now),
		deleteOp,
	})
	status, err := st.Status(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	if status.OperationCount != 2 || status.TombstoneCount != 1 {
		t.Fatalf("status = %+v", status)
	}
	if len(status.Devices) != 1 || status.Devices[0].DeviceID != devA {
		t.Fatalf("devices = %+v", status.Devices)
	}
	if status.Cursor[devA] != 2 {
		t.Fatalf("status cursor = %v", status.Cursor)
	}
}

func TestFixtureScenarioIsAcceptedByServer(t *testing.T) {
	st := openStore(t)
	registerDevice(t, st, devA, "A")
	registerDevice(t, st, devB, "B")

	_, file, _, _ := runtime.Caller(0)
	path := filepath.Join(filepath.Dir(file), "..", "..", "..", "..", "tests", "fixtures", "sync", "two-device-offline-sessions.json")
	var sc struct {
		Operations []domain.ChangeOperation `json:"operations"`
	}
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatalf("read fixture: %v", err)
	}
	if err := json.Unmarshal(data, &sc); err != nil {
		t.Fatal(err)
	}
	byDevice := map[domain.DeviceID][]domain.ChangeOperation{}
	for _, op := range sc.Operations {
		byDevice[op.DeviceID] = append(byDevice[op.DeviceID], op)
	}
	for device, ops := range byDevice {
		resp := push(t, st, device, ops)
		if len(resp.Accepted) != len(ops) {
			t.Fatalf("device %s accepted %d/%d: %+v", device, len(resp.Accepted), len(ops), resp.Rejected)
		}
	}
	pulled, err := st.Pull(context.Background(), domain.PullRequest{
		SchemaVersion: domain.SchemaVersion, DeviceID: "33333333-3333-4333-8333-333333333333",
	}, 5000)
	if err != nil {
		t.Fatal(err)
	}
	if len(pulled.Operations) != 3 {
		t.Fatalf("pulled %d operations, want 3", len(pulled.Operations))
	}
}

func jsonEqual(t *testing.T, raw json.RawMessage, want string) bool {
	t.Helper()
	equal, err := domain.JSONEqual(raw, json.RawMessage(want))
	if err != nil {
		t.Fatalf("compare json: %v", err)
	}
	return equal
}
