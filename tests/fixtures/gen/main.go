//go:build ignore

// Command gen writes the cross-platform fixtures in /tests/fixtures.
//
// The fixtures are checked in and consumed as plain data by the Go, Swift and
// ArkTS test suites, so both clients are verified against the same bytes. Run:
//
//	go run tests/fixtures/gen/main.go
package main

import (
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/internal/steam"
	"github.com/sseaan/Veyora/internal/syncfile"
)

const (
	devA = domain.DeviceID("11111111-1111-4111-8111-111111111111")
	devB = domain.DeviceID("22222222-2222-4222-8222-222222222222")
)

var (
	gameA = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
	gameB = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
	sess1 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
	sess2 = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
	sess3 = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
	sess4 = "99999999-9999-4999-8999-999999999999"
)

func ts(minute int) string {
	base := time.Date(2026, 2, 1, 9, 0, 0, 0, time.UTC)
	return base.Add(time.Duration(minute) * time.Minute).Format(time.RFC3339)
}

func stamp(device domain.DeviceID, counter uint64) domain.VersionStamp {
	return domain.VersionStamp{DeviceID: device, Counter: counter}
}

func raw(v any) json.RawMessage {
	b, err := json.Marshal(v)
	if err != nil {
		panic(err)
	}
	return b
}

type opSpec struct {
	device    domain.DeviceID
	sequence  uint64
	opID      string
	entity    domain.EntityType
	entityID  string
	operation domain.Operation
	payload   map[string]any
	minute    int
}

func makeOp(o opSpec) domain.ChangeOperation {
	fieldVersions := domain.FieldVersions{}
	payload := map[string]json.RawMessage{}
	for field, value := range o.payload {
		payload[field] = raw(value)
		fieldVersions[field] = stamp(o.device, o.sequence)
	}
	op := domain.ChangeOperation{
		OpID:          o.opID,
		DeviceID:      o.device,
		Sequence:      o.sequence,
		EntityType:    o.entity,
		EntityID:      o.entityID,
		Operation:     o.operation,
		Payload:       payload,
		FieldVersions: fieldVersions,
		CreatedAt:     mustTime(ts(o.minute)),
		SchemaVersion: domain.SchemaVersion,
	}
	if err := op.Validate(); err != nil {
		panic(fmt.Sprintf("invalid generated op %s: %v", o.opID, err))
	}
	return op
}

func mustTime(s string) time.Time {
	t, err := time.Parse(time.RFC3339, s)
	if err != nil {
		panic(err)
	}
	return t
}

// Scenario is the fixture shape shared by all three test suites.
type Scenario struct {
	Name          string                   `json:"name"`
	Description   string                   `json:"description"`
	SchemaVersion int                      `json:"schemaVersion"`
	Devices       map[string]string        `json:"devices"`
	Operations    []domain.ChangeOperation `json:"operations"`
	// DeliveryOrders lists alternative operation index orders that must all
	// converge to the same state. The empty list means document order.
	DeliveryOrders [][]int        `json:"deliveryOrders,omitempty"`
	Expected       map[string]any `json:"expected"`
}

type gameDoc struct {
	Games    []*domain.Game        `json:"games"`
	Sessions []*domain.PlaySession `json:"sessions"`
}

func main() {
	root := "tests/fixtures"
	must(os.MkdirAll(filepath.Join(root, "domain"), 0o755))
	must(os.MkdirAll(filepath.Join(root, "sync"), 0o755))
	must(os.MkdirAll(filepath.Join(root, "stats"), 0o755))
	must(os.MkdirAll(filepath.Join(root, "file-sync"), 0o755))
	must(os.MkdirAll(filepath.Join(root, "steam"), 0o755))

	writeJSON(filepath.Join(root, "domain", "game.steam.imported.json"), steamGame())
	writeJSON(filepath.Join(root, "domain", "game.local.completed.json"), localCompletedGame())
	writeJSON(filepath.Join(root, "domain", "play-session.basic.json"), basicSession())
	writeJSON(filepath.Join(root, "domain", "play-session.timed.json"), timedSession())

	for _, sc := range scenarios() {
		writeJSON(filepath.Join(root, "sync", sc.Name+".json"), sc)
	}

	ds := statsDataset()
	writeJSON(filepath.Join(root, "stats", "dataset.json"), ds)
	writeJSON(filepath.Join(root, "stats", "expected.json"), statsExpected())

	writeFileSyncFixtures(root)
	writeSteamFixtures(root)

	fmt.Println("fixtures written to", root)
}

func writeJSON(path string, v any) {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		panic(err)
	}
	b = append(b, '\n')
	must(os.WriteFile(path, b, 0o644))
	fmt.Println("wrote", path)
}

func must(err error) {
	if err != nil {
		panic(err)
	}
}

func steamGame() *domain.Game {
	sourceID := "1145360"
	cover := "https://media.steampowered.com/steamcommunity/public/images/apps/1145360/abc.jpg"
	rating := 9.5
	year := 2020
	started := domain.MustParseDate("2026-01-05")
	completed := domain.MustParseDate("2026-01-20")
	g := &domain.Game{
		ID:                      gameA,
		Source:                  domain.SourceSteam,
		SourceGameID:            &sourceID,
		Title:                   "Hades",
		NormalizedTitle:         "hades",
		CoverURL:                &cover,
		PlatformNames:           []string{"Steam"},
		Status:                  domain.StatusCompleted,
		Rating:                  &rating,
		Tags:                    []string{"roguelike", "action"},
		Genres:                  []string{"Action", "Roguelike"},
		ReleaseYear:             &year,
		StartedAt:               &started,
		CompletedAt:             &completed,
		ImportedPlaytimeSeconds: 3600,
		CreatedAt:               mustTime(ts(0)),
		UpdatedAt:               mustTime(ts(45)),
		FieldVersions: domain.FieldVersions{
			"title":                   stamp(devA, 1),
			"status":                  stamp(devA, 2),
			"rating":                  stamp(devA, 3),
			"startedAt":               stamp(devA, 4),
			"completedAt":             stamp(devA, 5),
			"importedPlaytimeSeconds": stamp(devA, 6),
		},
	}
	if err := g.Validate(); err != nil {
		panic(err)
	}
	return g
}

