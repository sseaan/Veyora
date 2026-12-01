import { Game, PlaySession } from './Models';
import { CivilDate } from './CivilDate';

export interface StatsDataset {
  games: Game[];
  sessions: PlaySession[];
}

export interface StatsSummary {
  gameCount: number;
  sessionCount: number;
  deletedSessionCount: number;
  orphanSessions: number;
  totalLocalSeconds: number;
  totalImportedSeconds: number;
  totalSeconds: number;
  averageSessionSeconds: number;
  longestSessionSeconds: number;
  firstPlayedOn: string | null;
  lastPlayedOn: string | null;
  activeDays: number;
  completedCount: number;
  completionRate: number;
  backlogCount: number;
  playingCount: number;
  pausedCount: number;
  droppedCount: number;
}

export interface StatsBucket {
  key: string;
  start: string;
  end: string;
  seconds: number;
  sessions: number;
  gameIds: string[];
  gameCount: number;
}

export interface HeatmapCell {
  date: string;
  seconds: number;
  sessions: number;
}

export interface StatsHeatmap {
  start: string;
  end: string;
  weeks: HeatmapCell[][];
  maxSeconds: number;
  totalSeconds: number;
}

export interface StatsStreaks {
  current: number;
  currentStart: string | null;
  longest: number;
  longestStart: string | null;
  longestEnd: string | null;
}

export interface GamePlaySummary {
  gameId: string;
  title: string;
  status: string;
  importedSeconds: number;
  localSeconds: number;
  totalSeconds: number;
  sessionCount: number;
  lastPlayedOn: string | null;
  platforms: string[];
  tags: string[];
  genres: string[];
  releaseYear: number | null;
}

export interface PlatformTotal {
  platform: string;
  localSeconds: number;
  importedSeconds: number;
  totalSeconds: number;
  sessions: number;
  games: number;
}

export interface StatsGroup {
  key: string;
  seconds: number;
  importedSeconds: number;
  localSeconds: number;
  sessions: number;
  gameCount: number;
}

export interface StatusGroup {
  status: string;
  count: number;
  sessions: number;
  seconds: number;
}

export interface PeriodTotals {
  from: string;
  to: string;
  localSeconds: number;
  importedSeconds: number;
  totalSeconds: number;
  sessions: number;
  activeDays: number;
  gamesPlayed: number;
  completed: number;
  added: number;
}

export interface PeriodComparison {
  current: PeriodTotals;
  previous: PeriodTotals;
  secondsDelta: number;
  sessionsDelta: number;
  secondsChange: number;
  sessionsChange: number;
}

export interface BacklogPoint {
  date: string;
  backlog: number;
  completed: number;
}

export interface StatsEmptyState {
  noGames: boolean;
  noSessions: boolean;
  onlyImported: boolean;
  canShowDateStats: boolean;
}

interface StatsView {
  games: Record<string, Game>;
  sessions: PlaySession[];
  sessionsByGame: Record<string, PlaySession[]>;
  orphanSessions: number;
  deletedSessions: number;
}

interface Agg {
  seconds: number;
  sessions: number;
  games: string[];
}

function buildView(dataset: StatsDataset): StatsView {
  const view: StatsView = {
    games: {},
    sessions: [],
    sessionsByGame: {},
    orphanSessions: 0,
    deletedSessions: 0
  };
  for (let i = 0; i < dataset.games.length; i++) {
    const game: Game = dataset.games[i];
    if (game.deletedAt === null) {
      view.games[game.id] = game;
    }
  }
  for (let i = 0; i < dataset.sessions.length; i++) {
    const session: PlaySession = dataset.sessions[i];
    if (session.deletedAt !== null) {
      view.deletedSessions += 1;
      continue;
    }
    if (view.games[session.gameId] === undefined) {
      view.orphanSessions += 1;
      continue;
    }
    view.sessions.push(session);
    if (view.sessionsByGame[session.gameId] === undefined) {
      view.sessionsByGame[session.gameId] = [];
    }
    view.sessionsByGame[session.gameId].push(session);
  }
  view.sessions.sort((left: PlaySession, right: PlaySession) => {
    if (left.playedOn !== right.playedOn) {
      return left.playedOn < right.playedOn ? -1 : 1;
    }
    return left.id < right.id ? -1 : (left.id > right.id ? 1 : 0);
  });
  return view;
}

