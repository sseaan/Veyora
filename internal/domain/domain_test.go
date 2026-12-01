package domain_test

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"sort"
	"testing"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
)

// fixturesRoot returns /tests/fixtures regardless of the test working directory.
func fixturesRoot(t *testing.T) string {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot resolve caller")
	}
	return filepath.Join(filepath.Dir(file), "..", "..", "tests", "fixtures")
}

func TestContractFixturesAreValid(t *testing.T) {
	root := fixturesRoot(t)
	games := []string{"game.steam.imported.json", "game.local.completed.json"}
	for _, name := range games {
		data, err := os.ReadFile(filepath.Join(root, "domain", name))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		g, err := domain.GameFromJSON(data)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if g.NormalizedTitle != domain.NormalizeTitle(g.Title) {
			t.Errorf("%s: normalizedTitle mismatch", name)
		}
		if err := g.Validate(); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}

	sessions := []string{"play-session.basic.json", "play-session.timed.json"}
	for _, name := range sessions {
		data, err := os.ReadFile(filepath.Join(root, "domain", name))
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		s, err := domain.PlaySessionFromJSON(data)
		if err != nil {
			t.Fatalf("%s: %v", name, err)
		}
		if err := s.Validate(); err != nil {
			t.Errorf("%s: %v", name, err)
		}
	}
}

func TestDateParsingAndArithmetic(t *testing.T) {
	d, err := domain.ParseDate("2026-02-28")
	if err != nil {
		t.Fatal(err)
	}
	if d.String() != "2026-02-28" {
		t.Fatalf("round trip failed: %s", d.String())
	}
	if got := d.AddDays(1).String(); got != "2026-03-01" {
		t.Fatalf("AddDays = %s", got)
	}
	if got := d.AddMonths(1).String(); got != "2026-03-28" {
		t.Fatalf("AddMonths = %s", got)
	}
	jan31 := domain.MustParseDate("2026-01-31")
	if got := jan31.AddMonths(1).String(); got != "2026-02-28" {
		t.Fatalf("month clamp = %s", got)
	}
	if got := domain.MustParseDate("2026-01-03").StartOfWeek(time.Monday).String(); got != "2025-12-29" {
		t.Fatalf("week start = %s", got)
	}
	if got := domain.MustParseDate("2026-02-01").MonthKey(); got != "2026-02" {
		t.Fatalf("month key = %s", got)
	}
	for _, bad := range []string{"2026-02-30", "2026-13-01", "20260201", "", "2026-2-1"} {
		if _, err := domain.ParseDate(bad); err == nil {
			t.Errorf("expected %q to fail", bad)
		}
	}
}

func TestDateJSONRoundTrip(t *testing.T) {
	type wrap struct {
		Day *domain.Date `json:"day"`
	}
	in := wrap{Day: ptr(domain.MustParseDate("2026-01-05"))}
	b, err := json.Marshal(in)
	if err != nil {
		t.Fatal(err)
	}
	if string(b) != `{"day":"2026-01-05"}` {
		t.Fatalf("unexpected encoding: %s", b)
	}
	var out wrap
	if err := json.Unmarshal(b, &out); err != nil {
		t.Fatal(err)
	}
	if out.Day == nil || out.Day.String() != "2026-01-05" {
		t.Fatalf("unexpected decoding: %+v", out)
	}
	var invalid wrap
	if err := json.Unmarshal([]byte(`{"day":16800}`), &invalid); err == nil {
		t.Fatal("expected numeric date to be rejected")
	}
}

func TestVersionOrdering(t *testing.T) {
	a2 := domain.VersionStamp{DeviceID: "11111111-1111-4111-8111-111111111111", Counter: 2}
	b2 := domain.VersionStamp{DeviceID: "22222222-2222-4222-8222-222222222222", Counter: 2}
	a3 := domain.VersionStamp{DeviceID: a2.DeviceID, Counter: 3}

	if domain.CompareVersion(a2, b2) >= 0 {
		t.Error("device b should win a counter tie")
	}
	if domain.CompareVersion(a3, b2) <= 0 {
		t.Error("higher counter must win")
	}
	if !domain.Concurrent(a2, b2) {
		t.Error("equal counters from different devices are concurrent")
	}
	if domain.Concurrent(a2, a3) {
		t.Error("same device is never concurrent")
	}
	if err := a2.Validate(); err != nil {
		t.Errorf("valid stamp rejected: %v", err)
	}
	if err := (domain.VersionStamp{DeviceID: a2.DeviceID}).Validate(); err == nil {
		t.Error("zero counter must be rejected")
	}
}