func localCompletedGame() *domain.Game {
	year := 2019
	started := domain.MustParseDate("2026-02-01")
	completed := domain.MustParseDate("2026-02-10")
	g := &domain.Game{
		ID:              gameB,
		Source:          domain.SourceLocal,
		SourceGameID:    nil,
		Title:           "Outer Wilds",
		NormalizedTitle: "outer wilds",
		CoverURL:        nil,
		PlatformNames:   []string{"Steam"},
		Status:          domain.StatusCompleted,
		Rating:          nil,
		Tags:            []string{"adventure"},
		Genres:          []string{"Adventure"},
		ReleaseYear:     &year,
		StartedAt:       &started,
		CompletedAt:     &completed,
		CreatedAt:       mustTime(ts(10)),
		UpdatedAt:       mustTime(ts(10)),
		FieldVersions: domain.FieldVersions{
			"title":       stamp(devB, 1),
			"status":      stamp(devB, 2),
			"completedAt": stamp(devB, 3),
		},
	}
	if err := g.Validate(); err != nil {
		panic(err)
	}
	return g
}

func basicSession() *domain.PlaySession {
	note := "第一次通关"
	s := &domain.PlaySession{
		ID:              sess1,
		GameID:          gameA,
		PlayedOn:        domain.MustParseDate("2026-01-05"),
		DurationSeconds: 3600,
		Note:            &note,
		CreatedAt:       mustTime(ts(0)),
		UpdatedAt:       mustTime(ts(0)),
		FieldVersions: domain.FieldVersions{
			"playedOn":        stamp(devA, 1),
			"durationSeconds": stamp(devA, 1),
			"note":            stamp(devA, 1),
		},
	}
	if err := s.Validate(); err != nil {
		panic(err)
	}
	return s
}

func timedSession() *domain.PlaySession {
	started := mustTime("2026-01-06T19:00:00Z")
	ended := mustTime("2026-01-06T19:30:00Z")
	platform := "Steam"
	s := &domain.PlaySession{
		ID:              sess2,
		GameID:          gameA,
		PlayedOn:        domain.MustParseDate("2026-01-06"),
		StartedAt:       &started,
		EndedAt:         &ended,
		DurationSeconds: 1800,
		PlatformName:    &platform,
		CreatedAt:       mustTime(ts(5)),
		UpdatedAt:       mustTime(ts(35)),
		FieldVersions: domain.FieldVersions{
			"playedOn":        stamp(devA, 1),
			"startedAt":       stamp(devA, 1),
			"endedAt":         stamp(devA, 2),
			"durationSeconds": stamp(devA, 2),
			"platformName":    stamp(devA, 2),
		},
	}
	if err := s.Validate(); err != nil {
		panic(err)
	}
	return s
}