function inRange(day: string, from: string | null, to: string | null): boolean {
  if (from !== null && day < from) {
    return false;
  }
  if (to !== null && day > to) {
    return false;
  }
  return true;
}

function daysInRange(from: string, to: string): number {
  return CivilDate.daysBetween(from, to) + 1;
}

export class Statistics {
  static summarize(dataset: StatsDataset): StatsSummary {
    const view: StatsView = buildView(dataset);
    const summary: StatsSummary = {
      gameCount: Object.keys(view.games).length,
      sessionCount: view.sessions.length,
      deletedSessionCount: view.deletedSessions,
      orphanSessions: view.orphanSessions,
      totalLocalSeconds: 0,
      totalImportedSeconds: 0,
      totalSeconds: 0,
      averageSessionSeconds: 0,
      longestSessionSeconds: 0,
      firstPlayedOn: null,
      lastPlayedOn: null,
      activeDays: 0,
      completedCount: 0,
      completionRate: 0,
      backlogCount: 0,
      playingCount: 0,
      pausedCount: 0,
      droppedCount: 0
    };
    const days: Set<string> = new Set<string>();
    const gameKeys: string[] = Object.keys(view.games);
    for (let i = 0; i < gameKeys.length; i++) {
      const game: Game = view.games[gameKeys[i]];
      summary.totalImportedSeconds += game.importedPlaytimeSeconds;
      if (game.status === 'completed') {
        summary.completedCount += 1;
      } else if (game.status === 'backlog') {
        summary.backlogCount += 1;
      } else if (game.status === 'playing') {
        summary.playingCount += 1;
      } else if (game.status === 'paused') {
        summary.pausedCount += 1;
      } else if (game.status === 'dropped') {
        summary.droppedCount += 1;
      }
    }
    for (let i = 0; i < view.sessions.length; i++) {
      const session: PlaySession = view.sessions[i];
      summary.totalLocalSeconds += session.durationSeconds;
      if (session.durationSeconds > summary.longestSessionSeconds) {
        summary.longestSessionSeconds = session.durationSeconds;
      }
      days.add(session.playedOn);
      if (summary.firstPlayedOn === null || session.playedOn < summary.firstPlayedOn) {
        summary.firstPlayedOn = session.playedOn;
      }
      if (summary.lastPlayedOn === null || session.playedOn > summary.lastPlayedOn) {
        summary.lastPlayedOn = session.playedOn;
      }
    }
    summary.totalSeconds = summary.totalLocalSeconds + summary.totalImportedSeconds;
    if (summary.sessionCount > 0) {
      summary.averageSessionSeconds = Math.floor(summary.totalLocalSeconds / summary.sessionCount);
    }
    summary.activeDays = days.size;
    if (summary.gameCount > 0) {
      summary.completionRate = summary.completedCount / summary.gameCount;
    }
    return summary;
  }

