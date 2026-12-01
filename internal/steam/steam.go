// Package steam is the reference implementation of the Steam import mapping.
//
// It mirrors what the macOS and HarmonyOS clients do: parse the two Web API
// responses, derive the fields Veyora stores, and decide what a re-import may
// touch. It never talks to the network and never sees credentials.
//
// Contract: contracts/steam/import-mapping.md
package steam

import (
	"encoding/json"
	"fmt"
	"regexp"
	"strconv"
	"strings"

	"github.com/sseaan/Veyora/internal/domain"
)

// CDN is the store CDN prefix used to derive artwork URLs from an app id.
const CDN = "https://cdn.cloudflare.steamstatic.com/steam/apps"

// Platform is the value written into Game.PlatformNames for imported games.
const Platform = "Steam"

// OwnedGame is one entry of IPlayerService/GetOwnedGames.
type OwnedGame struct {
	AppID             int    `json:"appid"`
	Name              string `json:"name"`
	PlaytimeForever   int    `json:"playtime_forever"`
	PlaytimeTwoWeeks  int    `json:"playtime_2weeks"`
	RTimeLastPlayed   int64  `json:"rtime_last_played"`
	ImgIconURL        string `json:"img_icon_url"`
	HasCommunityStats bool   `json:"has_community_visible_stats"`
}

// OwnedGamesResponse is the wire envelope. `GameCount` is a pointer so "missing"
// (private profile) is distinguishable from "zero games".
type OwnedGamesResponse struct {
	Response struct {
		GameCount *int        `json:"game_count"`
		Games     []OwnedGame `json:"games"`
	} `json:"response"`
}

// PlayerSummary is the subset of GetPlayerSummaries the client displays.
type PlayerSummary struct {
	SteamID     string `json:"steamid"`
	PersonaName string `json:"personaname"`
	AvatarURL   string `json:"avatarfull"`
	ProfileURL  string `json:"profileurl"`
}

// PlayersResponse is the GetPlayerSummaries envelope.
type PlayersResponse struct {
	Response struct {
		Players []PlayerSummary `json:"players"`
	} `json:"response"`
}

// Genre is one appdetails genre entry.
type Genre struct {
	ID          string `json:"id"`
	Description string `json:"description"`
}

// AppDetails is the subset of store appdetails Veyora uses.
type AppDetails struct {
	Type        string  `json:"type"`
	Name        string  `json:"name"`
	HeaderImage string  `json:"header_image"`
	Genres      []Genre `json:"genres"`
	ReleaseDate struct {
		ComingSoon bool   `json:"coming_soon"`
		Date       string `json:"date"`
	} `json:"release_date"`
}

// AppDetailsResponse maps an app id to its store payload.
type AppDetailsResponse map[string]struct {
	Success bool        `json:"success"`
	Data    *AppDetails `json:"data"`
}

// ErrPrivateProfile is returned when the owned-games response has no
// `game_count`, which is what Steam returns for a private profile.
var ErrPrivateProfile = fmt.Errorf("steam: profile is private or inaccessible")

// ParseOwnedGames decodes a GetOwnedGames response.
func ParseOwnedGames(raw []byte) (OwnedGamesResponse, error) {
	var response OwnedGamesResponse
	if err := json.Unmarshal(raw, &response); err != nil {
		return OwnedGamesResponse{}, fmt.Errorf("steam: invalid owned-games response: %w", err)
	}
	return response, nil
}

// Games returns the owned games, distinguishing a private profile from an empty
// library.
func (r OwnedGamesResponse) Games() ([]OwnedGame, error) {
	if r.Response.GameCount == nil {
		return nil, ErrPrivateProfile
	}
	games := r.Response.Games
	if games == nil {
		games = []OwnedGame{}
	}
	return games, nil
}

// ParsePlayer decodes a GetPlayerSummaries response and returns the first player.
func ParsePlayer(raw []byte) (PlayerSummary, error) {
	var response PlayersResponse
	if err := json.Unmarshal(raw, &response); err != nil {
		return PlayerSummary{}, fmt.Errorf("steam: invalid players response: %w", err)
	}
	if len(response.Response.Players) == 0 {
		return PlayerSummary{}, fmt.Errorf("steam: no player returned")
	}
	return response.Response.Players[0], nil
}