func scenarios() []Scenario {
	gameCreate := map[string]any{
		"source":                  "local",
		"sourceGameId":            nil,
		"title":                   "Hades",
		"coverURL":                nil,
		"platformNames":           []string{"Steam"},
		"status":                  "playing",
		"rating":                  nil,
		"tags":                    []string{"roguelike"},
		"genres":                  []string{"Action"},
		"releaseYear":             2020,
		"startedAt":               nil,
		"completedAt":             nil,
		"importedPlaytimeSeconds": 0,
	}
	session := func(id string, gameID string, date string, seconds int) map[string]any {
		return map[string]any{
			"gameId":          gameID,
			"playedOn":        date,
			"startedAt":       nil,
			"endedAt":         nil,
			"durationSeconds": seconds,
			"platformName":    nil,
			"note":            nil,
		}
	}

	list := []Scenario{
		{
			Name:           "two-device-offline-sessions",
			Description:    "两台设备离线各新增一条会话，联网后两条都保留",
			SchemaVersion:  domain.SchemaVersion,
			Devices:        map[string]string{"A": string(devA), "B": string(devB)},
			DeliveryOrders: [][]int{{0, 1, 2}, {0, 2, 1}},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a0000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devA, sequence: 2, opID: "a0000002-0000-4000-8000-000000000002", entity: domain.EntitySession, entityID: sess1, operation: domain.OpCreate, payload: session(sess1, gameA, "2026-02-01", 1800), minute: 5}),
				makeOp(opSpec{device: devB, sequence: 1, opID: "b0000001-0000-4000-8000-000000000001", entity: domain.EntitySession, entityID: sess2, operation: domain.OpCreate, payload: session(sess2, gameA, "2026-02-02", 2400), minute: 10}),
			},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 1},
				"sessions":      map[string]any{"total": 2, "live": 2},
				"conflictCount": 0,
				"cursor":        map[string]any{string(devA): 2, string(devB): 1},
			},
		},
		{
			Name:          "concurrent-same-field",
			Description:   "两台设备在同一逻辑时刻修改同一字段：deviceId 字典序大者胜出，落败值进入冲突记录",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA), "B": string(devB)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a1000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devA, sequence: 2, opID: "a1000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpUpdate, payload: map[string]any{"title": "Hades (A)"}, minute: 20}),
				makeOp(opSpec{device: devB, sequence: 2, opID: "b1000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpUpdate, payload: map[string]any{"title": "Hades (B)"}, minute: 25}),
			},
			DeliveryOrders: [][]int{{0, 1, 2}, {0, 2, 1}},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 1},
				"conflictCount": 1,
				"conflicts": []map[string]any{
					{"entityId": gameA, "field": "title", "losingValue": "Hades (A)"},
				},
				"fields": map[string]any{
					gameA: map[string]any{"title": "Hades (B)"},
				},
			},
		},
		{
			Name:          "concurrent-different-fields",
			Description:   "两台设备并发修改不同字段：两处都生效，不产生冲突",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA), "B": string(devB)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a2000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devA, sequence: 2, opID: "a2000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpUpdate, payload: map[string]any{"title": "Hades (A)"}, minute: 20}),
				makeOp(opSpec{device: devB, sequence: 2, opID: "b2000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpUpdate, payload: map[string]any{"rating": 8.5}, minute: 25}),
			},
			DeliveryOrders: [][]int{{0, 1, 2}, {0, 2, 1}},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 1},
				"conflictCount": 0,
				"fields": map[string]any{
					gameA: map[string]any{"title": "Hades (A)", "rating": 8.5},
				},
			},
		},
		{
			Name:          "delete-not-resurrected",
			Description:   "删除后旧设备的字段更新不得复活记录，墓碑保留",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA), "B": string(devB)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a3000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devB, sequence: 2, opID: "b3000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpUpdate, payload: map[string]any{"title": "Hades (B)"}, minute: 30}),
				makeOp(opSpec{device: devA, sequence: 2, opID: "a3000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpDelete, minute: 40}),
			},
			DeliveryOrders: [][]int{{0, 1, 2}, {0, 2, 1}},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 0},
				"conflictCount": 0,
				"fields": map[string]any{
					gameA: map[string]any{"title": "Hades (B)", "deleted": true},
				},
			},
		},
		{
			Name:          "duplicate-op-id",
			Description:   "同一 opId 重复投递不产生第二条记录",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a4000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devA, sequence: 1, opID: "a4000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
			},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 1},
				"duplicates":    1,
				"conflictCount": 0,
			},
		},
		{
			Name:          "restore-after-delete",
			Description:   "删除后以更新的版本恢复：deletedAt 置空，记录重新可见",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a5000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devA, sequence: 2, opID: "a5000002-0000-4000-8000-000000000002", entity: domain.EntityGame, entityID: gameA, operation: domain.OpDelete, minute: 10}),
				makeOp(opSpec{device: devA, sequence: 3, opID: "a5000003-0000-4000-8000-000000000003", entity: domain.EntityGame, entityID: gameA, operation: domain.OpUpdate, payload: map[string]any{"deletedAt": nil}, minute: 20}),
			},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 1},
				"conflictCount": 0,
				"fields": map[string]any{
					gameA: map[string]any{"deleted": false},
				},
			},
		},
		{
			Name:          "delete-before-create",
			Description:   "先收到删除、后收到创建：墓碑仍然生效，不会因创建复活",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA), "B": string(devB)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devB, sequence: 1, opID: "b6000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpDelete, minute: 10}),
				makeOp(opSpec{device: devA, sequence: 1, opID: "a6000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
			},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 0},
				"conflictCount": 0,
				"fields": map[string]any{
					gameA: map[string]any{"deleted": true, "title": "Hades"},
				},
			},
		},
		{
			Name:          "session-edit-and-delete",
			Description:   "会话时长修改与删除同步：修改字段生效，删除用墓碑",
			SchemaVersion: domain.SchemaVersion,
			Devices:       map[string]string{"A": string(devA), "B": string(devB)},
			Operations: []domain.ChangeOperation{
				makeOp(opSpec{device: devA, sequence: 1, opID: "a7000001-0000-4000-8000-000000000001", entity: domain.EntityGame, entityID: gameA, operation: domain.OpCreate, payload: gameCreate, minute: 0}),
				makeOp(opSpec{device: devA, sequence: 2, opID: "a7000002-0000-4000-8000-000000000002", entity: domain.EntitySession, entityID: sess1, operation: domain.OpCreate, payload: session(sess1, gameA, "2026-02-01", 1800), minute: 5}),
				makeOp(opSpec{device: devB, sequence: 3, opID: "b7000002-0000-4000-8000-000000000002", entity: domain.EntitySession, entityID: sess1, operation: domain.OpUpdate, payload: map[string]any{"durationSeconds": 2700}, minute: 15}),
				makeOp(opSpec{device: devA, sequence: 3, opID: "a7000003-0000-4000-8000-000000000003", entity: domain.EntitySession, entityID: sess2, operation: domain.OpCreate, payload: session(sess2, gameA, "2026-02-02", 600), minute: 20}),
				makeOp(opSpec{device: devA, sequence: 4, opID: "a7000004-0000-4000-8000-000000000004", entity: domain.EntitySession, entityID: sess2, operation: domain.OpDelete, minute: 25}),
			},
			DeliveryOrders: [][]int{{0, 1, 2, 3, 4}, {0, 1, 3, 4, 2}},
			Expected: map[string]any{
				"games":         map[string]any{"total": 1, "live": 1},
				"sessions":      map[string]any{"total": 2, "live": 1},
				"conflictCount": 0,
				"fields": map[string]any{
					sess1: map[string]any{"durationSeconds": 2700},
					sess2: map[string]any{"deleted": true},
				},
			},
		},
	}
	return list
}

