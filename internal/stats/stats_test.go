package stats_test

import (
	"encoding/json"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"testing"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
	"github.com/sseaan/Veyora/internal/stats"
)

type datasetFile struct {
	Games    []*domain.Game        `json:"games"`
	Sessions []*domain.PlaySession `json:"sessions"`
}

type trendPoint struct {
	Key       string `json:"key"`
	Seconds   int64  `json:"seconds"`
	Sessions  int    `json:"sessions"`
	GameCount int    `json:"gameCount"`
}

type expectedFile struct {
	Today   string `json:"today"`
	Summary struct {
		GameCount             int     `json:"gameCount"`
		SessionCount          int     `json:"sessionCount"`
		DeletedSessionCount   int     `json:"deletedSessionCount"`
		OrphanSessions        int     `json:"orphanSessions"`
		TotalLocalSeconds     int64   `json:"totalLocalSeconds"`
		TotalImportedSeconds  int64   `json:"totalImportedSeconds"`
		TotalSeconds          int64   `json:"totalSeconds"`
		AverageSessionSeconds int64   `json:"averageSessionSeconds"`
		LongestSessionSeconds int64   `json:"longestSessionSeconds"`
		FirstPlayedOn         string  `json:"firstPlayedOn"`
		LastPlayedOn          string  `json:"lastPlayedOn"`
		ActiveDays            int     `json:"activeDays"`
		CompletedCount        int     `json:"completedCount"`
		CompletionRate        float64 `json:"completionRate"`
		BacklogCount          int     `json:"backlogCount"`
		PlayingCount          int     `json:"playingCount"`
	} `json:"summary"`
	TrendDay struct {
		Range  struct{ From, To string } `json:"range"`
		Points []trendPoint              `json:"points"`
	} `json:"trendDay"`
	TrendMonth struct {
		Range  struct{ From, To string } `json:"range"`
		Points []trendPoint              `json:"points"`
	} `json:"trendMonth"`
	Heatmap struct {
		Range        struct{ From, To string } `json:"range"`
		Start        string                    `json:"start"`
		End          string                    `json:"end"`
		MaxSeconds   int64                     `json:"maxSeconds"`
		TotalSeconds int64                     `json:"totalSeconds"`
		Days         map[string]int64          `json:"days"`
	} `json:"heatmap"`
	Streaks struct {
		Current      int    `json:"current"`
		CurrentStart string `json:"currentStart"`
		Longest      int    `json:"longest"`
		LongestStart string `json:"longestStart"`
		LongestEnd   string `json:"longestEnd"`
	} `json:"streaks"`
	Ranking []struct {
		GameID       string `json:"gameId"`
		TotalSeconds int64  `json:"totalSeconds"`
	} `json:"ranking"`
	RecentlyPlayed  []string `json:"recentlyPlayed"`
	PlatformRanking []struct {
		Platform        string `json:"platform"`
		LocalSeconds    int64  `json:"localSeconds"`
		ImportedSeconds int64  `json:"importedSeconds"`
		TotalSeconds    int64  `json:"totalSeconds"`
		Sessions        int    `json:"sessions"`
		Games           int    `json:"games"`
	} `json:"platformRanking"`
	TagGroups          []groupExpectation `json:"tagGroups"`
	GenreGroups        []groupExpectation `json:"genreGroups"`
	ReleaseYearGroups  []groupExpectation `json:"releaseYearGroups"`
	StatusDistribution []struct {
		Status string `json:"status"`
		Count  int    `json:"count"`
	} `json:"statusDistribution"`
	PeriodComparison struct {
		Current        periodExpectation `json:"current"`
		Previous       periodExpectation `json:"previous"`
		SecondsDelta   int64             `json:"secondsDelta"`
		SessionsDelta  int               `json:"sessionsDelta"`
		SecondsChange  float64           `json:"secondsChange"`
		SessionsChange float64           `json:"sessionsChange"`
	} `json:"periodComparison"`
	BacklogSeries struct {
		Range  struct{ From, To string } `json:"range"`
		Points []struct {
			Date      string `json:"date"`
			Backlog   int    `json:"backlog"`
			Completed int    `json:"completed"`
		} `json:"points"`
	} `json:"backlogSeries"`
	EmptyState struct {
		NoGames          bool `json:"noGames"`
		NoSessions       bool `json:"noSessions"`
		OnlyImported     bool `json:"onlyImported"`
		CanShowDateStats bool `json:"canShowDateStats"`
	} `json:"emptyState"`
}

