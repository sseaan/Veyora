package domain_test

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"testing"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
)

type expectation struct {
	Games *struct {
		Total *int `json:"total"`
		Live  *int `json:"live"`
	} `json:"games"`
	Sessions *struct {
		Total *int `json:"total"`
		Live  *int `json:"live"`
	} `json:"sessions"`
	ConflictCount *int `json:"conflictCount"`
	Duplicates    *int `json:"duplicates"`
	Conflicts     []struct {
		EntityID    string          `json:"entityId"`
		Field       string          `json:"field"`
		LosingValue json.RawMessage `json:"losingValue"`
	} `json:"conflicts"`
	Fields map[string]struct {
		Title           *string  `json:"title"`
		Rating          *float64 `json:"rating"`
		Deleted         *bool    `json:"deleted"`
		DurationSeconds *int64   `json:"durationSeconds"`
	} `json:"fields"`
	Cursor map[string]uint64 `json:"cursor"`
}

type scenario struct {
	Name           string                   `json:"name"`
	Description    string                   `json:"description"`
	SchemaVersion  int                      `json:"schemaVersion"`
	Devices        map[string]string        `json:"devices"`
	Operations     []domain.ChangeOperation `json:"operations"`
	DeliveryOrders [][]int                  `json:"deliveryOrders"`
	Expected       expectation              `json:"expected"`
}

func TestMergeScenarios(t *testing.T) {
	root := filepath.Join(fixturesRoot(t), "sync")
	entries, err := os.ReadDir(root)
	if err != nil {
		t.Fatalf("read fixtures: %v", err)
	}
	if len(entries) == 0 {
		t.Fatal("no sync fixtures found")
	}
	for _, entry := range entries {
		if entry.IsDir() || filepath.Ext(entry.Name()) != ".json" {
			continue
		}
		t.Run(entry.Name(), func(t *testing.T) {
			data, err := os.ReadFile(filepath.Join(root, entry.Name()))
			if err != nil {
				t.Fatal(err)
			}
			var sc scenario
			if err := json.Unmarshal(data, &sc); err != nil {
				t.Fatalf("parse fixture: %v", err)
			}
			orders := sc.DeliveryOrders
			if len(orders) == 0 {
				order := make([]int, len(sc.Operations))
				for i := range order {
					order[i] = i
				}
				orders = [][]int{order}
			}
			var signatures []string
			for i, order := range orders {
				sig, err := runScenario(sc, order)
				if err != nil {
					t.Fatalf("delivery order %d: %v", i, err)
				}
				signatures = append(signatures, sig)
			}
			for i := 1; i < len(signatures); i++ {
				if signatures[i] != signatures[0] {
					t.Fatalf("delivery order %d produced a different state:\n%s\n---\n%s", i, signatures[0], signatures[i])
				}
			}
		})
	}
}