  static trend(
    dataset: StatsDataset,
    granularity: string,
    from: string | null,
    to: string | null,
    today: string,
    firstWeekday: number = 1
  ): StatsBucket[] {
    const view: StatsView = buildView(dataset);
    const start: string = from === null ? (view.sessions.length > 0 ? view.sessions[0].playedOn : CivilDate.addDays(today, -29)) : from;
    const end: string = to === null ? (view.sessions.length > 0 ? view.sessions[view.sessions.length - 1].playedOn : today) : to;
    if (start > end) {
      return [];
    }
    const aggregations: Record<string, Agg> = {};
    const starts: Record<string, string> = {};
    const ends: Record<string, string> = {};
    const order: string[] = [];

    let cursor: string = Statistics.bucketStart(start, granularity, firstWeekday);
    while (cursor <= end) {
      const key: string = Statistics.bucketKey(cursor, granularity);
      if (aggregations[key] === undefined) {
        aggregations[key] = { seconds: 0, sessions: 0, games: [] };
        starts[key] = cursor;
        ends[key] = Statistics.bucketEnd(cursor, granularity);
        order.push(key);
      }
      cursor = Statistics.nextBucket(cursor, granularity);
    }

    for (let i = 0; i < view.sessions.length; i++) {
      const session: PlaySession = view.sessions[i];
      if (!inRange(session.playedOn, start, end)) {
        continue;
      }
      const dayStart: string = Statistics.bucketStart(session.playedOn, granularity, firstWeekday);
      const key: string = Statistics.bucketKey(dayStart, granularity);
      if (aggregations[key] === undefined) {
        aggregations[key] = { seconds: 0, sessions: 0, games: [] };
        starts[key] = dayStart;
        ends[key] = Statistics.bucketEnd(dayStart, granularity);
        order.push(key);
      }
      const agg: Agg = aggregations[key];
      agg.seconds += session.durationSeconds;
      agg.sessions += 1;
      if (agg.games.indexOf(session.gameId) < 0) {
        agg.games.push(session.gameId);
      }
    }

    order.sort((left: string, right: string) => starts[left] < starts[right] ? -1 : (starts[left] > starts[right] ? 1 : 0));
    const buckets: StatsBucket[] = [];
    for (let i = 0; i < order.length; i++) {
      const key: string = order[i];
      const agg: Agg = aggregations[key];
      buckets.push({
        key: key,
        start: starts[key],
        end: ends[key],
        seconds: agg.seconds,
        sessions: agg.sessions,
        gameIds: agg.games,
        gameCount: agg.games.length
      });
    }
    return buckets;
  }

  private static bucketStart(day: string, granularity: string, firstWeekday: number): string {
    if (granularity === 'week') {
      return CivilDate.startOfWeek(day, firstWeekday);
    }
    if (granularity === 'month') {
      return CivilDate.startOfMonth(day);
    }
    if (granularity === 'year') {
      return CivilDate.startOfYear(day);
    }
    return day;
  }

  private static bucketEnd(start: string, granularity: string): string {
    if (granularity === 'week') {
      return CivilDate.addDays(start, 6);
    }
    if (granularity === 'month') {
      return CivilDate.lastDayOfMonth(start);
    }
    if (granularity === 'year') {
      return `${start.substring(0, 4)}-12-31`;
    }
    return start;
  }

  private static bucketKey(start: string, granularity: string): string {
    if (granularity === 'month') {
      return CivilDate.monthKey(start);
    }
    if (granularity === 'year') {
      return start.substring(0, 4);
    }
    return start;
  }

  private static nextBucket(start: string, granularity: string): string {
    if (granularity === 'week') {
      return CivilDate.addDays(start, 7);
    }
    if (granularity === 'month') {
      return CivilDate.addMonths(start, 1);
    }
    if (granularity === 'year') {
      return `${Number(start.substring(0, 4)) + 1}-01-01`;
    }
    return CivilDate.addDays(start, 1);
  }

  static heatmap(
    dataset: StatsDataset,
    from: string,
    to: string,
    firstWeekday: number = 1
  ): StatsHeatmap {
    const view: StatsView = buildView(dataset);
    const byDay: Record<string, HeatmapCell> = {};
    for (let i = 0; i < view.sessions.length; i++) {
      const session: PlaySession = view.sessions[i];
      if (!inRange(session.playedOn, from, to)) {
        continue;
      }
      if (byDay[session.playedOn] === undefined) {
        byDay[session.playedOn] = { date: session.playedOn, seconds: 0, sessions: 0 };
      }
      byDay[session.playedOn].seconds += session.durationSeconds;
      byDay[session.playedOn].sessions += 1;
    }
    const start: string = CivilDate.startOfWeek(from, firstWeekday);
    const end: string = CivilDate.addDays(CivilDate.startOfWeek(to, firstWeekday), 6);
    const weeks: HeatmapCell[][] = [];
    let maxSeconds: number = 0;
    let totalSeconds: number = 0;
    let cursor: string = start;
    while (cursor <= end) {
      const week: HeatmapCell[] = [];
      for (let offset = 0; offset < 7; offset++) {
        const day: string = CivilDate.addDays(cursor, offset);
        const cell: HeatmapCell = byDay[day] === undefined
          ? { date: day, seconds: 0, sessions: 0 }
          : byDay[day];
        week.push(cell);
        totalSeconds += cell.seconds;
        if (cell.seconds > maxSeconds) {
          maxSeconds = cell.seconds;
        }
      }
      weeks.push(week);
      cursor = CivilDate.addDays(cursor, 7);
    }
    return { start: start, end: end, weeks: weeks, maxSeconds: maxSeconds, totalSeconds: totalSeconds };
  }

