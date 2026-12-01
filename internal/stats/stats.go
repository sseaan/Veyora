// Package stats computes every dashboard number from locally merged records.
//
// The rules are shared by both clients (see /contracts/sync/statistics.md):
//   - only manually recorded sessions contribute to date-aware statistics;
//   - imported platform playtime is reported separately and never invents a
//     play date, heatmap cell or streak;
//   - deleted games, deleted sessions and orphaned sessions are excluded;
//   - every function is pure and deterministic so the same fixtures produce the
//     same numbers on macOS and HarmonyOS.
package stats

import (
	"fmt"
	"sort"
	"time"

	"github.com/sseaan/Veyora/internal/domain"
)

// Granularity selects the bucket size of a trend series.
type Granularity string

const (
	GranularityDay   Granularity = "day"
	GranularityWeek  Granularity = "week"
	GranularityMonth Granularity = "month"
	GranularityYear  Granularity = "year"
)

// Valid reports whether the granularity is known.
func (g Granularity) Valid() bool {
	switch g {
	case GranularityDay, GranularityWeek, GranularityMonth, GranularityYear:
		return true
	}
	return false
}

// UnknownPlatform is the bucket used when neither the session nor the game
// names a platform.
const UnknownPlatform = "Unspecified"

// Dataset is a complete local snapshot: every live game and every session.
// Loading a partial page and computing statistics from it would silently
// under-report, so callers must pass the full set.
type Dataset struct {
	Games    []*domain.Game
	Sessions []*domain.PlaySession
}

type view struct {
	games           map[string]*domain.Game
	sessions        []*domain.PlaySession
	orphanSessions  int
	deletedSessions int
	sessionsByGame  map[string][]*domain.PlaySession
}

func (d Dataset) view() view {
	v := view{
		games:          make(map[string]*domain.Game, len(d.Games)),
		sessionsByGame: map[string][]*domain.PlaySession{},
	}
	for _, g := range d.Games {
		if g == nil || g.IsDeleted() {
			continue
		}
		v.games[g.ID] = g
	}
	for _, s := range d.Sessions {
		if s == nil {
			continue
		}
		if s.IsDeleted() {
			v.deletedSessions++
			continue
		}
		if _, ok := v.games[s.GameID]; !ok {
			v.orphanSessions++
			continue
		}
		v.sessions = append(v.sessions, s)
		v.sessionsByGame[s.GameID] = append(v.sessionsByGame[s.GameID], s)
	}
	sort.Slice(v.sessions, func(i, j int) bool {
		if c := v.sessions[i].PlayedOn.Compare(v.sessions[j].PlayedOn); c != 0 {
			return c < 0
		}
		return v.sessions[i].ID < v.sessions[j].ID
	})
	return v
}

// Summary is the headline panel of the dashboard.
type Summary struct {
	GameCount             int
	DeletedGameCount      int
	SessionCount          int
	DeletedSessionCount   int
	OrphanSessions        int
	TotalLocalSeconds     int64
	TotalImportedSeconds  int64
	TotalSeconds          int64
	AverageSessionSeconds int64
	LongestSessionSeconds int64
	FirstPlayedOn         *domain.Date
	LastPlayedOn          *domain.Date
	ActiveDays            int
	CompletedCount        int
	CompletionRate        float64
	BacklogCount          int
	PlayingCount          int
	PausedCount           int
	DroppedCount          int
}