func runScenario(sc scenario, order []int) (string, error) {
	m := domain.NewMaterializer(domain.DeviceID(sc.Devices["A"]))
	duplicates := 0
	for _, index := range order {
		if index < 0 || index >= len(sc.Operations) {
			return "", fmt.Errorf("delivery order index out of range: %d", index)
		}
		out, err := m.Apply(sc.Operations[index])
		if err != nil {
			return "", fmt.Errorf("apply op %d: %w", index, err)
		}
		if out.Duplicate {
			duplicates++
		}
	}
	exp := sc.Expected
	if exp.Duplicates != nil && *exp.Duplicates != duplicates {
		return "", fmt.Errorf("duplicates = %d, want %d", duplicates, *exp.Duplicates)
	}

	counts := map[domain.EntityType]*struct{ total, live int }{
		domain.EntityGame:    {},
		domain.EntitySession: {},
	}
	for _, t := range []domain.EntityType{domain.EntityGame, domain.EntitySession} {
		for _, rec := range m.Entities(t) {
			counts[t].total++
			if !rec.IsDeleted() {
				counts[t].live++
			}
		}
	}
	if exp.Games != nil {
		if exp.Games.Total != nil && counts[domain.EntityGame].total != *exp.Games.Total {
			return "", fmt.Errorf("games total = %d, want %d", counts[domain.EntityGame].total, *exp.Games.Total)
		}
		if exp.Games.Live != nil && counts[domain.EntityGame].live != *exp.Games.Live {
			return "", fmt.Errorf("games live = %d, want %d", counts[domain.EntityGame].live, *exp.Games.Live)
		}
	}
	if exp.Sessions != nil {
		if exp.Sessions.Total != nil && counts[domain.EntitySession].total != *exp.Sessions.Total {
			return "", fmt.Errorf("sessions total = %d, want %d", counts[domain.EntitySession].total, *exp.Sessions.Total)
		}
		if exp.Sessions.Live != nil && counts[domain.EntitySession].live != *exp.Sessions.Live {
			return "", fmt.Errorf("sessions live = %d, want %d", counts[domain.EntitySession].live, *exp.Sessions.Live)
		}
	}

	conflicts := m.Conflicts()
	if exp.ConflictCount != nil && len(conflicts) != *exp.ConflictCount {
		return "", fmt.Errorf("conflicts = %d, want %d", len(conflicts), *exp.ConflictCount)
	}
	for _, want := range exp.Conflicts {
		found := false
		for _, got := range conflicts {
			if got.EntityID != want.EntityID || got.Field != want.Field {
				continue
			}
			losing := got.LocalValue
			if got.Winner == "local" {
				losing = got.RemoteValue
			}
			equal, err := domain.JSONEqual(losing, want.LosingValue)
			if err != nil {
				return "", err
			}
			if equal {
				found = true
				break
			}
		}
		if !found {
			return "", fmt.Errorf("missing conflict for %s.%s with losing value %s", want.EntityID, want.Field, want.LosingValue)
		}
		for _, got := range conflicts {
			if got.EntityID == want.EntityID && got.Field == want.Field && got.Resolution != domain.ResolutionUnresolved {
				return "", fmt.Errorf("conflict should start unresolved")
			}
		}
	}

	for entityID, fields := range exp.Fields {
		rec := m.Game(entityID)
		if rec == nil {
			rec = m.Session(entityID)
		}
		if rec == nil {
			return "", fmt.Errorf("entity %s not found", entityID)
		}
		if rec.Type == domain.EntityGame {
			game, err := rec.Game()
			if err != nil {
				return "", fmt.Errorf("decode game %s: %w", entityID, err)
			}
			if fields.Title != nil && game.Title != *fields.Title {
				return "", fmt.Errorf("game %s title = %q, want %q", entityID, game.Title, *fields.Title)
			}
			if fields.Rating != nil && (game.Rating == nil || *game.Rating != *fields.Rating) {
				return "", fmt.Errorf("game %s rating = %v, want %v", entityID, game.Rating, *fields.Rating)
			}
			if fields.Deleted != nil && game.IsDeleted() != *fields.Deleted {
				return "", fmt.Errorf("game %s deleted = %v, want %v", entityID, game.IsDeleted(), *fields.Deleted)
			}
		} else {
			session, err := rec.PlaySession()
			if err != nil {
				return "", fmt.Errorf("decode session %s: %w", entityID, err)
			}
			if fields.DurationSeconds != nil && session.DurationSeconds != *fields.DurationSeconds {
				return "", fmt.Errorf("session %s duration = %d, want %d", entityID, session.DurationSeconds, *fields.DurationSeconds)
			}
			if fields.Deleted != nil && session.IsDeleted() != *fields.Deleted {
				return "", fmt.Errorf("session %s deleted = %v, want %v", entityID, session.IsDeleted(), *fields.Deleted)
			}
		}
	}

	for device, want := range exp.Cursor {
		if got := m.Cursor()[domain.DeviceID(device)]; got != want {
			return "", fmt.Errorf("cursor[%s] = %d, want %d", device, got, want)
		}
	}

	return stateSignature(m), nil
}