  static streaks(dataset: StatsDataset, today: string): StatsStreaks {
    const view: StatsView = buildView(dataset);
    const days: Set<number> = new Set<number>();
    for (let i = 0; i < view.sessions.length; i++) {
      days.add(CivilDate.unixDay(view.sessions[i].playedOn));
    }
    const result: StatsStreaks = {
      current: 0, currentStart: null, longest: 0, longestStart: null, longestEnd: null
    };
    if (days.size === 0) {
      return result;
    }
    const sorted: number[] = Array.from(days).sort((left: number, right: number) => left - right);
    let runStart: number = sorted[0];
    let previous: number = sorted[0];
    const consider = (start: number, end: number): void => {
      const length: number = end - start + 1;
      if (length > result.longest) {
        result.longest = length;
        result.longestStart = CivilDate.fromUnixDay(start);
        result.longestEnd = CivilDate.fromUnixDay(end);
      }
    };
    for (let i = 1; i < sorted.length; i++) {
      const day: number = sorted[i];
      if (day === previous + 1) {
        previous = day;
        continue;
      }
      consider(runStart, previous);
      runStart = day;
      previous = day;
    }
    consider(runStart, previous);

    const todayDay: number = CivilDate.unixDay(today);
    let anchor: number = todayDay;
    if (!days.has(anchor)) {
      anchor = todayDay - 1;
      if (!days.has(anchor)) {
        return result;
      }
    }
    let current: number = 0;
    let day: number = anchor;
    while (days.has(day)) {
      current += 1;
      day -= 1;
    }
    result.current = current;
    result.currentStart = CivilDate.fromUnixDay(anchor - current + 1);
    return result;
  }

  static gameSummaries(dataset: StatsDataset): GamePlaySummary[] {
    const view: StatsView = buildView(dataset);
    const summaries: GamePlaySummary[] = [];
    const keys: string[] = Object.keys(view.games);
    for (let i = 0; i < keys.length; i++) {
      const game: Game = view.games[keys[i]];
      const summary: GamePlaySummary = {
        gameId: game.id,
        title: game.title,
        status: game.status,
        importedSeconds: game.importedPlaytimeSeconds,
        localSeconds: 0,
        totalSeconds: 0,
        sessionCount: 0,
        lastPlayedOn: null,
        platforms: game.platformNames,
        tags: game.tags,
        genres: game.genres,
        releaseYear: game.releaseYear
      };
      const sessions: PlaySession[] = view.sessionsByGame[game.id] === undefined ? [] : view.sessionsByGame[game.id];
      for (let j = 0; j < sessions.length; j++) {
        summary.localSeconds += sessions[j].durationSeconds;
        summary.sessionCount += 1;
        if (summary.lastPlayedOn === null || sessions[j].playedOn > summary.lastPlayedOn) {
          summary.lastPlayedOn = sessions[j].playedOn;
        }
      }
      summary.totalSeconds = summary.localSeconds + summary.importedSeconds;
      summaries.push(summary);
    }
    summaries.sort((left: GamePlaySummary, right: GamePlaySummary) => {
      if (left.totalSeconds !== right.totalSeconds) {
        return right.totalSeconds - left.totalSeconds;
      }
      if (left.title !== right.title) {
        return left.title < right.title ? -1 : 1;
      }
      return left.gameId < right.gameId ? -1 : 1;
    });
    return summaries;
  }

  static ranking(dataset: StatsDataset, limit: number = 0): GamePlaySummary[] {
    const all: GamePlaySummary[] = Statistics.gameSummaries(dataset);
    return limit > 0 ? all.slice(0, limit) : all;
  }