// Summarize computes the headline statistics.
func (d Dataset) Summarize() Summary {
	v := d.view()
	sum := Summary{GameCount: len(v.games), SessionCount: len(v.sessions), OrphanSessions: v.orphanSessions, DeletedSessionCount: v.deletedSessions}
	days := map[domain.Date]struct{}{}
	for _, g := range v.games {
		sum.TotalImportedSeconds += g.ImportedPlaytimeSeconds
		switch g.Status {
		case domain.StatusCompleted:
			sum.CompletedCount++
		case domain.StatusBacklog:
			sum.BacklogCount++
		case domain.StatusPlaying:
			sum.PlayingCount++
		case domain.StatusPaused:
			sum.PausedCount++
		case domain.StatusDropped:
			sum.DroppedCount++
		}
	}
	for _, s := range v.sessions {
		sum.TotalLocalSeconds += s.DurationSeconds
		if s.DurationSeconds > sum.LongestSessionSeconds {
			sum.LongestSessionSeconds = s.DurationSeconds
		}
		days[s.PlayedOn] = struct{}{}
		if sum.FirstPlayedOn == nil || s.PlayedOn.Before(*sum.FirstPlayedOn) {
			d := s.PlayedOn
			sum.FirstPlayedOn = &d
		}
		if sum.LastPlayedOn == nil || s.PlayedOn.After(*sum.LastPlayedOn) {
			d := s.PlayedOn
			sum.LastPlayedOn = &d
		}
	}
	sum.TotalSeconds = sum.TotalLocalSeconds + sum.TotalImportedSeconds
	if sum.SessionCount > 0 {
		sum.AverageSessionSeconds = sum.TotalLocalSeconds / int64(sum.SessionCount)
	}
	sum.ActiveDays = len(days)
	if sum.GameCount > 0 {
		sum.CompletionRate = float64(sum.CompletedCount) / float64(sum.GameCount)
	}
	return sum
}

// Bucket is one point of a trend series. Empty buckets are present with zero
// values so charts keep a continuous axis.
type Bucket struct {
	Key       string
	Start     domain.Date
	End       domain.Date
	Seconds   int64
	Sessions  int
	Games     []string
	GameCount int
}

// Trend buckets local session time by day, week, month or year.
//
// The range must be bounded; a zero bound is replaced by the dataset's first or
// last play date, or by today when there are no sessions, so the caller never
// gets an unbounded loop.
func (d Dataset) Trend(g Granularity, r domain.DateRange, today domain.Date, weekStart time.Weekday) ([]Bucket, error) {
	if !g.Valid() {
		return nil, fmt.Errorf("stats: unknown granularity %q", g)
	}
	v := d.view()
	r = v.resolveRange(r, today)
	if r.To.Before(r.From) {
		return nil, fmt.Errorf("stats: range end is before range start")
	}
	if days := r.Days(); days > 4000 {
		return nil, fmt.Errorf("stats: range of %d days is too large", days)
	}
	type agg struct {
		seconds  int64
		sessions int
		games    map[string]struct{}
	}
	buckets := map[string]*agg{}
	order := []string{}
	starts := map[string]domain.Date{}
	ends := map[string]domain.Date{}

	keyFor := func(day domain.Date) (string, domain.Date, domain.Date) {
		switch g {
		case GranularityDay:
			return day.String(), day, day
		case GranularityWeek:
			start := day.StartOfWeek(weekStart)
			return start.String(), start, start.AddDays(6)
		case GranularityMonth:
			return day.MonthKey(), day.StartOfMonth(), day.LastDayOfMonth()
		default:
			start := day.StartOfYear()
			return fmt.Sprintf("%04d", day.Year), start, domain.Date{Year: day.Year, Month: time.December, Day: 31}
		}
	}

	// Pre-seed every bucket in range so gaps render as zero.
	for day := bucketStart(r.From, g, weekStart); !day.After(r.To); day = nextBucket(day, g) {
		key, start, end := keyFor(day)
		if _, ok := buckets[key]; ok {
			continue
		}
		buckets[key] = &agg{games: map[string]struct{}{}}
		order = append(order, key)
		starts[key] = start
		ends[key] = end
	}

	for _, s := range v.sessions {
		if !r.Contains(s.PlayedOn) {
			continue
		}
		key, _, _ := keyFor(s.PlayedOn)
		b := buckets[key]
		if b == nil {
			b = &agg{games: map[string]struct{}{}}
			buckets[key] = b
			order = append(order, key)
			k2, s2, e2 := keyFor(s.PlayedOn)
			_ = k2
			starts[key], ends[key] = s2, e2
		}
		b.seconds += s.DurationSeconds
		b.sessions++
		b.games[s.GameID] = struct{}{}
	}
	sort.Slice(order, func(i, j int) bool { return starts[order[i]].Before(starts[order[j]]) })

	out := make([]Bucket, 0, len(order))
	seen := map[string]bool{}
	for _, key := range order {
		if seen[key] {
			continue
		}
		seen[key] = true
		b := buckets[key]
		games := make([]string, 0, len(b.games))
		for id := range b.games {
			games = append(games, id)
		}
		sort.Strings(games)
		out = append(out, Bucket{
			Key: key, Start: starts[key], End: ends[key],
			Seconds: b.seconds, Sessions: b.sessions,
			Games: games, GameCount: len(games),
		})
	}
	return out, nil
}