func statsDataset() gameDoc {
	year2018, year2019, year2020, year2022 := 2018, 2019, 2020, 2022
	started1 := domain.MustParseDate("2026-01-05")
	completed1 := domain.MustParseDate("2026-01-20")
	started5 := domain.MustParseDate("2026-02-01")
	completed5 := domain.MustParseDate("2026-02-10")
	rating := 9.5
	steamID1, steamID3 := "1145360", "1245620"

	games := []*domain.Game{
		{
			ID: gameA, Source: domain.SourceSteam, SourceGameID: &steamID1,
			Title: "Hades", NormalizedTitle: "hades", PlatformNames: []string{"Steam"},
			Status: domain.StatusCompleted, Rating: &rating,
			Tags: []string{"roguelike"}, Genres: []string{"Action"},
			ReleaseYear: &year2020, StartedAt: &started1, CompletedAt: &completed1,
			ImportedPlaytimeSeconds: 3600,
			CreatedAt:               mustTime("2026-01-01T00:00:00Z"), UpdatedAt: mustTime("2026-01-20T00:00:00Z"),
			FieldVersions: domain.FieldVersions{},
		},
		{
			ID: gameB, Source: domain.SourceLocal, Title: "Celeste", NormalizedTitle: "celeste",
			PlatformNames: []string{"Steam"}, Status: domain.StatusPlaying,
			Tags: []string{"platformer", "indie"}, Genres: []string{"Platformer"},
			ReleaseYear: &year2018,
			CreatedAt:   mustTime("2026-01-10T00:00:00Z"), UpdatedAt: mustTime("2026-01-12T00:00:00Z"),
			FieldVersions: domain.FieldVersions{},
		},
		{
			ID: "88888888-8888-4888-8888-888888888888", Source: domain.SourceSteam, SourceGameID: &steamID3,
			Title: "Elden Ring", NormalizedTitle: "elden ring", PlatformNames: []string{"Steam"},
			Status: domain.StatusBacklog, Tags: []string{"rpg"}, Genres: []string{"RPG"},
			ReleaseYear: &year2022, ImportedPlaytimeSeconds: 7200,
			CreatedAt: mustTime("2026-01-15T00:00:00Z"), UpdatedAt: mustTime("2026-01-15T00:00:00Z"),
			FieldVersions: domain.FieldVersions{},
		},
		{
			ID: "77777777-7777-4777-8777-777777777777", Source: domain.SourceLocal,
			Title: "Deleted Game", NormalizedTitle: "deleted game", PlatformNames: []string{"Steam"},
			Status: domain.StatusDropped, Tags: []string{}, Genres: []string{},
			CreatedAt: mustTime("2026-01-01T00:00:00Z"), UpdatedAt: mustTime("2026-02-01T00:00:00Z"),
			DeletedAt:     ptrTime(mustTime("2026-02-01T00:00:00Z")),
			FieldVersions: domain.FieldVersions{},
		},
		{
			ID: sess4, Source: domain.SourceLocal, Title: "Outer Wilds", NormalizedTitle: "outer wilds",
			PlatformNames: []string{"Steam"}, Status: domain.StatusCompleted,
			Tags: []string{"adventure"}, Genres: []string{"Adventure"},
			ReleaseYear: &year2019, StartedAt: &started5, CompletedAt: &completed5,
			CreatedAt: mustTime("2026-01-20T00:00:00Z"), UpdatedAt: mustTime("2026-02-10T00:00:00Z"),
			FieldVersions: domain.FieldVersions{},
		},
	}
	for _, g := range games {
		g.NormalizedTitle = domain.NormalizeTitle(g.Title)
		if err := g.Validate(); err != nil {
			panic(fmt.Sprintf("stats game %s: %v", g.ID, err))
		}
	}

	newSession := func(id, gameID, playedOn string, seconds int) *domain.PlaySession {
		s := &domain.PlaySession{
			ID: id, GameID: gameID,
			PlayedOn:        domain.MustParseDate(playedOn),
			DurationSeconds: int64(seconds),
			CreatedAt:       mustTime("2026-02-01T09:00:00Z"),
			UpdatedAt:       mustTime("2026-02-01T09:00:00Z"),
			FieldVersions:   domain.FieldVersions{},
		}
		if err := s.Validate(); err != nil {
			panic(fmt.Sprintf("stats session %s: %v", id, err))
		}
		return s
	}

	sessions := []*domain.PlaySession{
		newSession(sess1, gameA, "2026-01-05", 3600),
		newSession(sess2, gameA, "2026-01-06", 1800),
		newSession(sess3, gameA, "2026-01-07", 1800),
		newSession("12121212-1212-4212-8212-121212121212", gameB, "2026-01-11", 2700),
		newSession("13131313-1313-4313-8313-131313131313", gameB, "2026-01-12", 5400),
		newSession("14141414-1414-4414-8414-141414141414", sess4, "2026-02-01", 7200),
		newSession("15151515-1515-4515-8515-151515151515", sess4, "2026-02-02", 3600),
	}
	deleted := newSession("16161616-1616-4616-8616-161616161616", gameA, "2026-01-08", 99999)
	deleted.DeletedAt = ptrTime(mustTime("2026-02-01T10:00:00Z"))
	sessions = append(sessions, deleted)
	orphan := newSession("17171717-1717-4717-8717-171717171717", "00000000-0000-4000-8000-000000000000", "2026-01-09", 100)
	sessions = append(sessions, orphan)

	return gameDoc{Games: games, Sessions: sessions}
}

