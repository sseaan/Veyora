import { CivilDate } from './CivilDate';
import {
  BacklogPoint, GamePlaySummary, PeriodComparison, PeriodTotals, PlatformTotal, StatsBucket, StatsDataset,
  StatsEmptyState, StatsGroup, StatsHeatmap, StatsStreaks, StatsSummary, StatusGroup, Statistics
} from './Statistics';

export const RANGE_LAST7: string = 'last7';
export const RANGE_LAST30: string = 'last30';
export const RANGE_LAST90: string = 'last90';
export const RANGE_THIS_MONTH: string = 'thisMonth';
export const RANGE_THIS_YEAR: string = 'thisYear';
export const RANGE_ALL: string = 'all';

export const STATS_RANGES: string[] = [
  RANGE_LAST7, RANGE_LAST30, RANGE_LAST90, RANGE_THIS_MONTH, RANGE_THIS_YEAR, RANGE_ALL
];

export function rangeLabel(key: string): string {
  switch (key) {
    case RANGE_LAST7: return '近 7 天';
    case RANGE_LAST30: return '近 30 天';
    case RANGE_LAST90: return '近 90 天';
    case RANGE_THIS_MONTH: return '本月';
    case RANGE_THIS_YEAR: return '今年';
    default: return '全部';
  }
}

export function granularityLabel(key: string): string {
  switch (key) {
    case 'week': return '周';
    case 'month': return '月';
    case 'year': return '年';
    default: return '日';
  }
}

/** Inclusive [from, to]; empty strings mean "unbounded" for `all`. */
export function rangeBounds(key: string, today: string): string[] {
  switch (key) {
    case RANGE_LAST7: return [CivilDate.addDays(today, -6), today];
    case RANGE_LAST30: return [CivilDate.addDays(today, -29), today];
    case RANGE_LAST90: return [CivilDate.addDays(today, -89), today];
    case RANGE_THIS_MONTH: return [CivilDate.startOfMonth(today), CivilDate.lastDayOfMonth(today)];
    case RANGE_THIS_YEAR: return [CivilDate.startOfYear(today), `${today.substring(0, 4)}-12-31`];
    default: return ['', ''];
  }
}

export interface StatsDashboard {
  preset: string;
  from: string;
  to: string;
  granularity: string;
  effectiveGranularity: string;
  summary: StatsSummary;
  period: PeriodTotals;
  comparison: PeriodComparison | null;
  trend: StatsBucket[];
  heatmap: StatsHeatmap;
  streaks: StatsStreaks;
  ranking: GamePlaySummary[];
  platforms: PlatformTotal[];
  statuses: StatusGroup[];
  tagGroups: StatsGroup[];
  genreGroups: StatsGroup[];
  yearGroups: StatsGroup[];
  backlog: BacklogPoint[];
  emptyState: StatsEmptyState;
  warnings: string[];
}

function dayCount(from: string, to: string): number {
  return Math.max(1, CivilDate.daysBetween(from, to) + 1);
}

function minDate(left: string, right: string): string {
  return left < right ? left : right;
}

/**
 * Builds every dashboard section once per range/granularity change. Range caps
 * are reported as warnings instead of throwing, and the trend auto-coarsens on
 * very large ranges so the chart never renders thousands of bars.
 */
export function computeStatsDashboard(
  dataset: StatsDataset,
  preset: string,
  granularity: string,
  today: string
): StatsDashboard {
  const warnings: string[] = [];
  const bounds: string[] = rangeBounds(preset, today);
  let from: string = bounds[0];
  let to: string = bounds[1];

  let firstSession: string = '';
  let lastSession: string = '';
  for (let i = 0; i < dataset.sessions.length; i++) {
    const session = dataset.sessions[i];
    if (session.deletedAt !== null) {
      continue;
    }
    if (firstSession === '' || session.playedOn < firstSession) {
      firstSession = session.playedOn;
    }
    if (lastSession === '' || session.playedOn > lastSession) {
      lastSession = session.playedOn;
    }
  }
  if (from.length === 0) {
    from = firstSession.length === 0 ? CivilDate.addDays(today, -29) : firstSession;
  }
  if (to.length === 0) {
    to = today;
  }

  let effective: string = granularity;
  let trendFrom: string = from;
  const days: number = dayCount(from, to);
  if (effective === 'day' && days > 120) {
    effective = 'week';
    warnings.push('范围较大，趋势已按周显示。');
  }
  if (effective === 'week' && days > 3000) {
    effective = 'month';
    warnings.push('范围很大，趋势已按月显示。');
  }
  if (days > 4000) {
    trendFrom = CivilDate.addDays(to, -3999);
    warnings.push('趋势最多显示 4000 天，已截断。');
  }

  const trend: StatsBucket[] = Statistics.trend(dataset, effective, trendFrom, to, today, 1);

  // Heatmap is always the last 53 weeks ending at the range end (never in the
  // future), independent of how narrow the selected range is.
  const heatmapEnd: string = minDate(to, today);
  const heatmapStart: string = CivilDate.addDays(heatmapEnd, -370);
  let heatmap: StatsHeatmap;
  try {
    heatmap = Statistics.heatmap(dataset, heatmapStart, heatmapEnd, 1);
  } catch (error) {
    heatmap = {
      start: heatmapStart, end: heatmapEnd, weeks: [], maxSeconds: 0, totalSeconds: 0
    };
  }

  const period: PeriodTotals = Statistics.periodTotals(dataset, from, to);
  let comparison: PeriodComparison | null = null;
  if (preset !== RANGE_ALL) {
    const previous: string[] = Statistics.previousPeriod(from, to);
    comparison = Statistics.comparePeriods(dataset, from, to, previous[0], previous[1]);
  }

  const backlogGranularity: string = days > 180 ? 'month' : 'week';
  const backlog: BacklogPoint[] = Statistics.backlogSeries(dataset, backlogGranularity, from, to, 1);

  return {
    preset: preset,
    from: from,
    to: to,
    granularity: granularity,
    effectiveGranularity: effective,
    summary: Statistics.summarize(dataset),
    period: period,
    comparison: comparison,
    trend: trend,
    heatmap: heatmap,
    streaks: Statistics.streaks(dataset, today),
    ranking: Statistics.ranking(dataset),
    platforms: Statistics.platformRanking(dataset),
    statuses: Statistics.statusDistribution(dataset),
    tagGroups: Statistics.groupByTag(dataset),
    genreGroups: Statistics.groupByGenre(dataset),
    yearGroups: Statistics.groupByReleaseYear(dataset),
    backlog: backlog,
    emptyState: Statistics.emptyState(dataset),
    warnings: warnings
  };
}