type groupExpectation struct {
	Key       string `json:"key"`
	Seconds   int64  `json:"seconds"`
	GameCount int    `json:"gameCount"`
}

type periodExpectation struct {
	From            string `json:"from"`
	To              string `json:"to"`
	LocalSeconds    int64  `json:"localSeconds"`
	ImportedSeconds int64  `json:"importedSeconds"`
	TotalSeconds    int64  `json:"totalSeconds"`
	Sessions        int    `json:"sessions"`
	ActiveDays      int    `json:"activeDays"`
	GamesPlayed     int    `json:"gamesPlayed"`
	Completed       int    `json:"completed"`
	Added           int    `json:"added"`
}

func fixturesRoot(t *testing.T) string {
	t.Helper()
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot resolve caller")
	}
	return filepath.Join(filepath.Dir(file), "..", "..", "tests", "fixtures")
}

func load(t *testing.T) (stats.Dataset, expectedFile, domain.Date) {
	t.Helper()
	root := filepath.Join(fixturesRoot(t), "stats")
	var raw datasetFile
	data, err := os.ReadFile(filepath.Join(root, "dataset.json"))
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &raw); err != nil {
		t.Fatal(err)
	}
	for _, g := range raw.Games {
		if err := g.Validate(); err != nil {
			t.Fatalf("fixture game %s: %v", g.ID, err)
		}
	}
	for _, s := range raw.Sessions {
		if err := s.Validate(); err != nil {
			t.Fatalf("fixture session %s: %v", s.ID, err)
		}
	}
	var exp expectedFile
	data, err = os.ReadFile(filepath.Join(root, "expected.json"))
	if err != nil {
		t.Fatal(err)
	}
	if err := json.Unmarshal(data, &exp); err != nil {
		t.Fatal(err)
	}
	today, err := domain.ParseDate(exp.Today)
	if err != nil {
		t.Fatal(err)
	}
	return stats.Dataset{Games: raw.Games, Sessions: raw.Sessions}, exp, today
}

func TestSummaryMatchesFixture(t *testing.T) {
	ds, exp, _ := load(t)
	got := ds.Summarize()
	want := exp.Summary
	if got.GameCount != want.GameCount {
		t.Errorf("gameCount = %d, want %d", got.GameCount, want.GameCount)
	}
	if got.SessionCount != want.SessionCount {
		t.Errorf("sessionCount = %d, want %d", got.SessionCount, want.SessionCount)
	}
	if got.DeletedSessionCount != want.DeletedSessionCount {
		t.Errorf("deletedSessionCount = %d, want %d", got.DeletedSessionCount, want.DeletedSessionCount)
	}
	if got.OrphanSessions != want.OrphanSessions {
		t.Errorf("orphanSessions = %d, want %d", got.OrphanSessions, want.OrphanSessions)
	}
	if got.TotalLocalSeconds != want.TotalLocalSeconds || got.TotalImportedSeconds != want.TotalImportedSeconds || got.TotalSeconds != want.TotalSeconds {
		t.Errorf("totals = %d/%d/%d, want %d/%d/%d", got.TotalLocalSeconds, got.TotalImportedSeconds, got.TotalSeconds, want.TotalLocalSeconds, want.TotalImportedSeconds, want.TotalSeconds)
	}
	if got.AverageSessionSeconds != want.AverageSessionSeconds {
		t.Errorf("average = %d, want %d", got.AverageSessionSeconds, want.AverageSessionSeconds)
	}
	if got.LongestSessionSeconds != want.LongestSessionSeconds {
		t.Errorf("longest = %d, want %d", got.LongestSessionSeconds, want.LongestSessionSeconds)
	}
	if got.ActiveDays != want.ActiveDays {
		t.Errorf("activeDays = %d, want %d", got.ActiveDays, want.ActiveDays)
	}
	if got.CompletedCount != want.CompletedCount || got.BacklogCount != want.BacklogCount || got.PlayingCount != want.PlayingCount {
		t.Errorf("status counts = %+v", got)
	}
	if !closeEnough(got.CompletionRate, want.CompletionRate) {
		t.Errorf("completionRate = %v, want %v", got.CompletionRate, want.CompletionRate)
	}
	if got.FirstPlayedOn == nil || got.FirstPlayedOn.String() != want.FirstPlayedOn {
		t.Errorf("firstPlayedOn = %v, want %s", got.FirstPlayedOn, want.FirstPlayedOn)
	}
	if got.LastPlayedOn == nil || got.LastPlayedOn.String() != want.LastPlayedOn {
		t.Errorf("lastPlayedOn = %v, want %s", got.LastPlayedOn, want.LastPlayedOn)
	}
}