func bucketStart(day domain.Date, g Granularity, weekStart time.Weekday) domain.Date {
	switch g {
	case GranularityWeek:
		return day.StartOfWeek(weekStart)
	case GranularityMonth:
		return day.StartOfMonth()
	case GranularityYear:
		return day.StartOfYear()
	default:
		return day
	}
}

func nextBucket(day domain.Date, g Granularity) domain.Date {
	switch g {
	case GranularityWeek:
		return day.AddDays(7)
	case GranularityMonth:
		return day.AddMonths(1)
	case GranularityYear:
		return domain.Date{Year: day.Year + 1, Month: time.January, Day: 1}
	default:
		return day.AddDays(1)
	}
}

func (v view) resolveRange(r domain.DateRange, today domain.Date) domain.DateRange {
	out := r
	if out.From.IsZero() {
		if v.firstPlayedOn() != nil {
			out.From = *v.firstPlayedOn()
		} else {
			out.From = today.AddDays(-29)
		}
	}
	if out.To.IsZero() {
		if v.lastPlayedOn() != nil {
			out.To = *v.lastPlayedOn()
		} else {
			out.To = today
		}
	}
	return out
}

func (v view) firstPlayedOn() *domain.Date {
	var first *domain.Date
	for _, s := range v.sessions {
		if first == nil || s.PlayedOn.Before(*first) {
			d := s.PlayedOn
			first = &d
		}
	}
	return first
}

func (v view) lastPlayedOn() *domain.Date {
	var last *domain.Date
	for _, s := range v.sessions {
		if last == nil || s.PlayedOn.After(*last) {
			d := s.PlayedOn
			last = &d
		}
	}
	return last
}

// HeatmapDay is one calendar cell.
type HeatmapDay struct {
	Date     domain.Date
	Seconds  int64
	Sessions int
}

// Heatmap is a week-by-week calendar grid. Every week has exactly seven days so
// the UI can lay it out without special cases; cells before the range start or
// after the range end are included as zero-valued cells.
type Heatmap struct {
	Start        domain.Date
	End          domain.Date
	Weeks        [][]HeatmapDay
	MaxSeconds   int64
	TotalSeconds int64
}