  static recentlyPlayed(dataset: StatsDataset, limit: number = 0): GamePlaySummary[] {
    const played: GamePlaySummary[] = Statistics.gameSummaries(dataset).filter(
      (item: GamePlaySummary) => item.lastPlayedOn !== null
    );
    played.sort((left: GamePlaySummary, right: GamePlaySummary) => {
      const a: string = left.lastPlayedOn === null ? '' : left.lastPlayedOn;
      const b: string = right.lastPlayedOn === null ? '' : right.lastPlayedOn;
      if (a !== b) {
        return a > b ? -1 : 1;
      }
      return left.title < right.title ? -1 : 1;
    });
    return limit > 0 ? played.slice(0, limit) : played;
  }

  static platformRanking(dataset: StatsDataset): PlatformTotal[] {
    const view: StatsView = buildView(dataset);
    const totals: Record<string, PlatformTotal> = {};
    const gamesByPlatform: Record<string, Set<string>> = {};

    const ensure = (name: string): PlatformTotal => {
      const key: string = name.length === 0 ? 'Unspecified' : name;
      if (totals[key] === undefined) {
        totals[key] = {
          platform: key, localSeconds: 0, importedSeconds: 0, totalSeconds: 0, sessions: 0, games: 0
        };
        gamesByPlatform[key] = new Set<string>();
      }
      return totals[key];
    };

    const keys: string[] = Object.keys(view.games);
    for (let i = 0; i < keys.length; i++) {
      const game: Game = view.games[keys[i]];
      if (game.importedPlaytimeSeconds <= 0) {
        continue;
      }
      const platform: string = game.platformNames.length > 0 ? game.platformNames[0] : '';
      const total: PlatformTotal = ensure(platform);
      total.importedSeconds += game.importedPlaytimeSeconds;
      gamesByPlatform[total.platform].add(game.id);
    }

    for (let i = 0; i < view.sessions.length; i++) {
      const session: PlaySession = view.sessions[i];
      let platform: string = session.platformName === null ? '' : session.platformName;
      if (platform.length === 0) {
        const game: Game | undefined = view.games[session.gameId];
        platform = game !== undefined && game.platformNames.length > 0 ? game.platformNames[0] : '';
      }
      const total: PlatformTotal = ensure(platform);
      total.localSeconds += session.durationSeconds;
      total.sessions += 1;
      gamesByPlatform[total.platform].add(session.gameId);
    }

    const result: PlatformTotal[] = [];
    const platformKeys: string[] = Object.keys(totals);
    for (let i = 0; i < platformKeys.length; i++) {
      const total: PlatformTotal = totals[platformKeys[i]];
      total.totalSeconds = total.localSeconds + total.importedSeconds;
      total.games = gamesByPlatform[total.platform].size;
      result.push(total);
    }
    result.sort((left: PlatformTotal, right: PlatformTotal) => {
      if (left.totalSeconds !== right.totalSeconds) {
        return right.totalSeconds - left.totalSeconds;
      }
      return left.platform < right.platform ? -1 : 1;
    });
    return result;
  }

  static groupByTag(dataset: StatsDataset): StatsGroup[] {
    return Statistics.group(dataset, (game: Game) => game.tags);
  }

  static groupByGenre(dataset: StatsDataset): StatsGroup[] {
    return Statistics.group(dataset, (game: Game) => game.genres);
  }

  static groupByReleaseYear(dataset: StatsDataset): StatsGroup[] {
    const view: StatsView = buildView(dataset);
    const totals: Record<string, StatsGroup> = {};
    const keys: string[] = Object.keys(view.games);
    for (let i = 0; i < keys.length; i++) {
      const game: Game = view.games[keys[i]];
      if (game.releaseYear === null) {
        continue;
      }
      const key: string = game.releaseYear.toString();
      const group: StatsGroup = Statistics.ensureGroup(totals, key);
      group.gameCount += 1;
      group.importedSeconds += game.importedPlaytimeSeconds;
      const sessions: PlaySession[] = view.sessionsByGame[game.id] === undefined ? [] : view.sessionsByGame[game.id];
      for (let j = 0; j < sessions.length; j++) {
        group.localSeconds += sessions[j].durationSeconds;
        group.sessions += 1;
      }
      group.seconds = group.localSeconds + group.importedSeconds;
    }
    return Statistics.sortedGroups(totals);
  }

