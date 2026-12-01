import { describe, it, expect } from '@ohos/hypium';
import { util } from '@kit.ArkTS';
import {
  BacklogPoint, StatsBucket, StatsDataset, StatsHeatmap, Statistics
} from '../../../main/ets/domain/Statistics';
import {
  RANGE_ALL, RANGE_LAST7, RANGE_LAST30, RANGE_THIS_MONTH, RANGE_THIS_YEAR, StatsDashboard,
  computeStatsDashboard, rangeBounds, rangeLabel
} from '../../../main/ets/domain/Dashboard';
import { CivilDate } from '../../../main/ets/domain/CivilDate';
import { Game, PlaySession } from '../../../main/ets/domain/Models';
import { TestContext } from './TestContext';

interface DatasetFile {
  games: Game[];
  sessions: PlaySession[];
}

interface ExpectedFile {
  today: string;
}

function readRaw(path: string): string {
  const context = TestContext.context;
  if (context === null) {
    return '{}';
  }
  const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(path);
  return new util.TextDecoder('utf-8').decodeToString(bytes);
}

function loadDataset(): StatsDataset {
  return JSON.parse(readRaw('fixtures/stats/dataset.json')) as DatasetFile;
}

function todayOf(): string {
  const expected: ExpectedFile = JSON.parse(readRaw('fixtures/stats/expected.json')) as ExpectedFile;
  return expected.today;
}