// stateSignature is an order-independent digest of the merged records. Field
// versions and timestamps are included, so a merge that reaches the same values
// by accident still fails when the stamps differ.
func stateSignature(m *domain.Materializer) string {
	type record struct {
		Type      domain.EntityType          `json:"entityType"`
		ID        string                     `json:"id"`
		Fields    map[string]json.RawMessage `json:"fields"`
		Versions  domain.FieldVersions       `json:"fieldVersions"`
		CreatedAt string                     `json:"createdAt"`
		UpdatedAt string                     `json:"updatedAt"`
	}
	var records []record
	for _, t := range []domain.EntityType{domain.EntityGame, domain.EntitySession} {
		for _, rec := range m.Entities(t) {
			records = append(records, record{
				Type: rec.Type, ID: rec.ID, Fields: rec.Fields, Versions: rec.Versions,
				CreatedAt: rec.CreatedAt.UTC().Format("2006-01-02T15:04:05Z"),
				UpdatedAt: rec.UpdatedAt.UTC().Format("2006-01-02T15:04:05Z"),
			})
		}
	}
	sort.Slice(records, func(i, j int) bool {
		if records[i].Type != records[j].Type {
			return records[i].Type < records[j].Type
		}
		return records[i].ID < records[j].ID
	})
	b, err := json.Marshal(records)
	if err != nil {
		panic(err)
	}
	return string(b)
}

func TestBatchValidationRejectsDuplicateOpIDs(t *testing.T) {
	data, err := os.ReadFile(filepath.Join(fixturesRoot(t), "sync", "duplicate-op-id.json"))
	if err != nil {
		t.Fatal(err)
	}
	var sc scenario
	if err := json.Unmarshal(data, &sc); err != nil {
		t.Fatal(err)
	}
	batch := domain.ChangeBatch{
		SchemaVersion: domain.SchemaVersion,
		DeviceID:      sc.Operations[0].DeviceID,
		Operations:    sc.Operations,
	}
	if err := batch.Validate(0); err == nil {
		t.Fatal("expected duplicate opId inside a batch to be rejected")
	}
}

func TestOperationValidation(t *testing.T) {
	device := testDevice
	valid := domain.ChangeOperation{
		OpID:          "a0000002-0000-4000-8000-000000000002",
		DeviceID:      device,
		Sequence:      2,
		EntityType:    domain.EntityGame,
		EntityID:      "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
		Operation:     domain.OpUpdate,
		Payload:       map[string]json.RawMessage{"title": json.RawMessage(`"Hades"`)},
		FieldVersions: domain.FieldVersions{"title": {DeviceID: device, Counter: 2}},
		CreatedAt:     timeNow(),
		SchemaVersion: domain.SchemaVersion,
	}
	if err := valid.Validate(); err != nil {
		t.Fatalf("valid op rejected: %v", err)
	}

	mutations := []struct {
		name   string
		mutate func(*domain.ChangeOperation)
	}{
		{"bad op id", func(op *domain.ChangeOperation) { op.OpID = "x" }},
		{"zero sequence", func(op *domain.ChangeOperation) { op.Sequence = 0 }},
		{"missing version", func(op *domain.ChangeOperation) { delete(op.FieldVersions, "title") }},
		{"foreign version author", func(op *domain.ChangeOperation) {
			op.FieldVersions["title"] = domain.VersionStamp{DeviceID: "22222222-2222-4222-8222-222222222222", Counter: 2}
		}},
		{"counter beyond sequence", func(op *domain.ChangeOperation) {
			op.FieldVersions["title"] = domain.VersionStamp{DeviceID: device, Counter: 3}
		}},
		{"future schema", func(op *domain.ChangeOperation) { op.SchemaVersion = 2 }},
		{"delete with payload", func(op *domain.ChangeOperation) { op.Operation = domain.OpDelete }},
	}
	for _, m := range mutations {
		op := valid
		op.Payload = map[string]json.RawMessage{"title": json.RawMessage(`"Hades"`)}
		op.FieldVersions = domain.FieldVersions{"title": {DeviceID: device, Counter: 2}}
		m.mutate(&op)
		if err := op.Validate(); err == nil {
			t.Errorf("%s: expected error", m.name)
		}
	}
}