func statsExpected() map[string]any {
	return map[string]any{
		"today": "2026-02-03",
		"summary": map[string]any{
			"gameCount":             4,
			"sessionCount":          7,
			"deletedSessionCount":   1,
			"orphanSessions":        1,
			"totalLocalSeconds":     26100,
			"totalImportedSeconds":  10800,
			"totalSeconds":          36900,
			"averageSessionSeconds": 3728,
			"longestSessionSeconds": 7200,
			"firstPlayedOn":         "2026-01-05",
			"lastPlayedOn":          "2026-02-02",
			"activeDays":            7,
			"completedCount":        2,
			"completionRate":        0.5,
			"backlogCount":          1,
			"playingCount":          1,
		},
		"trendDay": map[string]any{
			"range": map[string]string{"from": "2026-01-05", "to": "2026-01-07"},
			"points": []map[string]any{
				{"key": "2026-01-05", "seconds": 3600, "sessions": 1, "gameCount": 1},
				{"key": "2026-01-06", "seconds": 1800, "sessions": 1, "gameCount": 1},
				{"key": "2026-01-07", "seconds": 1800, "sessions": 1, "gameCount": 1},
			},
		},
		"trendMonth": map[string]any{
			"range": map[string]string{"from": "2026-01-01", "to": "2026-02-28"},
			"points": []map[string]any{
				{"key": "2026-01", "seconds": 15300, "sessions": 5, "gameCount": 2},
				{"key": "2026-02", "seconds": 10800, "sessions": 2, "gameCount": 1},
			},
		},
		"heatmap": map[string]any{
			"range":        map[string]string{"from": "2026-01-01", "to": "2026-01-14"},
			"start":        "2025-12-29",
			"end":          "2026-01-18",
			"maxSeconds":   5400,
			"totalSeconds": 15300,
			"days": map[string]int{
				"2026-01-05": 3600,
				"2026-01-06": 1800,
				"2026-01-07": 1800,
				"2026-01-11": 2700,
				"2026-01-12": 5400,
			},
		},
		"streaks": map[string]any{
			"current": 2, "currentStart": "2026-02-01",
			"longest": 3, "longestStart": "2026-01-05", "longestEnd": "2026-01-07",
		},
		"ranking": []map[string]any{
			{"gameId": gameA, "totalSeconds": 10800},
			{"gameId": sess4, "totalSeconds": 10800},
			{"gameId": gameB, "totalSeconds": 8100},
			{"gameId": "88888888-8888-4888-8888-888888888888", "totalSeconds": 7200},
		},
		"recentlyPlayed": []string{sess4, gameB, gameA},
		"platformRanking": []map[string]any{
			{"platform": "Steam", "localSeconds": 26100, "importedSeconds": 10800, "totalSeconds": 36900, "sessions": 7, "games": 4},
		},
		"tagGroups": []map[string]any{
			{"key": "adventure", "seconds": 10800, "gameCount": 1},
			{"key": "roguelike", "seconds": 10800, "gameCount": 1},
			{"key": "indie", "seconds": 8100, "gameCount": 1},
			{"key": "platformer", "seconds": 8100, "gameCount": 1},
			{"key": "rpg", "seconds": 7200, "gameCount": 1},
		},
		"genreGroups": []map[string]any{
			{"key": "Action", "seconds": 10800},
			{"key": "Adventure", "seconds": 10800},
			{"key": "Platformer", "seconds": 8100},
			{"key": "RPG", "seconds": 7200},
		},
		"releaseYearGroups": []map[string]any{
			{"key": "2019", "seconds": 10800},
			{"key": "2020", "seconds": 10800},
			{"key": "2018", "seconds": 8100},
			{"key": "2022", "seconds": 7200},
		},
		"statusDistribution": []map[string]any{
			{"status": "backlog", "count": 1},
			{"status": "playing", "count": 1},
			{"status": "completed", "count": 2},
			{"status": "paused", "count": 0},
			{"status": "dropped", "count": 0},
		},
		"periodComparison": map[string]any{
			"current":        map[string]any{"from": "2026-02-01", "to": "2026-02-28", "localSeconds": 10800, "importedSeconds": 0, "totalSeconds": 10800, "sessions": 2, "activeDays": 2, "gamesPlayed": 1, "completed": 1, "added": 0},
			"previous":       map[string]any{"from": "2026-01-01", "to": "2026-01-31", "localSeconds": 15300, "importedSeconds": 10800, "totalSeconds": 26100, "sessions": 5, "activeDays": 5, "gamesPlayed": 2, "completed": 1, "added": 4},
			"secondsDelta":   -15300,
			"sessionsDelta":  -3,
			"secondsChange":  -0.5862068965517241,
			"sessionsChange": -0.6,
		},
		"backlogSeries": map[string]any{
			"range": map[string]string{"from": "2026-01-01", "to": "2026-02-28"},
			"points": []map[string]any{
				{"date": "2026-01-31", "backlog": 1, "completed": 1},
				{"date": "2026-02-28", "backlog": 1, "completed": 2},
			},
		},
		"emptyState": map[string]any{"noGames": false, "noSessions": false, "onlyImported": false, "canShowDateStats": true},
	}
}

func ptrTime(t time.Time) *time.Time { return &t }

// MARK: - sync-v1 file backend fixtures

// fileSyncIterations is deliberately far below the 600000 production default:
// the fixtures exist to prove byte-for-byte parity, not to cost seconds.
const fileSyncIterations = 12000

var devAStr = string(devA)
var devBStr = string(devB)

type envelopeVector struct {
	Name                string `json:"name"`
	Note                string `json:"note"`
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
}

type fileSyncVectors struct {
	Format           string           `json:"format"`
	KDF              string           `json:"kdf"`
	AEAD             string           `json:"aead"`
	Cases            []envelopeVector `json:"cases"`
	ManifestChecksum string           `json:"manifestChecksum"`
	ManifestPath     string           `json:"manifestPath"`
}