func TestTrendsMatchFixture(t *testing.T) {
	ds, exp, today := load(t)
	dayRange := mustRange(t, exp.TrendDay.Range.From, exp.TrendDay.Range.To)
	got, err := ds.Trend(stats.GranularityDay, dayRange, today, time.Monday)
	if err != nil {
		t.Fatal(err)
	}
	assertTrend(t, "day", got, exp.TrendDay.Points)

	monthRange := mustRange(t, exp.TrendMonth.Range.From, exp.TrendMonth.Range.To)
	got, err = ds.Trend(stats.GranularityMonth, monthRange, today, time.Monday)
	if err != nil {
		t.Fatal(err)
	}
	assertTrend(t, "month", got, exp.TrendMonth.Points)
}

func assertTrend(t *testing.T, label string, got []stats.Bucket, want []trendPoint) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("%s trend has %d buckets, want %d", label, len(got), len(want))
	}
	for i := range want {
		if got[i].Key != want[i].Key {
			t.Errorf("%s[%d] key = %s, want %s", label, i, got[i].Key, want[i].Key)
		}
		if got[i].Seconds != want[i].Seconds || got[i].Sessions != want[i].Sessions || got[i].GameCount != want[i].GameCount {
			t.Errorf("%s[%d] = %+v, want seconds=%d sessions=%d games=%d", label, i, got[i], want[i].Seconds, want[i].Sessions, want[i].GameCount)
		}
	}
}

func TestHeatmapAndStreaksMatchFixture(t *testing.T) {
	ds, exp, today := load(t)
	r := mustRange(t, exp.Heatmap.Range.From, exp.Heatmap.Range.To)
	hm, err := ds.Heatmap(r, today, time.Monday)
	if err != nil {
		t.Fatal(err)
	}
	if hm.Start.String() != exp.Heatmap.Start || hm.End.String() != exp.Heatmap.End {
		t.Errorf("heatmap bounds = %s..%s, want %s..%s", hm.Start, hm.End, exp.Heatmap.Start, exp.Heatmap.End)
	}
	if hm.MaxSeconds != exp.Heatmap.MaxSeconds {
		t.Errorf("maxSeconds = %d, want %d", hm.MaxSeconds, exp.Heatmap.MaxSeconds)
	}
	if hm.TotalSeconds != exp.Heatmap.TotalSeconds {
		t.Errorf("totalSeconds = %d, want %d", hm.TotalSeconds, exp.Heatmap.TotalSeconds)
	}
	seen := map[string]int64{}
	for _, week := range hm.Weeks {
		if len(week) != 7 {
			t.Fatalf("week has %d days", len(week))
		}
		for _, day := range week {
			seen[day.Date.String()] = day.Seconds
		}
	}
	for date, want := range exp.Heatmap.Days {
		if got := seen[date]; got != want {
			t.Errorf("heatmap[%s] = %d, want %d", date, got, want)
		}
	}
	// Cells outside the recorded days must be zero and every day in the grid
	// must be present exactly once.
	if len(seen) != int(hm.End.UnixDay()-hm.Start.UnixDay())+1 {
		t.Errorf("heatmap has %d unique days, want %d", len(seen), int(hm.End.UnixDay()-hm.Start.UnixDay())+1)
	}

	streaks := ds.Streaks(today)
	if streaks.Current != exp.Streaks.Current || streaks.Longest != exp.Streaks.Longest {
		t.Errorf("streaks = %+v, want current=%d longest=%d", streaks, exp.Streaks.Current, exp.Streaks.Longest)
	}
	if streaks.CurrentStart == nil || streaks.CurrentStart.String() != exp.Streaks.CurrentStart {
		t.Errorf("current start = %v", streaks.CurrentStart)
	}
	if streaks.LongestStart == nil || streaks.LongestStart.String() != exp.Streaks.LongestStart {
		t.Errorf("longest start = %v", streaks.LongestStart)
	}
	if streaks.LongestEnd == nil || streaks.LongestEnd.String() != exp.Streaks.LongestEnd {
		t.Errorf("longest end = %v", streaks.LongestEnd)
	}
}