func TestLogicalClockObservesRemoteStamps(t *testing.T) {
	clock := domain.NewLogicalClock("11111111-1111-4111-8111-111111111111", 0)
	if s := clock.Tick(); s.Counter != 1 {
		t.Fatalf("tick = %d", s.Counter)
	}
	clock.Observe(domain.VersionStamp{DeviceID: "22222222-2222-4222-8222-222222222222", Counter: 9})
	if s := clock.Tick(); s.Counter != 10 {
		t.Fatalf("after observe tick = %d, want 10", s.Counter)
	}
}

func TestCursorMerge(t *testing.T) {
	a := domain.DeviceID("11111111-1111-4111-8111-111111111111")
	b := domain.DeviceID("22222222-2222-4222-8222-222222222222")
	c := domain.SyncCursor{a: 3}
	c.Advance(a, 2)
	if c[a] != 3 {
		t.Fatalf("cursor moved backwards: %d", c[a])
	}
	c.Advance(b, 7)
	merged := c.Merge(domain.SyncCursor{a: 5, b: 2})
	if merged[a] != 5 || merged[b] != 7 {
		t.Fatalf("merge = %v", merged)
	}
	b2, err := json.Marshal(merged)
	if err != nil {
		t.Fatal(err)
	}
	if string(b2) != `{"11111111-1111-4111-8111-111111111111":5,"22222222-2222-4222-8222-222222222222":7}` {
		t.Fatalf("cursor json = %s", b2)
	}
}