// ParseAppDetails decodes a store appdetails response for one app id.
func ParseAppDetails(appID string, raw []byte) (*AppDetails, error) {
	var response AppDetailsResponse
	if err := json.Unmarshal(raw, &response); err != nil {
		return nil, fmt.Errorf("steam: invalid appdetails response: %w", err)
	}
	entry, ok := response[appID]
	if !ok || !entry.Success || entry.Data == nil {
		return nil, fmt.Errorf("steam: appdetails unavailable for %s", appID)
	}
	return entry.Data, nil
}

// CoverURL derives the wide header artwork URL for an app id.
func CoverURL(appID int) string {
	return fmt.Sprintf("%s/%d/header.jpg", CDN, appID)
}

// Imported is the normalized game record derived from an owned game.
type Imported struct {
	AppID           string
	Title           string
	TitleFallback   bool
	CoverURL        string
	PlatformNames   []string
	PlaytimeSeconds int64
	RecentTwoWeeks  int64
}

// ImportedGame maps an owned game to the fields Veyora stores.
func ImportedGame(game OwnedGame) Imported {
	title := strings.TrimSpace(game.Name)
	fallback := false
	if title == "" {
		title = fmt.Sprintf("App %d", game.AppID)
		fallback = true
	}
	return Imported{
		AppID:           strconv.Itoa(game.AppID),
		Title:           title,
		TitleFallback:   fallback,
		CoverURL:        CoverURL(game.AppID),
		PlatformNames:   []string{Platform},
		PlaytimeSeconds: int64(game.PlaytimeForever) * 60,
		RecentTwoWeeks:  int64(game.PlaytimeTwoWeeks) * 60,
	}
}

// Existing is the local state the merge decision needs. `TitleAtImport` is the
// local per-device marker column; empty means "unknown".
type Existing struct {
	ID                      string
	Title                   string
	TitleAtImport           string
	CoverURL                string
	PlatformNames           []string
	ImportedPlaytimeSeconds int64
	Deleted                 bool
}

// Action is the outcome of a merge decision.
type Action string

const (
	ActionCreate    Action = "create"
	ActionUpdate    Action = "update"
	ActionUnchanged Action = "unchanged"
	ActionSkip      Action = "skip"
)

// Reasons for skipped or unchanged entries.
const (
	ReasonDeletedLocally = "deleted_locally"
	ReasonNoChanges      = "no_changes"
)

// Decision lists exactly which import-owned fields may be written. User-owned
// fields (status, rating, tags, notes, dates, artwork overrides) never appear.
type Decision struct {
	Action                  Action
	Reason                  string
	GameID                  string
	Title                   string
	SetTitle                bool
	CoverURL                string
	SetCover                bool
	PlatformNames           []string
	SetPlatforms            bool
	ImportedPlaytimeSeconds int64
	SetPlaytime             bool
}

// Decide compares the imported record with the local one.
func Decide(existing *Existing, imported Imported) Decision {
	if existing == nil {
		return Decision{
			Action:                  ActionCreate,
			Title:                   imported.Title,
			SetTitle:                true,
			CoverURL:                imported.CoverURL,
			SetCover:                true,
			PlatformNames:           imported.PlatformNames,
			SetPlatforms:            true,
			ImportedPlaytimeSeconds: imported.PlaytimeSeconds,
			SetPlaytime:             true,
		}
	}
	if existing.Deleted {
		return Decision{Action: ActionSkip, Reason: ReasonDeletedLocally, GameID: existing.ID}
	}

	decision := Decision{Action: ActionUnchanged, GameID: existing.ID, Reason: ReasonNoChanges}
	// The title is only refreshed when the last import wrote it and nobody has
	// edited it since. An absent marker means "unknown" and is protected.
	if existing.TitleAtImport != "" &&
		existing.Title == existing.TitleAtImport &&
		imported.Title != existing.Title {
		decision.Title = imported.Title
		decision.SetTitle = true
	}
	if imported.CoverURL != "" && imported.CoverURL != existing.CoverURL {
		decision.CoverURL = imported.CoverURL
		decision.SetCover = true
	}
	if imported.PlaytimeSeconds != existing.ImportedPlaytimeSeconds {
		decision.ImportedPlaytimeSeconds = imported.PlaytimeSeconds
		decision.SetPlaytime = true
	}
	if !containsFold(existing.PlatformNames, Platform) {
		merged := append([]string{Platform}, existing.PlatformNames...)
		decision.PlatformNames = dedupe(merged)
		decision.SetPlatforms = true
	}

	if decision.SetTitle || decision.SetCover || decision.SetPlaytime || decision.SetPlatforms {
		decision.Action = ActionUpdate
		decision.Reason = ""
	}
	return decision
}

