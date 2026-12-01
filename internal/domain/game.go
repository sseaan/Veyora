package domain

import (
	"bytes"
	"encoding/json"
	"fmt"
	"math"
	"strings"
	"time"
	"unicode"
)

// GameSource identifies where a game record came from. The pair
// (source, sourceGameId) is the stable dedupe key for imported games.
type GameSource string

const (
	SourceLocal GameSource = "local"
	SourceSteam GameSource = "steam"
)

// Valid reports whether the source is known.
func (s GameSource) Valid() bool { return s == SourceLocal || s == SourceSteam }

// GameStatus is the user-visible lifecycle state of a game. Imported games
// always start as StatusBacklog, even when Steam already reports playtime:
// playtime is evidence that a game was launched, not that the user considers it
// finished.
type GameStatus string

const (
	StatusBacklog   GameStatus = "backlog"
	StatusPlaying   GameStatus = "playing"
	StatusCompleted GameStatus = "completed"
	StatusPaused    GameStatus = "paused"
	StatusDropped   GameStatus = "dropped"
)

// AllGameStatuses lists the supported statuses in display order.
var AllGameStatuses = []GameStatus{
	StatusBacklog, StatusPlaying, StatusCompleted, StatusPaused, StatusDropped,
}

// Valid reports whether the status is known.
func (s GameStatus) Valid() bool {
	switch s {
	case StatusBacklog, StatusPlaying, StatusCompleted, StatusPaused, StatusDropped:
		return true
	}
	return false
}

// Game is the full materialized game record, including sync metadata. The same
// JSON shape is used for change payloads, snapshots and fixtures.
type Game struct {
	ID              string     `json:"id"`
	Source          GameSource `json:"source"`
	SourceGameID    *string    `json:"sourceGameId"`
	Title           string     `json:"title"`
	NormalizedTitle string     `json:"normalizedTitle"`
	// CoverURL is the artwork supplied by the import source (Steam). The
	// Artwork* fields below are user choices and take precedence over it.
	CoverURL    *string `json:"coverURL"`
	CoverArtURL *string `json:"coverArtURL"`
	HeroArtURL  *string `json:"heroArtURL"`
	// ArtworkAttribution names the provider and author, e.g.
	// "SteamGridDB · someartist". ArtworkSourceURL points at the asset page.
	ArtworkAttribution *string    `json:"artworkAttribution"`
	ArtworkSourceURL   *string    `json:"artworkSourceURL"`
	PlatformNames      []string   `json:"platformNames"`
	Status             GameStatus `json:"status"`
	// Rating is 0..10 in half steps. Null means unrated.
	Rating      *float64 `json:"rating"`
	Tags        []string `json:"tags"`
	Genres      []string `json:"genres"`
	ReleaseYear *int     `json:"releaseYear"`
	StartedAt   *Date    `json:"startedAt"`
	CompletedAt *Date    `json:"completedAt"`
	// Notes is free-form user text about the game as a whole; session notes
	// live on PlaySession. Imports never write this field.
	Notes *string `json:"notes"`
	// ImportedPlaytimeSeconds is playtime reported by a platform import. It is
	// kept separate from locally recorded sessions so that date-based
	// statistics never invent a play date.
	ImportedPlaytimeSeconds int64         `json:"importedPlaytimeSeconds"`
	CreatedAt               time.Time     `json:"createdAt"`
	UpdatedAt               time.Time     `json:"updatedAt"`
	DeletedAt               *time.Time    `json:"deletedAt"`
	FieldVersions           FieldVersions `json:"fieldVersions"`
}

// GameFieldNames lists every mutable field that can appear in a change payload.
var GameFieldNames = []string{
	"source", "sourceGameId", "title", "normalizedTitle", "coverURL",
	"coverArtURL", "heroArtURL", "artworkAttribution", "artworkSourceURL",
	"platformNames", "status", "rating", "tags", "genres", "releaseYear",
	"startedAt", "completedAt", "notes", "importedPlaytimeSeconds", "deletedAt",
}

// IsDeleted reports whether the record is tombstoned.
func (g *Game) IsDeleted() bool { return g != nil && g.DeletedAt != nil }

// DedupeKey returns the stable import identity, or "" for local games.
func (g *Game) DedupeKey() string {
	if g.Source == SourceLocal || g.SourceGameID == nil || *g.SourceGameID == "" {
		return ""
	}
	return string(g.Source) + ":" + *g.SourceGameID
}

