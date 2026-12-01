package steam_test

import (
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/sseaan/Veyora/internal/steam"
)

func fixture(t *testing.T, name string) []byte {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join("..", "..", "tests", "fixtures", "steam", name))
	if err != nil {
		t.Fatalf("read fixture %s: %v", name, err)
	}
	return raw
}

func TestParseOwnedGamesFixture(t *testing.T) {
	response, err := steam.ParseOwnedGames(fixture(t, "owned-games.json"))
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	games, err := response.Games()
	if err != nil {
		t.Fatalf("games: %v", err)
	}
	if len(games) != 4 {
		t.Fatalf("games = %d, want 4", len(games))
	}
	if games[0].AppID != 1145360 || games[0].PlaytimeForever != 1234 {
		t.Fatalf("first game = %+v", games[0])
	}
}

func TestPrivateProfileAndEmptyLibrary(t *testing.T) {
	private, err := steam.ParseOwnedGames([]byte(`{"response":{}}`))
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if _, err := private.Games(); !errors.Is(err, steam.ErrPrivateProfile) {
		t.Fatalf("expected ErrPrivateProfile, got %v", err)
	}

	empty, err := steam.ParseOwnedGames([]byte(`{"response":{"game_count":0}}`))
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	games, err := empty.Games()
	if err != nil {
		t.Fatalf("empty library should not be an error: %v", err)
	}
	if len(games) != 0 {
		t.Fatalf("games = %d", len(games))
	}
}

func TestImportedGameMapping(t *testing.T) {
	imported := steam.ImportedGame(steam.OwnedGame{
		AppID:            1145360,
		Name:             "Hades",
		PlaytimeForever:  1234,
		PlaytimeTwoWeeks: 60,
	})
	if imported.Title != "Hades" || imported.TitleFallback {
		t.Fatalf("title = %q fallback=%v", imported.Title, imported.TitleFallback)
	}
	if imported.AppID != "1145360" {
		t.Fatalf("app id = %q", imported.AppID)
	}
	if imported.PlaytimeSeconds != 74040 {
		t.Fatalf("seconds = %d", imported.PlaytimeSeconds)
	}
	if imported.RecentTwoWeeks != 3600 {
		t.Fatalf("recent = %d", imported.RecentTwoWeeks)
	}
	if imported.CoverURL != "https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg" {
		t.Fatalf("cover = %q", imported.CoverURL)
	}
	if len(imported.PlatformNames) != 1 || imported.PlatformNames[0] != "Steam" {
		t.Fatalf("platforms = %v", imported.PlatformNames)
	}

	fallback := steam.ImportedGame(steam.OwnedGame{AppID: 391540})
	if fallback.Title != "App 391540" || !fallback.TitleFallback {
		t.Fatalf("fallback = %q %v", fallback.Title, fallback.TitleFallback)
	}
}

func TestPlayerSummaryFixture(t *testing.T) {
	player, err := steam.ParsePlayer(fixture(t, "player-summary.json"))
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	if player.SteamID != "76561198000000001" || player.PersonaName != "Sean" {
		t.Fatalf("player = %+v", player)
	}
}

func TestAppDetailsFixture(t *testing.T) {
	raw := fixture(t, "appdetails.json")
	details, err := steam.ParseAppDetails("1145360", raw)
	if err != nil {
		t.Fatalf("parse: %v", err)
	}
	meta := steam.MetadataFromDetails(details)
	if len(meta.Genres) != 2 || meta.Genres[0] != "Action" || meta.Genres[1] != "Adventure" {
		t.Fatalf("genres = %v", meta.Genres)
	}
	if meta.ReleaseYear == nil || *meta.ReleaseYear != 2020 {
		t.Fatalf("year = %v", meta.ReleaseYear)
	}
	if meta.CoverURL == "" || meta.Type != "game" {
		t.Fatalf("meta = %+v", meta)
	}

	if _, err := steam.ParseAppDetails("999999", raw); err == nil {
		t.Fatal("expected failure entry to be rejected")
	}
	if _, err := steam.ParseAppDetails("391540", raw); err != nil {
		t.Fatalf("localized entry: %v", err)
	}
}

