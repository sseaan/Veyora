import { describe, it, expect } from '@ohos/hypium';
import { util } from '@kit.ArkTS';
import {
  SteamAppDetails, SteamClient, SteamOwnedGame, SteamProfile
} from '../../../main/ets/services/steam/SteamClient';
import {
  SteamExistingState, SteamImported, SteamMapping, SteamMetadata, SteamMetadataUpdate
} from '../../../main/ets/services/steam/SteamImport';
import {
  SGDB_GRID, SGDB_HERO, SGDBImage, SteamGridDBClient, previewURL
} from '../../../main/ets/services/steam/SteamGridDB';
import { TestContext } from './TestContext';

interface DecisionCase {
  name: string;
  existing: DecisionExisting | null;
  imported: DecisionImported;
  expected: DecisionExpected;
}

interface DecisionExisting {
  id: string;
  title: string;
  titleAtImport: string;
  coverURL: string;
  platformNames: string[];
  importedPlaytimeSeconds: number;
  deleted: boolean;
}

interface DecisionImported {
  appId: string;
  title: string;
  coverURL: string;
  platformNames: string[];
  playtimeSeconds: number;
}

interface DecisionExpected {
  action: string;
  reason?: string;
  setTitle: boolean;
  setCover: boolean;
  setPlaytime: boolean;
  setPlatforms: boolean;
  title?: string;
  platformNames?: string[];
}

interface DecisionFixture {
  cases: DecisionCase[];
}

interface MetadataCase {
  name: string;
  appId: string;
  details: Object;
  existingGenres: string[];
  existingYear: number | null;
  existingCover: string;
  expectedGenres: string[];
  expectedYear: number | null;
  expectedCover: string;
  expectedChanged: boolean;
}

interface MetadataFixture {
  cases: MetadataCase[];
}

interface AppDetailsEntry {
  success: boolean;
  data?: SteamAppDetails;
}

interface PlayersEnvelope {
  response: Object;
}

function readRaw(path: string): string {
  const context = TestContext.context;
  if (context === null) {
    return '{}';
  }
  const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(path);
  return new util.TextDecoder('utf-8').decodeToString(bytes);
}

function fixture(path: string): Object {
  return JSON.parse(readRaw(`fixtures/steam/${path}`)) as Object;
}

function equalStrings(left: string[], right: string[]): boolean {
  if (left.length !== right.length) {
    return false;
  }
  for (let i = 0; i < left.length; i++) {
    if (left[i] !== right[i]) {
      return false;
    }
  }
  return true;
}