func writeFileSyncFixtures(root string) {
	dir := filepath.Join(root, "file-sync")

	manifest := exampleManifest()
	must(manifest.Seal())
	writeJSON(filepath.Join(dir, "manifest.json"), manifest)

	tampered := exampleManifest()
	must(tampered.Seal())
	tampered.Revision++
	writeJSON(filepath.Join(dir, "manifest.tampered.json"), tampered)

	writeJSON(filepath.Join(dir, "snapshot.json"), exampleSnapshot())

	writeJSON(filepath.Join(dir, "vectors.json"), fileSyncVectors{
		Format:           syncfile.Format,
		KDF:              "PBKDF2-HMAC-SHA256",
		AEAD:             "AES-256-GCM",
		ManifestChecksum: manifest.Checksum,
		ManifestPath:     "manifest.v1.enc",
		Cases: []envelopeVector{
			envelopeCase(
				"chunk-object",
				"chunk plaintext with non-ASCII notes and quotes",
				`{"schemaVersion":1,"deviceId":"11111111-1111-4111-8111-111111111111","operations":[{"opId":"0f4b9a52-1c0e-4a6c-9d1f-3a0b0d5b1a11","deviceId":"11111111-1111-4111-8111-111111111111","sequence":1,"entityType":"playSession","entityId":"cccccccc-cccc-4ccc-8ccc-cccccccccccc","operation":"create","payload":{"note":"第一次通关 \"别剧透\" <&> / 世界 🎮","durationSeconds":3600},"fieldVersions":{"note":{"deviceId":"11111111-1111-4111-8111-111111111111","counter":1}},"createdAt":"2026-02-01T09:00:00Z"}]}`,
				"changes/11111111-1111-4111-8111-111111111111/0000000001-0000000001.json.enc",
			),
			envelopeCase(
				"snapshot-object",
				"snapshot plaintext is the largest object; AAD binds it to its path",
				`{"schemaVersion":1,"format":"sync-v1","snapshotId":"5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182","createdAt":"2026-02-01T09:30:00Z","deviceId":"22222222-2222-4222-8222-222222222222","cursor":{"11111111-1111-4111-8111-111111111111":500},"games":[],"sessions":[]}`,
				"snapshots/5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182.json.enc",
			),
			envelopeCase(
				"unicode-prefix",
				"prefix and path are part of the AAD, so a moved object stops decrypting",
				`{"hello":"世界"}`,
				"changes/22222222-2222-4222-8222-222222222222/0000000501-0000000501.json.enc",
			),
		},
	})
}

func envelopeCase(name, note, plaintext, path string) envelopeVector {
	salt := mustHex("000102030405060708090a0b0c0d0e0f")
	nonce := mustHex("0f0e0d0c0b0a090807060504")
	prefix := "veyora-sync"
	passphrase := "correct horse battery staple"
	aad := syncfile.ObjectAAD(prefix, path)
	object, err := syncfile.Encrypt([]byte(plaintext), passphrase, aad, salt, nonce, fileSyncIterations)
	must(err)

	tampered := append([]byte(nil), object...)
	tampered[len(tampered)-1] ^= 0x01

	return envelopeVector{
		Name:                name,
		Note:                note,
		Passphrase:          passphrase,
		Prefix:              prefix,
		Path:                path,
		Iterations:          fileSyncIterations,
		SaltHex:             hex.EncodeToString(salt),
		NonceHex:            hex.EncodeToString(nonce),
		Plaintext:           plaintext,
		PlaintextSHA256:     syncfile.SHA256Hex([]byte(plaintext)),
		EnvelopeHex:         hex.EncodeToString(object),
		TamperedEnvelopeHex: hex.EncodeToString(tampered),
	}
}

func mustHex(value string) []byte {
	decoded, err := hex.DecodeString(value)
	must(err)
	return decoded
}

// exampleManifest deliberately contains characters that stock JSON encoders
// escape differently (`<`, `&`, `/`, emoji) so the three implementations must
// agree on the canonical form to verify the checksum.
func exampleManifest() *syncfile.Manifest {
	return &syncfile.Manifest{
		SchemaVersion: syncfile.SchemaVersion,
		Format:        syncfile.Format,
		Prefix:        "veyora-sync",
		CreatedAt:     "2026-02-01T09:00:00Z",
		UpdatedAt:     "2026-02-01T09:30:00Z",
		Revision:      3,
		Devices: []syncfile.ManifestDevice{
			{
				DeviceID:    devAStr,
				DisplayName: "Sean 的 Mac",
				Platform:    "macos",
				LastSeenAt:  "2026-02-01T09:30:00Z",
			},
			{
				DeviceID:    devBStr,
				DisplayName: "Pixel <&> \"/\" 🎮",
				Platform:    "harmonyos",
				LastSeenAt:  "2026-02-01T09:05:00Z",
			},
		},
		Chunks: []syncfile.ManifestChunk{
			{
				DeviceID:       devAStr,
				Start:          1,
				End:            2,
				Path:           syncfile.ChunkPath(devAStr, 1, 2),
				OperationCount: 2,
				MaxSequence:    2,
				SHA256:         "aa11bb22cc33dd44ee55ff6677889900aabbccddeeff00112233445566778899",
			},
			{
				DeviceID:       devAStr,
				Start:          3,
				End:            3,
				Path:           syncfile.ChunkPath(devAStr, 3, 3),
				OperationCount: 1,
				MaxSequence:    3,
				SHA256:         "bb22cc33dd44ee55ff6677889900aabbccddeeff00112233445566778899aa11",
			},
		},
		Snapshots: []syncfile.ManifestSnapshot{
			{
				ID:        "5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182",
				Path:      syncfile.SnapshotPath("5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182"),
				UpTo:      map[string]uint64{devAStr: 2, devBStr: 1},
				CreatedAt: "2026-02-01T09:20:00Z",
				SHA256:    "cc33dd44ee55ff6677889900aabbccddeeff00112233445566778899aa11bb22",
			},
		},
	}
}