func TestRankingsAndGroupsMatchFixture(t *testing.T) {
	ds, exp, _ := load(t)
	ranking := ds.Ranking(0)
	if len(ranking) != len(exp.Ranking) {
		t.Fatalf("ranking size = %d, want %d", len(ranking), len(exp.Ranking))
	}
	for i, want := range exp.Ranking {
		if ranking[i].GameID != want.GameID || ranking[i].TotalSeconds != want.TotalSeconds {
			t.Errorf("ranking[%d] = %s/%d, want %s/%d", i, ranking[i].GameID, ranking[i].TotalSeconds, want.GameID, want.TotalSeconds)
		}
	}

	recent := ds.RecentlyPlayed(0)
	if len(recent) != len(exp.RecentlyPlayed) {
		t.Fatalf("recently played size = %d, want %d", len(recent), len(exp.RecentlyPlayed))
	}
	for i, want := range exp.RecentlyPlayed {
		if recent[i].GameID != want {
			t.Errorf("recentlyPlayed[%d] = %s, want %s", i, recent[i].GameID, want)
		}
	}

	platforms := ds.PlatformRanking()
	if len(platforms) != len(exp.PlatformRanking) {
		t.Fatalf("platform ranking size = %d, want %d", len(platforms), len(exp.PlatformRanking))
	}
	for i, want := range exp.PlatformRanking {
		got := platforms[i]
		if got.Platform != want.Platform || got.LocalSeconds != want.LocalSeconds || got.ImportedSeconds != want.ImportedSeconds || got.TotalSeconds != want.TotalSeconds || got.Sessions != want.Sessions || got.Games != want.Games {
			t.Errorf("platform[%d] = %+v, want %+v", i, got, want)
		}
	}

	assertGroups(t, "tags", ds.GroupByTag(), exp.TagGroups)
	assertGroups(t, "genres", ds.GroupByGenre(), exp.GenreGroups)
	assertGroups(t, "releaseYear", ds.GroupByReleaseYear(), exp.ReleaseYearGroups)

	statuses := ds.StatusDistribution()
	if len(statuses) != len(exp.StatusDistribution) {
		t.Fatalf("status distribution size = %d", len(statuses))
	}
	for i, want := range exp.StatusDistribution {
		if string(statuses[i].Status) != want.Status || statuses[i].Count != want.Count {
			t.Errorf("status[%d] = %s/%d, want %s/%d", i, statuses[i].Status, statuses[i].Count, want.Status, want.Count)
		}
	}
}