// Heatmap builds the calendar grid for a bounded range.
func (d Dataset) Heatmap(r domain.DateRange, today domain.Date, weekStart time.Weekday) (Heatmap, error) {
	if r.From.IsZero() || r.To.IsZero() {
		return Heatmap{}, fmt.Errorf("stats: heatmap requires a bounded date range")
	}
	if r.To.Before(r.From) {
		return Heatmap{}, fmt.Errorf("stats: range end is before range start")
	}
	if r.Days() > 1500 {
		return Heatmap{}, fmt.Errorf("stats: heatmap range is too large")
	}
	v := d.view()
	byDay := map[domain.Date]*HeatmapDay{}
	start := r.From.StartOfWeek(weekStart)
	end := r.To.StartOfWeek(weekStart).AddDays(6)
	var maxSeconds int64
	for _, s := range v.sessions {
		if !r.Contains(s.PlayedOn) {
			continue
		}
		cell := byDay[s.PlayedOn]
		if cell == nil {
			cell = &HeatmapDay{Date: s.PlayedOn}
			byDay[s.PlayedOn] = cell
		}
		cell.Seconds += s.DurationSeconds
		cell.Sessions++
		if cell.Seconds > maxSeconds {
			maxSeconds = cell.Seconds
		}
	}
	hm := Heatmap{Start: start, End: end, MaxSeconds: maxSeconds}
	for weekStartDay := start; !weekStartDay.After(end); weekStartDay = weekStartDay.AddDays(7) {
		week := make([]HeatmapDay, 7)
		for i := 0; i < 7; i++ {
			day := weekStartDay.AddDays(i)
			if cell, ok := byDay[day]; ok {
				week[i] = *cell
				hm.TotalSeconds += cell.Seconds
			} else {
				week[i] = HeatmapDay{Date: day}
			}
		}
		hm.Weeks = append(hm.Weeks, week)
	}
	return hm, nil
}

// Streaks describes consecutive-day play.
type Streaks struct {
	Current      int
	CurrentStart *domain.Date
	Longest      int
	LongestStart *domain.Date
	LongestEnd   *domain.Date
}

// Streaks computes the current and longest run of consecutive play days.
//
// The current streak counts back from today when today has a session, or from
// yesterday when it does not, so a streak is not shown as broken merely because
// the user has not played yet today.
func (d Dataset) Streaks(today domain.Date) Streaks {
	v := d.view()
	days := map[int64]struct{}{}
	for _, s := range v.sessions {
		days[s.PlayedOn.UnixDay()] = struct{}{}
	}
	out := Streaks{}
	if len(days) == 0 {
		return out
	}
	sorted := make([]int64, 0, len(days))
	for day := range days {
		sorted = append(sorted, day)
	}
	sort.Slice(sorted, func(i, j int) bool { return sorted[i] < sorted[j] })

	runStart := sorted[0]
	prev := sorted[0]
	consider := func(start, end int64) {
		length := int(end-start) + 1
		if length > out.Longest {
			out.Longest = length
			s, e := domain.DateFromUnixDay(start), domain.DateFromUnixDay(end)
			out.LongestStart, out.LongestEnd = &s, &e
		}
	}
	for _, day := range sorted[1:] {
		if day == prev+1 {
			prev = day
			continue
		}
		consider(runStart, prev)
		runStart, prev = day, day
	}
	consider(runStart, prev)

	todayDay := today.UnixDay()
	anchor := todayDay
	if _, ok := days[anchor]; !ok {
		anchor = todayDay - 1
		if _, ok := days[anchor]; !ok {
			return out
		}
	}
	current := 0
	for day := anchor; ; day-- {
		if _, ok := days[day]; !ok {
			break
		}
		current++
	}
	out.Current = current
	start := domain.DateFromUnixDay(anchor - int64(current) + 1)
	out.CurrentStart = &start
	return out
}

// GameSummary is per-game playtime with the imported/local split kept explicit.
type GameSummary struct {
	GameID          string
	Title           string
	Status          domain.GameStatus
	ImportedSeconds int64
	LocalSeconds    int64
	TotalSeconds    int64
	SessionCount    int
	LastPlayedOn    *domain.Date
	Platforms       []string
	Tags            []string
	Genres          []string
	ReleaseYear     *int
}