// Metadata is the on-demand store metadata subset.
type Metadata struct {
	Genres      []string
	ReleaseYear *int
	CoverURL    string
	Type        string
}

// MetadataFromDetails extracts metadata from a store payload.
func MetadataFromDetails(details *AppDetails) Metadata {
	genres := make([]string, 0, len(details.Genres))
	for _, genre := range details.Genres {
		if strings.TrimSpace(genre.Description) != "" {
			genres = append(genres, genre.Description)
		}
	}
	year, _ := ReleaseYearFromDate(details.ReleaseDate.Date)
	var releaseYear *int
	if year != 0 {
		releaseYear = &year
	}
	return Metadata{
		Genres:      dedupe(genres),
		ReleaseYear: releaseYear,
		CoverURL:    strings.TrimSpace(details.HeaderImage),
		Type:        details.Type,
	}
}

var yearPattern = regexp.MustCompile(`(19[5-9]\d|20\d{2}|21\d{2}|2200)`)

// ReleaseYearFromDate extracts a year from Steam's localized release strings,
// e.g. "17 Sep, 2020", "2020 年 9 月 17 日" or "2020".
func ReleaseYearFromDate(date string) (int, bool) {
	match := yearPattern.FindString(date)
	if match == "" {
		return 0, false
	}
	year, err := strconv.Atoi(match)
	if err != nil || year < 1950 || year > 2200 {
		return 0, false
	}
	return year, true
}

// MetadataUpdate is the subset of metadata that actually changes.
type MetadataUpdate struct {
	Genres      []string
	SetGenres   bool
	ReleaseYear *int
	SetRelease  bool
	CoverURL    string
	SetCover    bool
	Changed     bool
}

// MergeMetadata keeps existing values when the store has nothing useful.
func MergeMetadata(existingGenres []string, existingYear *int, existingCover string, meta Metadata) MetadataUpdate {
	update := MetadataUpdate{}
	if len(meta.Genres) > 0 && !equalStrings(existingGenres, meta.Genres) {
		update.Genres = meta.Genres
		update.SetGenres = true
	}
	if meta.ReleaseYear != nil && (existingYear == nil || *existingYear != *meta.ReleaseYear) {
		update.ReleaseYear = meta.ReleaseYear
		update.SetRelease = true
	}
	if meta.CoverURL != "" && meta.CoverURL != existingCover {
		update.CoverURL = meta.CoverURL
		update.SetCover = true
	}
	update.Changed = update.SetGenres || update.SetRelease || update.SetCover
	return update
}

// GameSource returns the source value used by imported games.
func GameSource() domain.GameSource { return domain.SourceSteam }

func containsFold(values []string, want string) bool {
	for _, value := range values {
		if strings.EqualFold(strings.TrimSpace(value), want) {
			return true
		}
	}
	return false
}

func dedupe(values []string) []string {
	seen := map[string]bool{}
	result := []string{}
	for _, value := range values {
		trimmed := strings.TrimSpace(value)
		if trimmed == "" || seen[trimmed] {
			continue
		}
		seen[trimmed] = true
		result = append(result, trimmed)
	}
	return result
}

func equalStrings(left, right []string) bool {
	if len(left) != len(right) {
		return false
	}
	for i := range left {
		if left[i] != right[i] {
			return false
		}
	}
	return true
}