func assertGroups(t *testing.T, label string, got []stats.Group, want []groupExpectation) {
	t.Helper()
	if len(got) != len(want) {
		t.Fatalf("%s groups = %d, want %d", label, len(got), len(want))
	}
	for i := range want {
		if got[i].Key != want[i].Key || got[i].Seconds != want[i].Seconds {
			t.Errorf("%s[%d] = %s/%d, want %s/%d", label, i, got[i].Key, got[i].Seconds, want[i].Key, want[i].Seconds)
		}
		if want[i].GameCount != 0 && got[i].GameCount != want[i].GameCount {
			t.Errorf("%s[%d] gameCount = %d, want %d", label, i, got[i].GameCount, want[i].GameCount)
		}
	}
}

func TestPeriodComparisonMatchesFixture(t *testing.T) {
	ds, exp, _ := load(t)
	current := mustRange(t, exp.PeriodComparison.Current.From, exp.PeriodComparison.Current.To)
	previous := mustRange(t, exp.PeriodComparison.Previous.From, exp.PeriodComparison.Previous.To)
	cmp := ds.ComparePeriods(current, previous)

	assertPeriod := func(label string, got stats.PeriodTotals, want periodExpectation) {
		t.Helper()
		if got.LocalSeconds != want.LocalSeconds || got.ImportedSeconds != want.ImportedSeconds || got.TotalSeconds != want.TotalSeconds {
			t.Errorf("%s seconds = %d/%d/%d, want %d/%d/%d", label, got.LocalSeconds, got.ImportedSeconds, got.TotalSeconds, want.LocalSeconds, want.ImportedSeconds, want.TotalSeconds)
		}
		if got.Sessions != want.Sessions || got.ActiveDays != want.ActiveDays || got.GamesPlayed != want.GamesPlayed || got.Completed != want.Completed || got.Added != want.Added {
			t.Errorf("%s counts = %+v, want %+v", label, got, want)
		}
	}
	assertPeriod("current", cmp.Current, exp.PeriodComparison.Current)
	assertPeriod("previous", cmp.Previous, exp.PeriodComparison.Previous)
	if cmp.SecondsDelta != exp.PeriodComparison.SecondsDelta || cmp.SessionsDelta != exp.PeriodComparison.SessionsDelta {
		t.Errorf("deltas = %d/%d, want %d/%d", cmp.SecondsDelta, cmp.SessionsDelta, exp.PeriodComparison.SecondsDelta, exp.PeriodComparison.SessionsDelta)
	}
	if !closeEnough(cmp.SecondsChange, exp.PeriodComparison.SecondsChange) {
		t.Errorf("secondsChange = %v, want %v", cmp.SecondsChange, exp.PeriodComparison.SecondsChange)
	}
	if !closeEnough(cmp.SessionsChange, exp.PeriodComparison.SessionsChange) {
		t.Errorf("sessionsChange = %v, want %v", cmp.SessionsChange, exp.PeriodComparison.SessionsChange)
	}

	prev, err := stats.PreviousPeriod(current)
	if err != nil {
		t.Fatal(err)
	}
	if prev.From.String() != previous.From.String() || prev.To.String() != previous.To.String() {
		t.Errorf("PreviousPeriod = %s..%s, want %s..%s", prev.From, prev.To, previous.From, previous.To)
	}
}

func TestBacklogSeriesMatchesFixture(t *testing.T) {
	ds, exp, today := load(t)
	r := mustRange(t, exp.BacklogSeries.Range.From, exp.BacklogSeries.Range.To)
	points, err := ds.BacklogSeries(stats.GranularityMonth, r, today, time.Monday)
	if err != nil {
		t.Fatal(err)
	}
	if len(points) != len(exp.BacklogSeries.Points) {
		t.Fatalf("backlog points = %d, want %d", len(points), len(exp.BacklogSeries.Points))
	}
	for i, want := range exp.BacklogSeries.Points {
		if points[i].Date.String() != want.Date || points[i].Backlog != want.Backlog || points[i].Completed != want.Completed {
			t.Errorf("backlog[%d] = %s/%d/%d, want %s/%d/%d", i, points[i].Date, points[i].Backlog, points[i].Completed, want.Date, want.Backlog, want.Completed)
		}
	}
}