// GameSummaries returns every live game, including games with no sessions.
func (d Dataset) GameSummaries() []GameSummary {
	v := d.view()
	out := make([]GameSummary, 0, len(v.games))
	for _, g := range v.games {
		gs := GameSummary{
			GameID:          g.ID,
			Title:           g.Title,
			Status:          g.Status,
			ImportedSeconds: g.ImportedPlaytimeSeconds,
			Platforms:       append([]string(nil), g.PlatformNames...),
			Tags:            append([]string(nil), g.Tags...),
			Genres:          append([]string(nil), g.Genres...),
			ReleaseYear:     g.ReleaseYear,
		}
		for _, s := range v.sessionsByGame[g.ID] {
			gs.LocalSeconds += s.DurationSeconds
			gs.SessionCount++
			if gs.LastPlayedOn == nil || s.PlayedOn.After(*gs.LastPlayedOn) {
				day := s.PlayedOn
				gs.LastPlayedOn = &day
			}
		}
		gs.TotalSeconds = gs.LocalSeconds + gs.ImportedSeconds
		out = append(out, gs)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].TotalSeconds != out[j].TotalSeconds {
			return out[i].TotalSeconds > out[j].TotalSeconds
		}
		if out[i].Title != out[j].Title {
			return out[i].Title < out[j].Title
		}
		return out[i].GameID < out[j].GameID
	})
	return out
}

// Ranking returns the most-played games (imported plus local time).
func (d Dataset) Ranking(limit int) []GameSummary {
	all := d.GameSummaries()
	if limit > 0 && len(all) > limit {
		all = all[:limit]
	}
	return all
}

// RecentlyPlayed returns games ordered by their most recent session.
func (d Dataset) RecentlyPlayed(limit int) []GameSummary {
	all := d.GameSummaries()
	played := make([]GameSummary, 0, len(all))
	for _, gs := range all {
		if gs.LastPlayedOn != nil {
			played = append(played, gs)
		}
	}
	sort.Slice(played, func(i, j int) bool {
		if c := played[i].LastPlayedOn.Compare(*played[j].LastPlayedOn); c != 0 {
			return c > 0
		}
		return played[i].Title < played[j].Title
	})
	if limit > 0 && len(played) > limit {
		played = played[:limit]
	}
	return played
}

// PlatformTotal is one row of the platform ranking.
type PlatformTotal struct {
	Platform        string
	LocalSeconds    int64
	ImportedSeconds int64
	TotalSeconds    int64
	Sessions        int
	Games           int
}

// PlatformRanking attributes each session to the session's platform, falling
// back to the game's first platform. Imported playtime is attributed the same
// way and reported separately so a Steam total never looks like recorded
// session time.
func (d Dataset) PlatformRanking() []PlatformTotal {
	v := d.view()
	totals := map[string]*PlatformTotal{}
	sessionGames := map[string]map[string]struct{}{}
	get := func(name string) *PlatformTotal {
		if name == "" {
			name = UnknownPlatform
		}
		t := totals[name]
		if t == nil {
			t = &PlatformTotal{Platform: name}
			totals[name] = t
			sessionGames[name] = map[string]struct{}{}
		}
		return t
	}
	for _, g := range v.games {
		if g.ImportedPlaytimeSeconds > 0 {
			t := get(primaryPlatform(g))
			t.ImportedSeconds += g.ImportedPlaytimeSeconds
			sessionGames[t.Platform][g.ID] = struct{}{}
		}
	}
	for _, s := range v.sessions {
		name := ""
		if s.PlatformName != nil {
			name = *s.PlatformName
		} else if g := v.games[s.GameID]; g != nil {
			name = primaryPlatform(g)
		}
		t := get(name)
		t.LocalSeconds += s.DurationSeconds
		t.Sessions++
		sessionGames[t.Platform][s.GameID] = struct{}{}
	}
	out := make([]PlatformTotal, 0, len(totals))
	for _, t := range totals {
		t.TotalSeconds = t.LocalSeconds + t.ImportedSeconds
		t.Games = len(sessionGames[t.Platform])
		out = append(out, *t)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].TotalSeconds != out[j].TotalSeconds {
			return out[i].TotalSeconds > out[j].TotalSeconds
		}
		return out[i].Platform < out[j].Platform
	})
	return out
}

func primaryPlatform(g *domain.Game) string {
	if g == nil || len(g.PlatformNames) == 0 {
		return ""
	}
	return g.PlatformNames[0]
}