func TestReleaseYearFromDate(t *testing.T) {
	cases := []struct {
		date string
		year int
		ok   bool
	}{
		{"17 Sep, 2020", 2020, true},
		{"2015 年 9 月 15 日", 2015, true},
		{"2020", 2020, true},
		{"Coming soon", 0, false},
		{"", 0, false},
		{"14 Feb, 1899", 0, false},
		{"14 Feb, 2201", 0, false},
	}
	for _, tc := range cases {
		year, ok := steam.ReleaseYearFromDate(tc.date)
		if ok != tc.ok || year != tc.year {
			t.Fatalf("ReleaseYearFromDate(%q) = %d,%v want %d,%v", tc.date, year, ok, tc.year, tc.ok)
		}
	}
}

type metadataFixture struct {
	Cases []struct {
		Name           string          `json:"name"`
		AppID          string          `json:"appId"`
		Details        json.RawMessage `json:"details"`
		ExistingGenres []string        `json:"existingGenres"`
		ExistingYear   *int            `json:"existingYear"`
		ExistingCover  string          `json:"existingCover"`
		ExpectedGenres []string        `json:"expectedGenres"`
		ExpectedYear   *int            `json:"expectedYear"`
		ExpectedCover  string          `json:"expectedCover"`
		ExpectedChange bool            `json:"expectedChanged"`
	} `json:"cases"`
}

func TestMetadataFixture(t *testing.T) {
	var fixtureData metadataFixture
	if err := json.Unmarshal(fixture(t, "metadata.json"), &fixtureData); err != nil {
		t.Fatalf("decode: %v", err)
	}
	for _, tc := range fixtureData.Cases {
		wrapper := map[string]json.RawMessage{tc.AppID: tc.Details}
		raw, err := json.Marshal(wrapper)
		if err != nil {
			t.Fatalf("%s: %v", tc.Name, err)
		}
		details, err := steam.ParseAppDetails(tc.AppID, raw)
		if err != nil {
			t.Fatalf("%s: %v", tc.Name, err)
		}
		meta := steam.MetadataFromDetails(details)
		update := steam.MergeMetadata(tc.ExistingGenres, tc.ExistingYear, tc.ExistingCover, meta)

		genres := tc.ExistingGenres
		if update.SetGenres {
			genres = update.Genres
		}
		year := tc.ExistingYear
		if update.SetRelease {
			year = update.ReleaseYear
		}
		cover := tc.ExistingCover
		if update.SetCover {
			cover = update.CoverURL
		}
		if !equalStrings(genres, tc.ExpectedGenres) {
			t.Fatalf("%s: genres = %v want %v", tc.Name, genres, tc.ExpectedGenres)
		}
		if !equalYear(year, tc.ExpectedYear) {
			t.Fatalf("%s: year = %v want %v", tc.Name, year, tc.ExpectedYear)
		}
		if cover != tc.ExpectedCover {
			t.Fatalf("%s: cover = %q want %q", tc.Name, cover, tc.ExpectedCover)
		}
		if update.Changed != tc.ExpectedChange {
			t.Fatalf("%s: changed = %v want %v", tc.Name, update.Changed, tc.ExpectedChange)
		}
	}
}

type decisionFixture struct {
	Cases []struct {
		Name     string `json:"name"`
		Existing *struct {
			ID                      string   `json:"id"`
			Title                   string   `json:"title"`
			TitleAtImport           string   `json:"titleAtImport"`
			CoverURL                string   `json:"coverURL"`
			PlatformNames           []string `json:"platformNames"`
			ImportedPlaytimeSeconds int64    `json:"importedPlaytimeSeconds"`
			Deleted                 bool     `json:"deleted"`
		} `json:"existing"`
		Imported struct {
			AppID           string   `json:"appId"`
			Title           string   `json:"title"`
			CoverURL        string   `json:"coverURL"`
			PlatformNames   []string `json:"platformNames"`
			PlaytimeSeconds int64    `json:"playtimeSeconds"`
		} `json:"imported"`
		Expected struct {
			Action        string   `json:"action"`
			Reason        string   `json:"reason"`
			SetTitle      bool     `json:"setTitle"`
			SetCover      bool     `json:"setCover"`
			SetPlaytime   bool     `json:"setPlaytime"`
			SetPlatforms  bool     `json:"setPlatforms"`
			Title         string   `json:"title"`
			PlatformNames []string `json:"platformNames"`
		} `json:"expected"`
	} `json:"cases"`
}