func TestEmptyStates(t *testing.T) {
	empty := stats.Dataset{}
	es := empty.EmptyState()
	if !es.NoGames || !es.NoSessions || es.CanShowDateStats {
		t.Errorf("empty dataset state = %+v", es)
	}
	sum := empty.Summarize()
	if sum.TotalSeconds != 0 || sum.CompletionRate != 0 {
		t.Errorf("empty summary = %+v", sum)
	}
	if _, err := empty.Trend(stats.GranularityDay, domain.DateRange{}, domain.MustParseDate("2026-02-03"), time.Monday); err != nil {
		t.Errorf("empty trend without range should degrade gracefully: %v", err)
	}
	if _, err := empty.Trend("quarter", domain.DateRange{}, domain.MustParseDate("2026-02-03"), time.Monday); err == nil {
		t.Error("unknown granularity must fail")
	}
	if _, err := empty.Heatmap(domain.DateRange{}, domain.MustParseDate("2026-02-03"), time.Monday); err == nil {
		t.Error("unbounded heatmap must fail")
	}

	onlyImported := stats.Dataset{Games: []*domain.Game{importedGame()}}
	es = onlyImported.EmptyState()
	if es.NoGames || !es.NoSessions || !es.OnlyImported || es.CanShowDateStats {
		t.Errorf("imported-only state = %+v", es)
	}
	sum = onlyImported.Summarize()
	if sum.TotalImportedSeconds != 7200 || sum.TotalLocalSeconds != 0 || sum.SessionCount != 0 || sum.AverageSessionSeconds != 0 {
		t.Errorf("imported-only summary = %+v", sum)
	}
}

func TestStreakSingleDayAndGaps(t *testing.T) {
	game := importedGame()
	game.Source = domain.SourceLocal
	game.SourceGameID = nil
	game.ImportedPlaytimeSeconds = 0
	session := &domain.PlaySession{
		ID: "cccccccc-cccc-4ccc-8ccc-cccccccccccc", GameID: game.ID,
		PlayedOn: domain.MustParseDate("2026-02-03"), DurationSeconds: 600,
		CreatedAt: time.Date(2026, 2, 3, 0, 0, 0, 0, time.UTC),
		UpdatedAt: time.Date(2026, 2, 3, 0, 0, 0, 0, time.UTC),
	}
	ds := stats.Dataset{Games: []*domain.Game{game}, Sessions: []*domain.PlaySession{session}}
	streaks := ds.Streaks(domain.MustParseDate("2026-02-03"))
	if streaks.Current != 1 || streaks.Longest != 1 {
		t.Errorf("single day streaks = %+v", streaks)
	}
	streaks = ds.Streaks(domain.MustParseDate("2026-02-10"))
	if streaks.Current != 0 || streaks.Longest != 1 {
		t.Errorf("stale streak = %+v", streaks)
	}
	// A session in the future must not extend the current streak.
	streaks = ds.Streaks(domain.MustParseDate("2026-01-01"))
	if streaks.Current != 0 {
		t.Errorf("future-only streak = %+v", streaks)
	}
}

func importedGame() *domain.Game {
	sourceID := "1145360"
	g := &domain.Game{
		ID: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", Source: domain.SourceSteam,
		SourceGameID: &sourceID, Title: "Hades", NormalizedTitle: "hades",
		PlatformNames: []string{"Steam"}, Status: domain.StatusBacklog,
		ImportedPlaytimeSeconds: 7200,
		CreatedAt:               time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		UpdatedAt:               time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC),
		FieldVersions:           domain.FieldVersions{},
	}
	return g
}

func mustRange(t *testing.T, from, to string) domain.DateRange {
	t.Helper()
	return domain.DateRange{From: domain.MustParseDate(from), To: domain.MustParseDate(to)}
}

func closeEnough(a, b float64) bool { return math.Abs(a-b) < 1e-9 }