func TestUnknownFieldsArePreserved(t *testing.T) {
	device := testDevice
	m := domain.NewMaterializer(device)
	op := domain.ChangeOperation{
		OpID:          "a0000001-0000-4000-8000-000000000009",
		DeviceID:      device,
		Sequence:      1,
		EntityType:    domain.EntityGame,
		EntityID:      "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
		Operation:     domain.OpCreate,
		Payload:       map[string]json.RawMessage{"title": json.RawMessage(`"Hades"`), "source": json.RawMessage(`"local"`), "status": json.RawMessage(`"backlog"`), "platformNames": json.RawMessage(`["Steam"]`)},
		FieldVersions: domain.FieldVersions{"title": {DeviceID: device, Counter: 1}, "source": {DeviceID: device, Counter: 1}, "status": {DeviceID: device, Counter: 1}, "platformNames": {DeviceID: device, Counter: 1}},
		CreatedAt:     timeNow(),
		SchemaVersion: domain.SchemaVersion,
	}
	if err := op.Validate(); err != nil {
		t.Fatalf("valid op rejected: %v", err)
	}
	if _, err := m.Apply(op); err != nil {
		t.Fatal(err)
	}
	update := domain.ChangeOperation{
		OpID:          "a0000002-0000-4000-8000-000000000010",
		DeviceID:      device,
		Sequence:      2,
		EntityType:    domain.EntityGame,
		EntityID:      op.EntityID,
		Operation:     domain.OpUpdate,
		Payload:       map[string]json.RawMessage{"futureFlag": json.RawMessage(`true`)},
		FieldVersions: domain.FieldVersions{"futureFlag": {DeviceID: device, Counter: 2}},
		CreatedAt:     timeNow(),
		SchemaVersion: domain.SchemaVersion,
	}
	if err := update.Validate(); err != nil {
		t.Fatalf("unknown field must be accepted: %v", err)
	}
	out, err := m.Apply(update)
	if err != nil {
		t.Fatal(err)
	}
	if len(out.Conflicts) != 0 {
		t.Fatalf("unexpected conflicts: %+v", out.Conflicts)
	}
	rec := m.Game(op.EntityID)
	if rec == nil || string(rec.Fields["futureFlag"]) != "true" {
		t.Fatalf("unknown field was not preserved: %+v", rec)
	}
}

func TestPayloadValidationRejectsBadValues(t *testing.T) {
	cases := []struct {
		name string
		t    domain.EntityType
		raw  string
	}{
		{"blank title", domain.EntityGame, `{"title":"   "}`},
		{"bad status", domain.EntityGame, `{"status":"finished"}`},
		{"rating step", domain.EntityGame, `{"rating":7.3}`},
		{"negative playtime", domain.EntityGame, `{"importedPlaytimeSeconds":-1}`},
		{"bad date", domain.EntityGame, `{"startedAt":"2026-02-30"}`},
		{"session zero duration", domain.EntitySession, `{"durationSeconds":0}`},
		{"session bad date", domain.EntitySession, `{"playedOn":"yesterday"}`},
	}
	for _, c := range cases {
		var payload map[string]json.RawMessage
		if err := json.Unmarshal([]byte(c.raw), &payload); err != nil {
			t.Fatal(err)
		}
		if err := domain.ValidatePayload(c.t, payload); err == nil {
			t.Errorf("%s: expected validation error", c.name)
		}
	}
}

func timeNow() time.Time {
	return time.Date(2026, 2, 1, 9, 0, 0, 0, time.UTC)
}