// Group is a tag/genre/year bucket. Games can appear in several groups (a game
// can carry many tags), so group totals do not sum to the grand total.
type Group struct {
	Key             string
	Label           string
	Seconds         int64
	ImportedSeconds int64
	LocalSeconds    int64
	Sessions        int
	GameCount       int
}

// GroupByTag aggregates playtime per tag.
func (d Dataset) GroupByTag() []Group {
	return d.groupBy(func(g *domain.Game) []string { return g.Tags })
}

// GroupByGenre aggregates playtime per genre.
func (d Dataset) GroupByGenre() []Group {
	return d.groupBy(func(g *domain.Game) []string { return g.Genres })
}

// GroupByReleaseYear aggregates playtime per release year.
func (d Dataset) GroupByReleaseYear() []Group {
	v := d.view()
	totals := map[string]*Group{}
	for _, g := range v.games {
		if g.ReleaseYear == nil {
			continue
		}
		key := fmt.Sprintf("%d", *g.ReleaseYear)
		grp := totals[key]
		if grp == nil {
			grp = &Group{Key: key, Label: key}
			totals[key] = grp
		}
		grp.GameCount++
		grp.ImportedSeconds += g.ImportedPlaytimeSeconds
		for _, s := range v.sessionsByGame[g.ID] {
			grp.LocalSeconds += s.DurationSeconds
			grp.Sessions++
		}
		grp.Seconds = grp.LocalSeconds + grp.ImportedSeconds
	}
	out := make([]Group, 0, len(totals))
	for _, grp := range totals {
		out = append(out, *grp)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Seconds != out[j].Seconds {
			return out[i].Seconds > out[j].Seconds
		}
		return out[i].Key < out[j].Key
	})
	return out
}

func (d Dataset) groupBy(fields func(*domain.Game) []string) []Group {
	v := d.view()
	totals := map[string]*Group{}
	for _, g := range v.games {
		for _, value := range fields(g) {
			key := value
			grp := totals[key]
			if grp == nil {
				grp = &Group{Key: key, Label: key}
				totals[key] = grp
			}
			grp.GameCount++
			grp.ImportedSeconds += g.ImportedPlaytimeSeconds
			for _, s := range v.sessionsByGame[g.ID] {
				grp.LocalSeconds += s.DurationSeconds
				grp.Sessions++
			}
			grp.Seconds = grp.LocalSeconds + grp.ImportedSeconds
		}
	}
	out := make([]Group, 0, len(totals))
	for _, grp := range totals {
		out = append(out, *grp)
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Seconds != out[j].Seconds {
			return out[i].Seconds > out[j].Seconds
		}
		return out[i].Key < out[j].Key
	})
	return out
}

// StatusGroup is one slice of the status distribution.
type StatusGroup struct {
	Status   domain.GameStatus
	Count    int
	Sessions int
	Seconds  int64
}

// StatusDistribution counts games per status in the canonical enum order.
func (d Dataset) StatusDistribution() []StatusGroup {
	v := d.view()
	byStatus := map[domain.GameStatus]*StatusGroup{}
	for _, status := range domain.AllGameStatuses {
		byStatus[status] = &StatusGroup{Status: status}
	}
	for _, g := range v.games {
		grp := byStatus[g.Status]
		if grp == nil {
			continue
		}
		grp.Count++
		grp.Seconds += g.ImportedPlaytimeSeconds
		for _, s := range v.sessionsByGame[g.ID] {
			grp.Sessions++
			grp.Seconds += s.DurationSeconds
		}
	}
	out := make([]StatusGroup, 0, len(domain.AllGameStatuses))
	for _, status := range domain.AllGameStatuses {
		out = append(out, *byStatus[status])
	}
	return out
}

// PeriodTotals summarises a bounded period.
type PeriodTotals struct {
	From            domain.Date
	To              domain.Date
	LocalSeconds    int64
	ImportedSeconds int64
	TotalSeconds    int64
	Sessions        int
	ActiveDays      int
	GamesPlayed     int
	Completed       int
	Added           int
}