func TestDecisionFixture(t *testing.T) {
	var fixtureData decisionFixture
	if err := json.Unmarshal(fixture(t, "decisions.json"), &fixtureData); err != nil {
		t.Fatalf("decode: %v", err)
	}
	for _, tc := range fixtureData.Cases {
		var existing *steam.Existing
		if tc.Existing != nil {
			existing = &steam.Existing{
				ID:                      tc.Existing.ID,
				Title:                   tc.Existing.Title,
				TitleAtImport:           tc.Existing.TitleAtImport,
				CoverURL:                tc.Existing.CoverURL,
				PlatformNames:           tc.Existing.PlatformNames,
				ImportedPlaytimeSeconds: tc.Existing.ImportedPlaytimeSeconds,
				Deleted:                 tc.Existing.Deleted,
			}
		}
		imported := steam.Imported{
			AppID:           tc.Imported.AppID,
			Title:           tc.Imported.Title,
			CoverURL:        tc.Imported.CoverURL,
			PlatformNames:   tc.Imported.PlatformNames,
			PlaytimeSeconds: tc.Imported.PlaytimeSeconds,
		}
		decision := steam.Decide(existing, imported)

		if string(decision.Action) != tc.Expected.Action {
			t.Fatalf("%s: action = %s want %s", tc.Name, decision.Action, tc.Expected.Action)
		}
		if decision.Reason != tc.Expected.Reason {
			t.Fatalf("%s: reason = %q want %q", tc.Name, decision.Reason, tc.Expected.Reason)
		}
		if decision.SetTitle != tc.Expected.SetTitle || decision.SetCover != tc.Expected.SetCover ||
			decision.SetPlaytime != tc.Expected.SetPlaytime || decision.SetPlatforms != tc.Expected.SetPlatforms {
			t.Fatalf("%s: flags = title:%v cover:%v playtime:%v platforms:%v", tc.Name,
				decision.SetTitle, decision.SetCover, decision.SetPlaytime, decision.SetPlatforms)
		}
		if tc.Expected.SetTitle && decision.Title != tc.Expected.Title {
			t.Fatalf("%s: title = %q want %q", tc.Name, decision.Title, tc.Expected.Title)
		}
		if tc.Expected.SetPlatforms && !equalStrings(decision.PlatformNames, tc.Expected.PlatformNames) {
			t.Fatalf("%s: platforms = %v want %v", tc.Name, decision.PlatformNames, tc.Expected.PlatformNames)
		}
	}
}

func TestUnknownTitleMarkerProtectsTitle(t *testing.T) {
	existing := &steam.Existing{
		Title: "手改标题",
		// TitleAtImport deliberately empty: an older client or a fresh device
		// cannot know whether the user edited the title, so it must protect it.
		CoverURL:                steam.CoverURL(1),
		PlatformNames:           []string{"Steam"},
		ImportedPlaytimeSeconds: 60,
	}
	decision := steam.Decide(existing, steam.Imported{
		AppID: "1", Title: "Official", CoverURL: steam.CoverURL(1),
		PlatformNames: []string{"Steam"}, PlaytimeSeconds: 60,
	})
	if decision.SetTitle || decision.Action != steam.ActionUnchanged {
		t.Fatalf("title must be protected: %+v", decision)
	}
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

func equalYear(left, right *int) bool {
	if left == nil || right == nil {
		return left == nil && right == nil
	}
	return *left == *right
}