func exampleSnapshot() map[string]any {
	game := localCompletedGame()
	session := basicSession()
	tombstoned := basicSession()
	tombstoned.ID = sess2
	tombstoned.GameID = gameB
	deletedAt := mustTime(ts(20))
	tombstoned.DeletedAt = &deletedAt
	tombstoned.Note = nil
	tombstoned.FieldVersions = domain.FieldVersions{
		"playedOn":        stamp(devA, 4),
		"durationSeconds": stamp(devA, 4),
	}
	return map[string]any{
		"schemaVersion": 1,
		"format":        syncfile.Format,
		"snapshotId":    "5f0f2b1c-9f4e-4f0a-9b2c-3d4e5f607182",
		"createdAt":     ts(30),
		"deviceId":      devBStr,
		"cursor":        map[string]uint64{devAStr: 3, devBStr: 3},
		"games":         []*domain.Game{game},
		"sessions":      []*domain.PlaySession{session, tombstoned},
	}
}

// MARK: - Steam import fixtures

type steamDecisionFixture struct {
	Name     string                `json:"name"`
	Existing *steamExistingFixture `json:"existing"`
	Imported steamImportedFixture  `json:"imported"`
	Expected steamExpectedFixture  `json:"expected"`
}

type steamExistingFixture struct {
	ID                      string   `json:"id"`
	Title                   string   `json:"title"`
	TitleAtImport           string   `json:"titleAtImport"`
	CoverURL                string   `json:"coverURL"`
	PlatformNames           []string `json:"platformNames"`
	ImportedPlaytimeSeconds int64    `json:"importedPlaytimeSeconds"`
	Deleted                 bool     `json:"deleted"`
}

type steamImportedFixture struct {
	AppID           string   `json:"appId"`
	Title           string   `json:"title"`
	CoverURL        string   `json:"coverURL"`
	PlatformNames   []string `json:"platformNames"`
	PlaytimeSeconds int64    `json:"playtimeSeconds"`
}

type steamExpectedFixture struct {
	Action        string   `json:"action"`
	Reason        string   `json:"reason,omitempty"`
	SetTitle      bool     `json:"setTitle"`
	SetCover      bool     `json:"setCover"`
	SetPlaytime   bool     `json:"setPlaytime"`
	SetPlatforms  bool     `json:"setPlatforms"`
	Title         string   `json:"title,omitempty"`
	PlatformNames []string `json:"platformNames,omitempty"`
}

type steamMetadataCase struct {
	Name            string          `json:"name"`
	AppID           string          `json:"appId"`
	Details         json.RawMessage `json:"details"`
	ExistingGenres  []string        `json:"existingGenres"`
	ExistingYear    *int            `json:"existingYear"`
	ExistingCover   string          `json:"existingCover"`
	ExpectedGenres  []string        `json:"expectedGenres"`
	ExpectedYear    *int            `json:"expectedYear"`
	ExpectedCover   string          `json:"expectedCover"`
	ExpectedChanged bool            `json:"expectedChanged"`
}

func writeSteamFixtures(root string) {
	dir := filepath.Join(root, "steam")
	writeJSON(filepath.Join(dir, "owned-games.json"), ownedGamesFixture())
	writeJSON(filepath.Join(dir, "player-summary.json"), playerSummaryFixture())
	writeJSON(filepath.Join(dir, "appdetails.json"), appDetailsFixture())
	writeJSON(filepath.Join(dir, "decisions.json"), steamDecisions())
	writeJSON(filepath.Join(dir, "metadata.json"), steamMetadata())
}

func ownedGamesFixture() map[string]any {
	return map[string]any{
		"response": map[string]any{
			"game_count": 4,
			"games": []map[string]any{
				{"appid": 1145360, "name": "Hades", "playtime_forever": 1234, "playtime_2weeks": 60, "rtime_last_played": 1767225600, "img_icon_url": "abc123", "has_community_visible_stats": true},
				{"appid": 504230, "name": "Celeste", "playtime_forever": 0, "playtime_2weeks": 0},
				{"appid": 391540, "name": "", "playtime_forever": 12},
				{"appid": 400, "name": "Portal", "playtime_forever": 300, "playtime_2weeks": 15},
			},
		},
	}
}

func playerSummaryFixture() map[string]any {
	return map[string]any{
		"response": map[string]any{
			"players": []map[string]any{
				{
					"steamid":     "76561198000000001",
					"personaname": "Sean",
					"avatarfull":  "https://avatars.steamstatic.com/abc_full.jpg",
					"profileurl":  "https://steamcommunity.com/id/sean/",
				},
			},
		},
	}
}

func appDetailsFixture() map[string]any {
	return map[string]any{
		"1145360": map[string]any{
			"success": true,
			"data": map[string]any{
				"type":         "game",
				"name":         "Hades",
				"header_image": "https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg",
				"genres": []map[string]string{
					{"id": "1", "description": "Action"},
					{"id": "25", "description": "Adventure"},
				},
				"release_date": map[string]any{"coming_soon": false, "date": "17 Sep, 2020"},
			},
		},
		"391540": map[string]any{
			"success": true,
			"data": map[string]any{
				"type":         "game",
				"name":         "Undertale",
				"header_image": "https://cdn.cloudflare.steamstatic.com/steam/apps/391540/header.jpg",
				"genres":       []map[string]string{},
				"release_date": map[string]any{"coming_soon": false, "date": "2020 年 9 月 15 日"},
			},
		},
		"999999": map[string]any{"success": false},
	}
}