// PeriodTotals computes the totals of a period. Imported seconds are only
// included for games created inside the period, because imported playtime has
// no date and cannot be attributed to a specific period. It is returned
// separately so the UI can label it as an estimate rather than a fact.
func (d Dataset) PeriodTotals(r domain.DateRange) PeriodTotals {
	v := d.view()
	out := PeriodTotals{From: r.From, To: r.To}
	days := map[domain.Date]struct{}{}
	played := map[string]struct{}{}
	for _, g := range v.games {
		if r.Contains(domain.DateOf(g.CreatedAt, nil)) {
			out.Added++
			out.ImportedSeconds += g.ImportedPlaytimeSeconds
		}
		if g.Status == domain.StatusCompleted && g.CompletedAt != nil && r.Contains(*g.CompletedAt) {
			out.Completed++
		}
	}
	for _, s := range v.sessions {
		if !r.Contains(s.PlayedOn) {
			continue
		}
		out.LocalSeconds += s.DurationSeconds
		out.Sessions++
		days[s.PlayedOn] = struct{}{}
		played[s.GameID] = struct{}{}
	}
	out.TotalSeconds = out.LocalSeconds + out.ImportedSeconds
	out.ActiveDays = len(days)
	out.GamesPlayed = len(played)
	return out
}

// PeriodComparison contrasts two periods.
type PeriodComparison struct {
	Current        PeriodTotals
	Previous       PeriodTotals
	SecondsDelta   int64
	SessionsDelta  int
	SecondsChange  float64
	SessionsChange float64
}

// ComparePeriods compares two periods; the change ratios are zero when the
// previous period is empty instead of dividing by zero.
func (d Dataset) ComparePeriods(current, previous domain.DateRange) PeriodComparison {
	c := d.PeriodTotals(current)
	p := d.PeriodTotals(previous)
	out := PeriodComparison{
		Current: c, Previous: p,
		SecondsDelta:  c.TotalSeconds - p.TotalSeconds,
		SessionsDelta: c.Sessions - p.Sessions,
	}
	if p.TotalSeconds > 0 {
		out.SecondsChange = float64(out.SecondsDelta) / float64(p.TotalSeconds)
	}
	if p.Sessions > 0 {
		out.SessionsChange = float64(out.SessionsDelta) / float64(p.Sessions)
	}
	return out
}

// BacklogPoint is the backlog count at the end of one bucket.
type BacklogPoint struct {
	Date      domain.Date
	Backlog   int
	Completed int
}

// BacklogSeries reconstructs backlog size over time from recorded dates.
//
// Backlog at a date means: the game's current status is backlog, it existed on
// or before the date, it had not started by then and it was not completed by
// then. Restricting the series to games that are still in backlog avoids
// pretending to know that a game currently marked playing was once waiting.
// A game with no start date counts as never started, which is the honest
// reading of the data the user entered; the series is therefore an estimate and
// the UI labels it as such.
func (d Dataset) BacklogSeries(g Granularity, r domain.DateRange, today domain.Date, weekStart time.Weekday) ([]BacklogPoint, error) {
	if !g.Valid() {
		return nil, fmt.Errorf("stats: unknown granularity %q", g)
	}
	v := d.view()
	r = v.resolveRange(r, today)
	if r.To.Before(r.From) {
		return nil, fmt.Errorf("stats: range end is before range start")
	}
	if r.Days() > 4000 {
		return nil, fmt.Errorf("stats: range of %d days is too large", r.Days())
	}
	out := []BacklogPoint{}
	for cursor := bucketStart(r.From, g, weekStart); !cursor.After(r.To); cursor = nextBucket(cursor, g) {
		ref := cursor
		switch g {
		case GranularityWeek:
			ref = cursor.AddDays(6)
		case GranularityMonth:
			ref = cursor.LastDayOfMonth()
		case GranularityYear:
			ref = domain.Date{Year: cursor.Year, Month: time.December, Day: 31}
		}
		if ref.After(r.To) {
			ref = r.To
		}
		point := BacklogPoint{Date: ref}
		for _, game := range v.games {
			created := domain.DateOf(game.CreatedAt, nil)
			if created.After(ref) {
				continue
			}
			if game.Status != domain.StatusBacklog {
				continue
			}
			if game.StartedAt != nil && !game.StartedAt.After(ref) {
				continue
			}
			if game.CompletedAt != nil && !game.CompletedAt.After(ref) {
				continue
			}
			point.Backlog++
		}
		for _, game := range v.games {
			if game.CompletedAt != nil && !game.CompletedAt.After(ref) {
				point.Completed++
			}
		}
		out = append(out, point)
	}
	return out, nil
}