// Validate enforces the invariants from the plan. Every failure names the
// field so the UI can highlight it and the sync server can return a stable
// error code.
func (g *Game) Validate() error {
	if _, err := NormalizeUUID(g.ID); err != nil {
		return fmt.Errorf("id: %w", err)
	}
	if !g.Source.Valid() {
		return fmt.Errorf("source: unknown value %q", g.Source)
	}
	if g.Source == SourceSteam && (g.SourceGameID == nil || strings.TrimSpace(*g.SourceGameID) == "") {
		return fmt.Errorf("sourceGameId: required for steam games")
	}
	if g.Source == SourceLocal && g.SourceGameID != nil && *g.SourceGameID != "" {
		return fmt.Errorf("sourceGameId: local games cannot carry a platform id")
	}
	if err := ValidateTitle(g.Title); err != nil {
		return err
	}
	if g.NormalizedTitle != NormalizeTitle(g.Title) {
		return fmt.Errorf("normalizedTitle: must equal the normalized form of title")
	}
	for name, url := range map[string]*string{
		"coverURL": g.CoverURL, "coverArtURL": g.CoverArtURL,
		"heroArtURL": g.HeroArtURL, "artworkSourceURL": g.ArtworkSourceURL,
	} {
		if url == nil {
			continue
		}
		if len(*url) > 2048 {
			return fmt.Errorf("%s: too long", name)
		}
		if !strings.HasPrefix(*url, "https://") && !strings.HasPrefix(*url, "http://") {
			return fmt.Errorf("%s: must be an http(s) URL", name)
		}
	}
	if g.ArtworkAttribution != nil && len([]rune(*g.ArtworkAttribution)) > 200 {
		return fmt.Errorf("artworkAttribution: must be at most 200 characters")
	}
	if !g.Status.Valid() {
		return fmt.Errorf("status: unknown value %q", g.Status)
	}
	if err := ValidateRating(g.Rating); err != nil {
		return err
	}
	if err := validateTagList("tags", g.Tags); err != nil {
		return err
	}
	if err := validateTagList("genres", g.Genres); err != nil {
		return err
	}
	if g.ReleaseYear != nil && (*g.ReleaseYear < 1950 || *g.ReleaseYear > 2200) {
		return fmt.Errorf("releaseYear: must be between 1950 and 2200")
	}
	if g.StartedAt != nil && !g.StartedAt.Valid() {
		return fmt.Errorf("startedAt: invalid date")
	}
	if g.CompletedAt != nil && !g.CompletedAt.Valid() {
		return fmt.Errorf("completedAt: invalid date")
	}
	if g.StartedAt != nil && g.CompletedAt != nil && g.CompletedAt.Before(*g.StartedAt) {
		return fmt.Errorf("completedAt: cannot be before startedAt")
	}
	if g.Status == StatusCompleted && g.CompletedAt == nil {
		return fmt.Errorf("completedAt: required when status is completed")
	}
	if g.Notes != nil {
		if len([]rune(*g.Notes)) > 5000 {
			return fmt.Errorf("notes: must be at most 5000 characters")
		}
		if strings.ContainsFunc(*g.Notes, isControlRune) {
			return fmt.Errorf("notes: must not contain control characters")
		}
	}
	if g.ImportedPlaytimeSeconds < 0 {
		return fmt.Errorf("importedPlaytimeSeconds: must not be negative")
	}
	if g.ImportedPlaytimeSeconds > 0 && g.Source != SourceSteam {
		return fmt.Errorf("importedPlaytimeSeconds: only platform imports may set imported playtime")
	}
	if g.CreatedAt.IsZero() {
		return fmt.Errorf("createdAt: required")
	}
	if g.UpdatedAt.Before(g.CreatedAt) {
		return fmt.Errorf("updatedAt: cannot be before createdAt")
	}
	if len(g.PlatformNames) == 0 {
		return fmt.Errorf("platformNames: at least one platform is required")
	}
	for _, p := range g.PlatformNames {
		if strings.TrimSpace(p) == "" {
			return fmt.Errorf("platformNames: entries must not be blank")
		}
	}
	for field, stamp := range g.FieldVersions {
		if err := stamp.Validate(); err != nil {
			return fmt.Errorf("fieldVersions.%s: %w", field, err)
		}
		// Unknown field names belong to a newer schema and are preserved
		// verbatim, so they are not an error here.
	}
	return nil
}

// TotalPlaytimeSeconds is imported playtime plus locally recorded sessions.
// The caller supplies the local session total so this stays a pure function.
func (g *Game) TotalPlaytimeSeconds(localSessionSeconds int64) int64 {
	if g == nil {
		return 0
	}
	if localSessionSeconds < 0 {
		localSessionSeconds = 0
	}
	return g.ImportedPlaytimeSeconds + localSessionSeconds
}