export default function dashboardTest() {
  describe('statsDashboard', () => {
    it('reuses the same numbers as the individual statistics', 0, () => {
      const dataset: StatsDataset = loadDataset();
      const today: string = todayOf();
      const dashboard: StatsDashboard = computeStatsDashboard(dataset, RANGE_LAST30, 'day', today);

      const summary = Statistics.summarize(dataset);
      expect(dashboard.summary.totalSeconds).assertEqual(summary.totalSeconds);
      expect(dashboard.summary.sessionCount).assertEqual(summary.sessionCount);
      expect(dashboard.ranking.length).assertEqual(Statistics.ranking(dataset).length);
      expect(dashboard.platforms.length).assertEqual(Statistics.platformRanking(dataset).length);
      expect(dashboard.statuses.length).assertEqual(Statistics.statusDistribution(dataset).length);
      expect(dashboard.tagGroups.length).assertEqual(Statistics.groupByTag(dataset).length);
      expect(dashboard.genreGroups.length).assertEqual(Statistics.groupByGenre(dataset).length);

      const period = Statistics.periodTotals(dataset, dashboard.from, dashboard.to);
      expect(dashboard.period.totalSeconds).assertEqual(period.totalSeconds);
      expect(dashboard.period.sessions).assertEqual(period.sessions);
      expect(dashboard.period.activeDays).assertEqual(period.activeDays);
    });

    it('only compares bounded ranges', 0, () => {
      const dataset: StatsDataset = loadDataset();
      const today: string = todayOf();

      const month: StatsDashboard = computeStatsDashboard(dataset, RANGE_THIS_MONTH, 'day', today);
      expect(month.comparison === null).assertFalse();
      expect(month.heatmap.weeks.length >= 53).assertTrue();
      if (month.comparison !== null) {
        expect(month.comparison.current.sessions).assertEqual(month.period.sessions);
      }

      const all: StatsDashboard = computeStatsDashboard(dataset, RANGE_ALL, 'day', today);
      expect(all.comparison === null).assertTrue();
      expect(all.from.length > 0).assertTrue();
      expect(all.to.length > 0).assertTrue();
    });

    it('coarsens and clips large ranges with warnings', 0, () => {
      const dataset: StatsDataset = loadDataset();
      const today: string = todayOf();
      const oldSession: PlaySession = {
        id: '99999999-9999-4999-8999-999999999999',
        gameId: dataset.games[0].id,
        playedOn: CivilDate.addDays(today, -900),
        startedAt: null,
        endedAt: null,
        durationSeconds: 600,
        platformName: null,
        note: null,
        createdAt: `${today}T00:00:00Z`,
        updatedAt: `${today}T00:00:00Z`,
        deletedAt: null,
        fieldVersions: {}
      };
      dataset.sessions.push(oldSession);

      const dashboard: StatsDashboard = computeStatsDashboard(dataset, RANGE_ALL, 'day', today);
      expect(dashboard.effectiveGranularity).assertEqual('week');
      expect(dashboard.warnings.length > 0).assertTrue();
      expect(dashboard.trend.length < 300).assertTrue();
    });

    it('caps the heatmap to the last 53 weeks', 0, () => {
      const dataset: StatsDataset = loadDataset();
      const today: string = todayOf();
      const oldSession: PlaySession = {
        id: '88888888-8888-4888-8888-888888888888',
        gameId: dataset.games[0].id,
        playedOn: CivilDate.addDays(today, -500),
        startedAt: null,
        endedAt: null,
        durationSeconds: 600,
        platformName: null,
        note: null,
        createdAt: `${today}T00:00:00Z`,
        updatedAt: `${today}T00:00:00Z`,
        deletedAt: null,
        fieldVersions: {}
      };
      dataset.sessions.push(oldSession);

      const dashboard: StatsDashboard = computeStatsDashboard(dataset, RANGE_ALL, 'day', today);
      const heatmap: StatsHeatmap = dashboard.heatmap;
      expect(CivilDate.daysBetween(heatmap.start, today) <= 378).assertTrue();
      expect(heatmap.weeks.length <= 54).assertTrue();
    });

    it('handles empty and imported-only datasets', 0, () => {
      const today: string = todayOf();
      const empty: StatsDashboard = computeStatsDashboard({ games: [], sessions: [] }, RANGE_LAST7, 'day', today);
      expect(empty.emptyState.noGames).assertTrue();
      expect(empty.period.sessions).assertEqual(0);
      expect(empty.trend.length > 0).assertTrue();

      const importedGame: Game = {
        id: '11111111-1111-4111-8111-111111111111',
        source: 'steam',
        sourceGameId: '1145360',
        title: 'Hades',
        normalizedTitle: 'hades',
        coverURL: null,
        coverArtURL: null,
        heroArtURL: null,
        artworkAttribution: null,
        artworkSourceURL: null,
        platformNames: ['Steam'],
        status: 'backlog',
        rating: null,
        tags: [],
        genres: [],
        releaseYear: null,
        startedAt: null,
        completedAt: null,
        notes: null,
        importedPlaytimeSeconds: 7200,
        createdAt: `${today}T00:00:00Z`,
        updatedAt: `${today}T00:00:00Z`,
        deletedAt: null,
        fieldVersions: {}
      };
      const imported: StatsDashboard = computeStatsDashboard(
        { games: [importedGame], sessions: [] }, RANGE_LAST30, 'day', today);
      expect(imported.emptyState.onlyImported).assertTrue();
      expect(imported.emptyState.canShowDateStats).assertFalse();
      expect(imported.summary.totalImportedSeconds).assertEqual(7200);
    });

    it('computes preset bounds and labels', 0, () => {
      const today: string = todayOf();
      expect(CivilDate.daysBetween(rangeBounds(RANGE_LAST7, today)[0], today)).assertEqual(6);
      expect(CivilDate.daysBetween(rangeBounds(RANGE_LAST30, today)[0], today)).assertEqual(29);
      expect(rangeBounds(RANGE_THIS_MONTH, today)[0]).assertEqual(CivilDate.startOfMonth(today));
      expect(rangeBounds(RANGE_THIS_YEAR, today)[0]).assertEqual(CivilDate.startOfYear(today));
      expect(rangeBounds(RANGE_ALL, today)[0]).assertEqual('');
      expect(rangeLabel(RANGE_ALL)).assertEqual('全部');
    });
  });
}