// EmptyState tells the UI whether to show guidance instead of zeroed charts.
type EmptyState struct {
	NoGames          bool
	NoSessions       bool
	OnlyImported     bool
	CanShowDateStats bool
}

// EmptyState reports which guidance screens are needed.
func (d Dataset) EmptyState() EmptyState {
	v := d.view()
	out := EmptyState{NoGames: len(v.games) == 0, NoSessions: len(v.sessions) == 0}
	if out.NoGames {
		out.CanShowDateStats = false
		return out
	}
	out.OnlyImported = out.NoSessions
	out.CanShowDateStats = !out.NoSessions
	return out
}

// RangeForPeriod returns a bounded range for a named dashboard period.
func RangeForPeriod(period string, today domain.Date) (domain.DateRange, error) {
	switch period {
	case "last7":
		return domain.DateRange{From: today.AddDays(-6), To: today}, nil
	case "last30":
		return domain.DateRange{From: today.AddDays(-29), To: today}, nil
	case "last90":
		return domain.DateRange{From: today.AddDays(-89), To: today}, nil
	case "thisMonth":
		return domain.DateRange{From: today.StartOfMonth(), To: today.LastDayOfMonth()}, nil
	case "lastMonth":
		start := today.StartOfMonth().AddMonths(-1)
		return domain.DateRange{From: start, To: start.LastDayOfMonth()}, nil
	case "thisYear":
		return domain.DateRange{From: today.StartOfYear(), To: domain.Date{Year: today.Year, Month: time.December, Day: 31}}, nil
	case "lastYear":
		start := today.StartOfYear().AddMonths(-12)
		return domain.DateRange{From: start, To: domain.Date{Year: start.Year, Month: time.December, Day: 31}}, nil
	case "all":
		return domain.DateRange{}, nil
	default:
		return domain.DateRange{}, fmt.Errorf("stats: unknown period %q", period)
	}
}

// PreviousPeriod returns the comparison range for r.
//
// A full calendar month compares with the previous calendar month and a full
// calendar year with the previous year, because "this month vs last month" must
// not compare 31 days against 28. Any other range is compared with the equally
// long range immediately before it.
func PreviousPeriod(r domain.DateRange) (domain.DateRange, error) {
	if r.From.IsZero() || r.To.IsZero() {
		return domain.DateRange{}, fmt.Errorf("stats: previous period requires a bounded range")
	}
	if r.From.String() == r.From.StartOfMonth().String() && r.To.String() == r.From.LastDayOfMonth().String() {
		start := r.From.AddMonths(-1)
		return domain.DateRange{From: start, To: start.LastDayOfMonth()}, nil
	}
	if r.From.String() == r.From.StartOfYear().String() && r.To.String() == (domain.Date{Year: r.From.Year, Month: time.December, Day: 31}).String() {
		start := domain.Date{Year: r.From.Year - 1, Month: time.January, Day: 1}
		return domain.DateRange{From: start, To: domain.Date{Year: start.Year, Month: time.December, Day: 31}}, nil
	}
	length := int64(r.To.UnixDay()-r.From.UnixDay()) + 1
	to := r.From.AddDays(-1)
	from := to.AddDays(-int(length) + 1)
	return domain.DateRange{From: from, To: to}, nil
}