  private static group(dataset: StatsDataset, fields: (game: Game) => string[]): StatsGroup[] {
    const view: StatsView = buildView(dataset);
    const totals: Record<string, StatsGroup> = {};
    const keys: string[] = Object.keys(view.games);
    for (let i = 0; i < keys.length; i++) {
      const game: Game = view.games[keys[i]];
      const values: string[] = fields(game);
      for (let j = 0; j < values.length; j++) {
        const group: StatsGroup = Statistics.ensureGroup(totals, values[j]);
        group.gameCount += 1;
        group.importedSeconds += game.importedPlaytimeSeconds;
        const sessions: PlaySession[] = view.sessionsByGame[game.id] === undefined ? [] : view.sessionsByGame[game.id];
        for (let k = 0; k < sessions.length; k++) {
          group.localSeconds += sessions[k].durationSeconds;
          group.sessions += 1;
        }
        group.seconds = group.localSeconds + group.importedSeconds;
      }
    }
    return Statistics.sortedGroups(totals);
  }

  private static ensureGroup(totals: Record<string, StatsGroup>, key: string): StatsGroup {
    if (totals[key] === undefined) {
      totals[key] = {
        key: key, seconds: 0, importedSeconds: 0, localSeconds: 0, sessions: 0, gameCount: 0
      };
    }
    return totals[key];
  }

  private static sortedGroups(totals: Record<string, StatsGroup>): StatsGroup[] {
    const result: StatsGroup[] = [];
    const keys: string[] = Object.keys(totals);
    for (let i = 0; i < keys.length; i++) {
      result.push(totals[keys[i]]);
    }
    result.sort((left: StatsGroup, right: StatsGroup) => {
      if (left.seconds !== right.seconds) {
        return right.seconds - left.seconds;
      }
      return left.key < right.key ? -1 : 1;
    });
    return result;
  }

  static statusDistribution(dataset: StatsDataset): StatusGroup[] {
    const view: StatsView = buildView(dataset);
    const order: string[] = ['backlog', 'playing', 'completed', 'paused', 'dropped'];
    const totals: Record<string, StatusGroup> = {};
    for (let i = 0; i < order.length; i++) {
      totals[order[i]] = { status: order[i], count: 0, sessions: 0, seconds: 0 };
    }
    const keys: string[] = Object.keys(view.games);
    for (let i = 0; i < keys.length; i++) {
      const game: Game = view.games[keys[i]];
      const group: StatusGroup | undefined = totals[game.status];
      if (group === undefined) {
        continue;
      }
      group.count += 1;
      group.seconds += game.importedPlaytimeSeconds;
      const sessions: PlaySession[] = view.sessionsByGame[game.id] === undefined ? [] : view.sessionsByGame[game.id];
      for (let j = 0; j < sessions.length; j++) {
        group.sessions += 1;
        group.seconds += sessions[j].durationSeconds;
      }
    }
    const result: StatusGroup[] = [];
    for (let i = 0; i < order.length; i++) {
      result.push(totals[order[i]]);
    }
    return result;
  }

  static periodTotals(dataset: StatsDataset, from: string, to: string): PeriodTotals {
    const view: StatsView = buildView(dataset);
    const totals: PeriodTotals = {
      from: from, to: to, localSeconds: 0, importedSeconds: 0, totalSeconds: 0,
      sessions: 0, activeDays: 0, gamesPlayed: 0, completed: 0, added: 0
    };
    const days: Set<string> = new Set<string>();
    const played: Set<string> = new Set<string>();
    const keys: string[] = Object.keys(view.games);
    for (let i = 0; i < keys.length; i++) {
      const game: Game = view.games[keys[i]];
      const created: string = CivilDate.fromDate(new Date(Date.parse(game.createdAt)));
      if (inRange(created, from, to)) {
        totals.added += 1;
        totals.importedSeconds += game.importedPlaytimeSeconds;
      }
      if (game.status === 'completed' && game.completedAt !== null && inRange(game.completedAt, from, to)) {
        totals.completed += 1;
      }
    }
    for (let i = 0; i < view.sessions.length; i++) {
      const session: PlaySession = view.sessions[i];
      if (!inRange(session.playedOn, from, to)) {
        continue;
      }
      totals.localSeconds += session.durationSeconds;
      totals.sessions += 1;
      days.add(session.playedOn);
      played.add(session.gameId);
    }
    totals.totalSeconds = totals.localSeconds + totals.importedSeconds;
    totals.activeDays = days.size;
    totals.gamesPlayed = played.size;
    return totals;
  }