export default function steamTest() {
  describe('steamMapping', () => {
    it('maps owned games to the import shape', 0, () => {
      const game: SteamOwnedGame = {
        appid: 1145360,
        name: ' Hades ',
        playtime_forever: 1234,
        playtime_2weeks: 60
      };
      const imported: SteamImported = SteamMapping.imported(game);
      expect(imported.appId).assertEqual('1145360');
      expect(imported.title).assertEqual('Hades');
      expect(imported.titleFallback).assertFalse();
      expect(imported.playtimeSeconds).assertEqual(74040);
      expect(imported.recentTwoWeeksSeconds).assertEqual(3600);
      expect(imported.coverURL).assertEqual(
        'https://cdn.cloudflare.steamstatic.com/steam/apps/1145360/header.jpg');

      const fallback: SteamImported = SteamMapping.imported({ appid: 391540 } as SteamOwnedGame);
      expect(fallback.title).assertEqual('App 391540');
      expect(fallback.titleFallback).assertTrue();
    });

    it('matches the shared decision fixtures', 0, () => {
      const fixtureData: DecisionFixture = fixture('decisions.json') as DecisionFixture;
      for (let i = 0; i < fixtureData.cases.length; i++) {
        const testCase: DecisionCase = fixtureData.cases[i];
        let existing: SteamExistingState | null = null;
        if (testCase.existing !== null) {
          existing = {
            gameId: testCase.existing.id,
            title: testCase.existing.title,
            titleAtImport: testCase.existing.titleAtImport.length === 0 ? null : testCase.existing.titleAtImport,
            coverURL: testCase.existing.coverURL.length === 0 ? null : testCase.existing.coverURL,
            platformNames: testCase.existing.platformNames,
            importedPlaytimeSeconds: testCase.existing.importedPlaytimeSeconds,
            deleted: testCase.existing.deleted
          };
        }
        const imported: SteamImported = {
          appId: testCase.imported.appId,
          title: testCase.imported.title,
          titleFallback: false,
          coverURL: testCase.imported.coverURL,
          platformNames: testCase.imported.platformNames,
          playtimeSeconds: testCase.imported.playtimeSeconds,
          recentTwoWeeksSeconds: 0
        };
        const decision = SteamMapping.decide(existing, imported);
        expect(decision.action).assertEqual(testCase.expected.action);
        expect(decision.reason).assertEqual(testCase.expected.reason === undefined ? '' : testCase.expected.reason);
        expect(decision.setTitle).assertEqual(testCase.expected.setTitle);
        expect(decision.setCover).assertEqual(testCase.expected.setCover);
        expect(decision.setPlaytime).assertEqual(testCase.expected.setPlaytime);
        expect(decision.setPlatforms).assertEqual(testCase.expected.setPlatforms);
        if (testCase.expected.title !== undefined) {
          expect(decision.title).assertEqual(testCase.expected.title);
        }
        if (testCase.expected.platformNames !== undefined) {
          expect(equalStrings(decision.platformNames, testCase.expected.platformNames)).assertTrue();
        }
      }
    });

    it('protects a title when the import marker is unknown', 0, () => {
      const existing: SteamExistingState = {
        gameId: '11111111-1111-4111-8111-111111111111',
        title: '手改标题',
        titleAtImport: null,
        coverURL: 'https://cdn.cloudflare.steamstatic.com/steam/apps/1/header.jpg',
        platformNames: ['Steam'],
        importedPlaytimeSeconds: 60,
        deleted: false
      };
      const imported: SteamImported = {
        appId: '1',
        title: 'Official',
        titleFallback: false,
        coverURL: 'https://cdn.cloudflare.steamstatic.com/steam/apps/1/header.jpg',
        platformNames: ['Steam'],
        playtimeSeconds: 60,
        recentTwoWeeksSeconds: 0
      };
      const decision = SteamMapping.decide(existing, imported);
      expect(decision.action).assertEqual('unchanged');
      expect(decision.setTitle).assertFalse();
    });

    it('parses localized release dates', 0, () => {
      expect(SteamMapping.releaseYear('17 Sep, 2020')).assertEqual(2020);
      expect(SteamMapping.releaseYear('2015 年 9 月 15 日')).assertEqual(2015);
      expect(SteamMapping.releaseYear('Coming soon')).assertNull();
      expect(SteamMapping.releaseYear('14 Feb, 1899')).assertNull();
    });

    it('matches the shared metadata fixtures', 0, () => {
      const fixtureData: MetadataFixture = fixture('metadata.json') as MetadataFixture;
      for (let i = 0; i < fixtureData.cases.length; i++) {
        const testCase: MetadataCase = fixtureData.cases[i];
        const entry: AppDetailsEntry = testCase.details as AppDetailsEntry;
        const details: SteamAppDetails = entry.data as SteamAppDetails;
        const metadata: SteamMetadata = SteamMapping.metadata(details);
        const update: SteamMetadataUpdate = SteamMapping.mergeMetadata(
          testCase.existingGenres,
          testCase.existingYear,
          testCase.existingCover.length === 0 ? null : testCase.existingCover,
          metadata
        );
        const genres: string[] = update.setGenres ? update.genres : testCase.existingGenres;
        const year: number | null = update.setReleaseYear ? update.releaseYear : testCase.existingYear;
        const cover: string = update.setCover ? update.coverURL : testCase.existingCover;
        expect(equalStrings(genres, testCase.expectedGenres)).assertTrue();
        expect(year).assertEqual(testCase.expectedYear);
        expect(cover).assertEqual(testCase.expectedCover);
        expect(update.changed).assertEqual(testCase.expectedChanged);
      }
    });
  });

  describe('steamClient', () => {
    it('validates SteamID and API key formats', 0, () => {
      expect(SteamClient.isValidSteamID('76561198000000001')).assertTrue();
      expect(SteamClient.isValidSteamID('7656119800000000')).assertFalse();
      expect(SteamClient.isValidSteamID('7656119800000000x')).assertFalse();
      expect(SteamClient.isValidAPIKey('aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa')).assertTrue();
      expect(SteamClient.isValidAPIKey('short')).assertFalse();
    });

    it('parses the player and owned-games fixtures', 0, async () => {
      const envelope: PlayersEnvelope = fixture('player-summary.json') as PlayersEnvelope;
      const profile: SteamProfile = ((envelope.response as Record<string, Object>)['players'] as SteamProfile[])[0];
      expect(profile.personaname).assertEqual('Sean');
      expect(profile.steamid).assertEqual('76561198000000001');

      const owned: SteamOwnedGame[] =
        ((fixture('owned-games.json') as Record<string, Object>)['response'] as Record<string, Object>)['games'] as SteamOwnedGame[];
      expect(owned.length).assertEqual(4);
      expect(owned[0].appid).assertEqual(1145360);
      const imported: SteamImported = SteamMapping.imported(owned[0]);
      expect(imported.playtimeSeconds).assertEqual(74040);
    });

    it('parses appdetails fixtures and rejects failures', 0, async () => {
      const entries: Record<string, AppDetailsEntry> = fixture('appdetails.json') as Record<string, AppDetailsEntry>;
      const details: SteamAppDetails = entries['1145360'].data as SteamAppDetails;
      const metadata: SteamMetadata = SteamMapping.metadata(details);
      expect(metadata.genres.length).assertEqual(2);
      expect(metadata.releaseYear).assertEqual(2020);
      expect(entries['999999'].success).assertFalse();
    });
  });

  describe('steamGriddb', () => {
    it('builds attribution and source links', 0, () => {
      const image: SGDBImage = {
        id: 4242,
        url: 'https://cdn2.steamgriddb.com/grid/abc.png',
        thumb: 'https://cdn2.steamgriddb.com/grid/abc/thumb.png',
        author: { name: 'someartist' }
      };
      expect(SteamGridDBClient.attribution(image)).assertEqual('SteamGridDB · someartist');
      expect(SteamGridDBClient.sourceURL(image, SGDB_GRID)).assertEqual('https://steamgriddb.com/grid/4242');
      expect(SteamGridDBClient.sourceURL(image, SGDB_HERO)).assertEqual('https://steamgriddb.com/hero/4242');
      expect(previewURL(image)).assertEqual('https://cdn2.steamgriddb.com/grid/abc/thumb.png');

      const noAuthor: SGDBImage = { id: 1, url: 'https://cdn2.steamgriddb.com/grid/x.png' };
      expect(SteamGridDBClient.attribution(noAuthor)).assertEqual('SteamGridDB');
      expect(previewURL(noAuthor)).assertEqual('https://cdn2.steamgriddb.com/grid/x.png');
    });
  });
}