// ValidateTitle checks the display title constraints shared by both clients.
func ValidateTitle(title string) error {
	trimmed := strings.TrimSpace(title)
	if trimmed == "" {
		return fmt.Errorf("title: required")
	}
	if len([]rune(trimmed)) > 300 {
		return fmt.Errorf("title: must be at most 300 characters")
	}
	if strings.ContainsFunc(trimmed, isControlRune) {
		return fmt.Errorf("title: must not contain control characters")
	}
	return nil
}

// ValidateRating enforces the 0..10 half-step scale.
func ValidateRating(r *float64) error {
	if r == nil {
		return nil
	}
	if math.IsNaN(*r) || math.IsInf(*r, 0) {
		return fmt.Errorf("rating: must be a finite number")
	}
	if *r < 0 || *r > 10 {
		return fmt.Errorf("rating: must be between 0 and 10")
	}
	if math.Abs(*r*2-math.Round(*r*2)) > 1e-9 {
		return fmt.Errorf("rating: must be a multiple of 0.5")
	}
	return nil
}

// NormalizeTitle produces the search/dedupe key for a title.
//
// The rule is intentionally simple so Swift and ArkTS can reproduce it exactly:
// trim, Unicode lowercase, then collapse every run of whitespace to one ASCII
// space. Diacritics are preserved; fuzzy searching happens at query time on top
// of this key.
func NormalizeTitle(title string) string {
	lowered := strings.ToLower(strings.TrimSpace(title))
	var sb strings.Builder
	sb.Grow(len(lowered))
	space := false
	for _, r := range lowered {
		if unicode.IsSpace(r) {
			space = true
			continue
		}
		if space && sb.Len() > 0 {
			sb.WriteByte(' ')
		}
		space = false
		sb.WriteRune(r)
	}
	return sb.String()
}

// DedupePlatformNames trims, drops blanks and removes case-insensitive
// duplicates while preserving first-seen order.
func DedupePlatformNames(names []string) []string {
	seen := map[string]struct{}{}
	out := make([]string, 0, len(names))
	for _, name := range names {
		trimmed := strings.TrimSpace(name)
		if trimmed == "" {
			continue
		}
		key := strings.ToLower(trimmed)
		if _, ok := seen[key]; ok {
			continue
		}
		seen[key] = struct{}{}
		out = append(out, trimmed)
	}
	return out
}

// SortedTags returns tags deduplicated and sorted, which is the canonical form
// stored after edits and imports.
func SortedTags(tags []string) []string {
	seen := map[string]struct{}{}
	out := make([]string, 0, len(tags))
	for _, tag := range tags {
		trimmed := strings.TrimSpace(tag)
		if trimmed == "" {
			continue
		}
		if _, ok := seen[trimmed]; ok {
			continue
		}
		seen[trimmed] = struct{}{}
		out = append(out, trimmed)
	}
	return out
}

// GameFromJSON decodes a full game record and validates it.
func GameFromJSON(data []byte) (*Game, error) {
	var g Game
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&g); err != nil {
		return nil, fmt.Errorf("game: %w", err)
	}
	normalizeGameCollections(&g)
	if err := g.Validate(); err != nil {
		return nil, err
	}
	return &g, nil
}

// normalizeGameCollections replaces nil slices with empty ones so JSON output
// is stable ([], not null) across platforms.
func normalizeGameCollections(g *Game) {
	if g.PlatformNames == nil {
		g.PlatformNames = []string{}
	}
	if g.Tags == nil {
		g.Tags = []string{}
	}
	if g.Genres == nil {
		g.Genres = []string{}
	}
	if g.FieldVersions == nil {
		g.FieldVersions = FieldVersions{}
	}
}

func validateTagList(field string, values []string) error {
	if len(values) > 64 {
		return fmt.Errorf("%s: at most 64 entries", field)
	}
	for _, v := range values {
		if strings.TrimSpace(v) == "" {
			return fmt.Errorf("%s: entries must not be blank", field)
		}
		if len([]rune(v)) > 64 {
			return fmt.Errorf("%s: entries must be at most 64 characters", field)
		}
	}
	return nil
}

func isControlRune(r rune) bool {
	return unicode.IsControl(r) && r != '\t'
}

func containsString(list []string, want string) bool {
	for _, v := range list {
		if v == want {
			return true
		}
	}
	return false
}