  static comparePeriods(
    dataset: StatsDataset,
    currentFrom: string,
    currentTo: string,
    previousFrom: string,
    previousTo: string
  ): PeriodComparison {
    const current: PeriodTotals = Statistics.periodTotals(dataset, currentFrom, currentTo);
    const previous: PeriodTotals = Statistics.periodTotals(dataset, previousFrom, previousTo);
    const secondsDelta: number = current.totalSeconds - previous.totalSeconds;
    const sessionsDelta: number = current.sessions - previous.sessions;
    return {
      current: current,
      previous: previous,
      secondsDelta: secondsDelta,
      sessionsDelta: sessionsDelta,
      secondsChange: previous.totalSeconds > 0 ? secondsDelta / previous.totalSeconds : 0,
      sessionsChange: previous.sessions > 0 ? sessionsDelta / previous.sessions : 0
    };
  }

  static backlogSeries(
    dataset: StatsDataset,
    granularity: string,
    from: string,
    to: string,
    firstWeekday: number = 1
  ): BacklogPoint[] {
    const view: StatsView = buildView(dataset);
    const points: BacklogPoint[] = [];
    let cursor: string = Statistics.bucketStart(from, granularity, firstWeekday);
    while (cursor <= to) {
      let reference: string = Statistics.bucketEnd(cursor, granularity);
      if (reference > to) {
        reference = to;
      }
      const point: BacklogPoint = { date: reference, backlog: 0, completed: 0 };
      const keys: string[] = Object.keys(view.games);
      for (let i = 0; i < keys.length; i++) {
        const game: Game = view.games[keys[i]];
        const created: string = CivilDate.fromDate(new Date(Date.parse(game.createdAt)));
        if (created > reference) {
          continue;
        }
        if (game.status !== 'backlog') {
          continue;
        }
        if (game.startedAt !== null && game.startedAt <= reference) {
          continue;
        }
        if (game.completedAt !== null && game.completedAt <= reference) {
          continue;
        }
        point.backlog += 1;
      }
      for (let i = 0; i < keys.length; i++) {
        const game: Game = view.games[keys[i]];
        if (game.completedAt !== null && game.completedAt <= reference) {
          point.completed += 1;
        }
      }
      points.push(point);
      cursor = Statistics.nextBucket(cursor, granularity);
    }
    return points;
  }

  static emptyState(dataset: StatsDataset): StatsEmptyState {
    const view: StatsView = buildView(dataset);
    const state: StatsEmptyState = {
      noGames: Object.keys(view.games).length === 0,
      noSessions: view.sessions.length === 0,
      onlyImported: false,
      canShowDateStats: false
    };
    if (state.noGames) {
      return state;
    }
    state.onlyImported = state.noSessions;
    state.canShowDateStats = !state.noSessions;
    return state;
  }

  static previousPeriod(from: string, to: string): string[] {
    const startOfMonth: string = CivilDate.startOfMonth(from);
    const lastOfMonth: string = CivilDate.lastDayOfMonth(from);
    if (from === startOfMonth && to === lastOfMonth) {
      const previousStart: string = CivilDate.addMonths(from, -1);
      return [previousStart, CivilDate.lastDayOfMonth(previousStart)];
    }
    if (from === CivilDate.startOfYear(from) && to === `${from.substring(0, 4)}-12-31`) {
      const year: number = Number(from.substring(0, 4)) - 1;
      return [`${year}-01-01`, `${year}-12-31`];
    }
    const length: number = daysInRange(from, to);
    const end: string = CivilDate.addDays(from, -1);
    return [CivilDate.addDays(end, -(length - 1)), end];
  }
}