func TestNormalizeTitle(t *testing.T) {
	cases := map[string]string{
		"  Hades  ":        "hades",
		"HADES\t II":       "hades ii",
		"Ｏｕｔｅｒ\u3000Wilds": "ｏｕｔｅｒ wilds",
		"Celeste":          "celeste",
		"":                 "",
	}
	for in, want := range cases {
		if got := domain.NormalizeTitle(in); got != want {
			t.Errorf("NormalizeTitle(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestGameValidation(t *testing.T) {
	base := validGame()
	if err := base.Validate(); err != nil {
		t.Fatalf("valid game rejected: %v", err)
	}

	mutations := []struct {
		name   string
		mutate func(*domain.Game)
	}{
		{"blank title", func(g *domain.Game) { g.Title = "  " }},
		{"wrong normalized title", func(g *domain.Game) { g.NormalizedTitle = "other" }},
		{"rating out of range", func(g *domain.Game) { g.Rating = ptr(11.0) }},
		{"rating not half step", func(g *domain.Game) { g.Rating = ptr(8.3) }},
		{"unknown status", func(g *domain.Game) { g.Status = "finished" }},
		{"steam without id", func(g *domain.Game) { g.Source = domain.SourceSteam; g.SourceGameID = nil }},
		{"local with playtime", func(g *domain.Game) { g.ImportedPlaytimeSeconds = 60 }},
		{"no platforms", func(g *domain.Game) { g.PlatformNames = nil }},
		{"completed without date", func(g *domain.Game) { g.Status = domain.StatusCompleted; g.CompletedAt = nil }},
		{"completed before start", func(g *domain.Game) {
			g.Status = domain.StatusCompleted
			g.StartedAt = ptr(domain.MustParseDate("2026-02-02"))
			g.CompletedAt = ptr(domain.MustParseDate("2026-02-01"))
		}},
		{"updated before created", func(g *domain.Game) {
			g.UpdatedAt = g.CreatedAt.Add(-time.Hour)
		}},
		{"unknown version field", func(g *domain.Game) {
			g.FieldVersions["nope"] = domain.VersionStamp{DeviceID: testDevice, Counter: 1}
		}},
		{"invalid id", func(g *domain.Game) { g.ID = "not-a-uuid" }},
	}
	for _, m := range mutations {
		g := validGame()
		g.FieldVersions = domain.FieldVersions{"title": {DeviceID: testDevice, Counter: 1}}
		m.mutate(g)
		if err := g.Validate(); err == nil {
			t.Errorf("%s: expected validation error", m.name)
		}
	}
}

func TestSessionValidation(t *testing.T) {
	base := validSession()
	if err := base.Validate(); err != nil {
		t.Fatalf("valid session rejected: %v", err)
	}
	start := time.Date(2026, 1, 5, 20, 0, 0, 0, time.UTC)
	end := start.Add(90 * time.Minute)

	cases := []struct {
		name   string
		mutate func(*domain.PlaySession)
		ok     bool
	}{
		{"zero duration", func(s *domain.PlaySession) { s.DurationSeconds = 0 }, false},
		{"negative duration", func(s *domain.PlaySession) { s.DurationSeconds = -60 }, false},
		{"too long", func(s *domain.PlaySession) { s.DurationSeconds = domain.MaxSessionDurationSeconds + 1 }, false},
		{"ended without started", func(s *domain.PlaySession) { s.EndedAt = &end }, false},
		{"end before start", func(s *domain.PlaySession) { s.StartedAt = &end; s.EndedAt = &start }, false},
		{"valid window", func(s *domain.PlaySession) { s.StartedAt = &start; s.EndedAt = &end }, true},
		{"zero playedOn", func(s *domain.PlaySession) { s.PlayedOn = domain.Date{} }, false},
		{"blank platform", func(s *domain.PlaySession) { s.PlatformName = ptr("   ") }, false},
		{"bad game id", func(s *domain.PlaySession) { s.GameID = "x" }, false},
	}
	for _, c := range cases {
		s := validSession()
		c.mutate(s)
		err := s.Validate()
		if c.ok && err != nil {
			t.Errorf("%s: unexpected error %v", c.name, err)
		}
		if !c.ok && err == nil {
			t.Errorf("%s: expected error", c.name)
		}
	}
}

func TestCanonicalJSON(t *testing.T) {
	a, err := domain.CanonicalJSON([]byte(`{"b":2,"a":1}`))
	if err != nil {
		t.Fatal(err)
	}
	b, err := domain.CanonicalJSON([]byte("{\n  \"a\": 1,\n  \"b\": 2\n}"))
	if err != nil {
		t.Fatal(err)
	}
	if a != b {
		t.Fatalf("canonical mismatch: %s vs %s", a, b)
	}
	if _, err := domain.CanonicalJSON([]byte(`{`)); err == nil {
		t.Fatal("expected invalid JSON to be rejected")
	}
}

const testDevice = domain.DeviceID("11111111-1111-4111-8111-111111111111")

func validGame() *domain.Game {
	g := &domain.Game{
		ID:                      "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
		Source:                  domain.SourceLocal,
		Title:                   "Hades",
		NormalizedTitle:         "hades",
		PlatformNames:           []string{"Steam"},
		Status:                  domain.StatusPlaying,
		Tags:                    []string{"roguelike"},
		Genres:                  []string{"Action"},
		ImportedPlaytimeSeconds: 0,
		CreatedAt:               time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		UpdatedAt:               time.Date(2026, 1, 2, 0, 0, 0, 0, time.UTC),
		FieldVersions:           domain.FieldVersions{},
	}
	return g
}

func validSession() *domain.PlaySession {
	return &domain.PlaySession{
		ID:              "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
		GameID:          "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
		PlayedOn:        domain.MustParseDate("2026-01-05"),
		DurationSeconds: 3600,
		CreatedAt:       time.Date(2026, 1, 5, 20, 0, 0, 0, time.UTC),
		UpdatedAt:       time.Date(2026, 1, 5, 20, 0, 0, 0, time.UTC),
		FieldVersions:   domain.FieldVersions{},
	}
}

func ptr[T any](v T) *T { return &v }

func sortedKeys[V any](m map[string]V) []string {
	keys := make([]string, 0, len(m))
	for k := range m {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}