func steamDecisions() map[string]any {
	cover := steam.CoverURL(1145360)
	cases := []steamDecisionFixture{
		{
			Name: "new-game",
			Imported: steamImportedFixture{
				AppID: "1145360", Title: "Hades", CoverURL: cover,
				PlatformNames: []string{"Steam"}, PlaytimeSeconds: 74040,
			},
			Expected: steamExpectedFixture{
				Action: "create", SetTitle: true, SetCover: true, SetPlaytime: true, SetPlatforms: true,
				Title: "Hades", PlatformNames: []string{"Steam"},
			},
		},
		{
			Name: "untouched-title-refreshes",
			Existing: &steamExistingFixture{
				ID: "11111111-1111-4111-8111-111111111111", Title: "Hades", TitleAtImport: "Hades",
				CoverURL: cover, PlatformNames: []string{"Steam"}, ImportedPlaytimeSeconds: 74040,
			},
			Imported: steamImportedFixture{
				AppID: "1145360", Title: "Hades (Retold)", CoverURL: cover,
				PlatformNames: []string{"Steam"}, PlaytimeSeconds: 74040,
			},
			Expected: steamExpectedFixture{Action: "update", SetTitle: true, Title: "Hades (Retold)"},
		},
		{
			Name: "user-edited-title-is-protected",
			Existing: &steamExistingFixture{
				ID: "22222222-2222-4222-8222-222222222222", Title: "冥界狂想曲", TitleAtImport: "Hades",
				CoverURL: cover, PlatformNames: []string{"Steam"}, ImportedPlaytimeSeconds: 74040,
			},
			Imported: steamImportedFixture{
				AppID: "1145360", Title: "Hades (Retold)", CoverURL: cover,
				PlatformNames: []string{"Steam"}, PlaytimeSeconds: 74040,
			},
			Expected: steamExpectedFixture{Action: "unchanged", Reason: "no_changes"},
		},
		{
			Name: "deleted-locally-is-skipped",
			Existing: &steamExistingFixture{
				ID: "33333333-3333-4333-8333-333333333333", Title: "Celeste", TitleAtImport: "Celeste",
				CoverURL:      "https://cdn.cloudflare.steamstatic.com/steam/apps/504230/header.jpg",
				PlatformNames: []string{"Steam"}, Deleted: true,
			},
			Imported: steamImportedFixture{
				AppID: "504230", Title: "Celeste",
				CoverURL:      "https://cdn.cloudflare.steamstatic.com/steam/apps/504230/header.jpg",
				PlatformNames: []string{"Steam"}, PlaytimeSeconds: 0,
			},
			Expected: steamExpectedFixture{Action: "skip", Reason: "deleted_locally"},
		},
		{
			Name: "playtime-and-cover-change",
			Existing: &steamExistingFixture{
				ID: "44444444-4444-4444-8444-444444444444", Title: "Portal", TitleAtImport: "Portal",
				CoverURL: "", PlatformNames: []string{"Steam"}, ImportedPlaytimeSeconds: 3600,
			},
			Imported: steamImportedFixture{
				AppID: "400", Title: "Portal",
				CoverURL:      "https://cdn.cloudflare.steamstatic.com/steam/apps/400/header.jpg",
				PlatformNames: []string{"Steam"}, PlaytimeSeconds: 18000,
			},
			Expected: steamExpectedFixture{Action: "update", SetCover: true, SetPlaytime: true},
		},
		{
			Name: "missing-steam-platform-is-added",
			Existing: &steamExistingFixture{
				ID: "55555555-5555-4555-8555-555555555555", Title: "Portal", TitleAtImport: "Portal",
				CoverURL:      "https://cdn.cloudflare.steamstatic.com/steam/apps/400/header.jpg",
				PlatformNames: []string{"GOG"}, ImportedPlaytimeSeconds: 18000,
			},
			Imported: steamImportedFixture{
				AppID: "400", Title: "Portal",
				CoverURL:      "https://cdn.cloudflare.steamstatic.com/steam/apps/400/header.jpg",
				PlatformNames: []string{"Steam"}, PlaytimeSeconds: 18000,
			},
			Expected: steamExpectedFixture{
				Action: "update", SetPlatforms: true, PlatformNames: []string{"Steam", "GOG"},
			},
		},
	}
	return map[string]any{"cases": cases}
}

func steamMetadata() map[string]any {
	year2020 := 2020
	year2015 := 2015
	details := func(raw string) json.RawMessage { return json.RawMessage(raw) }
	cases := []steamMetadataCase{
		{
			Name:  "english-date-and-genres",
			AppID: "1145360",
			Details: details(`{"success":true,"data":{"type":"game","name":"Hades",` +
				`"header_image":"https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg",` +
				`"genres":[{"id":"1","description":"Action"},{"id":"25","description":"Adventure"}],` +
				`"release_date":{"coming_soon":false,"date":"17 Sep, 2020"}}}`),
			ExistingGenres:  []string{},
			ExistingCover:   "",
			ExpectedGenres:  []string{"Action", "Adventure"},
			ExpectedYear:    &year2020,
			ExpectedCover:   "https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg",
			ExpectedChanged: true,
		},
		{
			Name:  "localized-date-year-only",
			AppID: "391540",
			Details: details(`{"success":true,"data":{"type":"game","name":"Undertale",` +
				`"header_image":"","genres":[],` +
				`"release_date":{"coming_soon":false,"date":"2015 年 9 月 15 日"}}}`),
			ExistingGenres:  []string{"RPG"},
			ExistingYear:    nil,
			ExistingCover:   "https://cdn.cloudflare.steamstatic.com/steam/apps/391540/header.jpg",
			ExpectedGenres:  []string{"RPG"},
			ExpectedYear:    &year2015,
			ExpectedCover:   "https://cdn.cloudflare.steamstatic.com/steam/apps/391540/header.jpg",
			ExpectedChanged: true,
		},
		{
			Name:  "coming-soon-keeps-existing",
			AppID: "1145360",
			Details: details(`{"success":true,"data":{"type":"game","name":"Hades",` +
				`"header_image":"","genres":[],` +
				`"release_date":{"coming_soon":true,"date":"Coming soon"}}}`),
			ExistingGenres:  []string{"Action"},
			ExistingYear:    &year2020,
			ExistingCover:   "https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg",
			ExpectedGenres:  []string{"Action"},
			ExpectedYear:    &year2020,
			ExpectedCover:   "https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg",
			ExpectedChanged: false,
		},
	}
	return map[string]any{"cases": cases}
}
