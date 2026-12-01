import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Game } from '../../domain/Models';
import { GameDraft, GameStore } from '../../data/GameStore';
import { SteamStore } from '../../data/SteamStore';
import { nowIso, isoToMillis } from '../../domain/Time';
import { SyncException } from '../sync/HttpTransport';
import {
  STEAM_CDN, SteamAppDetails, SteamClient, SteamOwnedGame
} from './SteamClient';

export const STEAM_PLATFORM: string = 'Steam';
const METADATA_TTL_MS: number = 7 * 24 * 3600 * 1000;

// MARK: - Mapping

export interface SteamImported {
  appId: string;
  title: string;
  titleFallback: boolean;
  coverURL: string;
  platformNames: string[];
  playtimeSeconds: number;
  recentTwoWeeksSeconds: number;
}

export interface SteamExistingState {
  gameId: string;
  title: string;
  titleAtImport: string | null;
  coverURL: string | null;
  platformNames: string[];
  importedPlaytimeSeconds: number;
  deleted: boolean;
}

export interface SteamDecision {
  action: string;
  reason: string;
  gameId: string;
  title: string | null;
  setTitle: boolean;
  coverURL: string | null;
  setCover: boolean;
  platformNames: string[];
  setPlatforms: boolean;
  importedPlaytimeSeconds: number;
  setPlaytime: boolean;
}

export interface SteamMetadata {
  genres: string[];
  releaseYear: number | null;
  coverURL: string;
  type: string;
}

export interface SteamMetadataUpdate {
  genres: string[];
  setGenres: boolean;
  releaseYear: number | null;
  setReleaseYear: boolean;
  coverURL: string;
  setCover: boolean;
  changed: boolean;
}

function dedupe(values: string[]): string[] {
  const seen: Set<string> = new Set<string>();
  const result: string[] = [];
  for (let i = 0; i < values.length; i++) {
    const trimmed: string = values[i].trim();
    if (trimmed.length === 0 || seen.has(trimmed)) {
      continue;
    }
    seen.add(trimmed);
    result.push(trimmed);
  }
  return result;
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

export class SteamMapping {
  static coverURL(appID: number): string {
    return `${STEAM_CDN}/${appID}/header.jpg`;
  }

  static imported(game: SteamOwnedGame): SteamImported {
    const raw: string = game.name === undefined ? '' : game.name.trim();
    const fallback: boolean = raw.length === 0;
    return {
      appId: game.appid.toString(),
      title: fallback ? `App ${game.appid}` : raw,
      titleFallback: fallback,
      coverURL: SteamMapping.coverURL(game.appid),
      platformNames: [STEAM_PLATFORM],
      playtimeSeconds: Math.max(0, game.playtime_forever === undefined ? 0 : game.playtime_forever) * 60,
      recentTwoWeeksSeconds: Math.max(0, game.playtime_2weeks === undefined ? 0 : game.playtime_2weeks) * 60
    };
  }

  /** Mirrors `steam.Decide`: only import-owned fields, title protected by marker. */
  static decide(existing: SteamExistingState | null, imported: SteamImported): SteamDecision {
    if (existing === null) {
      return {
        action: 'create', reason: '', gameId: '',
        title: imported.title, setTitle: true,
        coverURL: imported.coverURL, setCover: true,
        platformNames: imported.platformNames, setPlatforms: true,
        importedPlaytimeSeconds: imported.playtimeSeconds, setPlaytime: true
      };
    }
    if (existing.deleted) {
      return {
        action: 'skip', reason: 'deleted_locally', gameId: existing.gameId,
        title: null, setTitle: false, coverURL: null, setCover: false,
        platformNames: [], setPlatforms: false,
        importedPlaytimeSeconds: 0, setPlaytime: false
      };
    }

    const decision: SteamDecision = {
      action: 'unchanged', reason: 'no_changes', gameId: existing.gameId,
      title: null, setTitle: false, coverURL: null, setCover: false,
      platformNames: [], setPlatforms: false,
      importedPlaytimeSeconds: 0, setPlaytime: false
    };
    const marker: string = existing.titleAtImport === null ? '' : existing.titleAtImport;
    if (marker.length > 0 && existing.title === marker && imported.title !== existing.title) {
      decision.title = imported.title;
      decision.setTitle = true;
    }
    const existingCover: string = existing.coverURL === null ? '' : existing.coverURL;
    if (imported.coverURL.length > 0 && imported.coverURL !== existingCover) {
      decision.coverURL = imported.coverURL;
      decision.setCover = true;
    }
    if (imported.playtimeSeconds !== existing.importedPlaytimeSeconds) {
      decision.importedPlaytimeSeconds = imported.playtimeSeconds;
      decision.setPlaytime = true;
    }
    let hasSteamPlatform: boolean = false;
    for (let i = 0; i < existing.platformNames.length; i++) {
      if (existing.platformNames[i].toLowerCase() === STEAM_PLATFORM.toLowerCase()) {
        hasSteamPlatform = true;
        break;
      }
    }
    if (!hasSteamPlatform) {
      decision.platformNames = dedupe([STEAM_PLATFORM].concat(existing.platformNames));
      decision.setPlatforms = true;
    }
    if (decision.setTitle || decision.setCover || decision.setPlaytime || decision.setPlatforms) {
      decision.action = 'update';
      decision.reason = '';
    }
    return decision;
  }

  static releaseYear(date: string): number | null {
    const matches: RegExpMatchArray | null = date.match(/(19[5-9]\d|20\d{2}|21\d{2}|2200)/);
    if (matches === null) {
      return null;
    }
    const year: number = Number(matches[0]);
    if (Number.isNaN(year) || year < 1950 || year > 2200) {
      return null;
    }
    return year;
  }

  static metadata(details: SteamAppDetails): SteamMetadata {
    const genres: string[] = [];
    if (details.genres !== undefined) {
      for (let i = 0; i < details.genres.length; i++) {
        const description: string = details.genres[i].description;
        if (description !== undefined && description.trim().length > 0) {
          genres.push(description);
        }
      }
    }
    const releaseYear: number | null = details.release_date === undefined
      ? null
      : SteamMapping.releaseYear(details.release_date.date);
    return {
      genres: dedupe(genres),
      releaseYear: releaseYear,
      coverURL: details.header_image === undefined ? '' : details.header_image.trim(),
      type: details.type === undefined ? '' : details.type
    };
  }

  static mergeMetadata(
    existingGenres: string[],
    existingYear: number | null,
    existingCover: string | null,
    meta: SteamMetadata
  ): SteamMetadataUpdate {
    const update: SteamMetadataUpdate = {
      genres: existingGenres,
      setGenres: false,
      releaseYear: existingYear,
      setReleaseYear: false,
      coverURL: existingCover === null ? '' : existingCover,
      setCover: false,
      changed: false
    };
    if (meta.genres.length > 0 && !equalStrings(dedupe(existingGenres), meta.genres)) {
      update.genres = meta.genres;
      update.setGenres = true;
    }
    if (meta.releaseYear !== null && existingYear !== meta.releaseYear) {
      update.releaseYear = meta.releaseYear;
      update.setReleaseYear = true;
    }
    if (meta.coverURL.length > 0 && meta.coverURL !== (existingCover === null ? '' : existingCover)) {
      update.coverURL = meta.coverURL;
      update.setCover = true;
    }
    update.changed = update.setGenres || update.setReleaseYear || update.setCover;
    return update;
  }
}

// MARK: - Preview and report

export interface SteamImportCandidate {
  imported: SteamImported;
  decision: SteamDecision;
}

export interface SteamImportPreview {
  personaName: string;
  steamId: string;
  candidates: SteamImportCandidate[];
  warnings: string[];
  added: number;
  updated: number;
  unchanged: number;
  skipped: number;
  totalImportedSeconds: number;
}

export interface SteamImportIssue {
  appId: string;
  title: string | null;
  reason: string;
  retryable: boolean;
}

export interface SteamImportReport {
  startedAt: string;
  finishedAt: string;
  added: number;
  updated: number;
  unchanged: number;
  skipped: SteamImportIssue[];
  failed: SteamImportIssue[];
  totalImportedSeconds: number;
}

export function reportSummary(report: SteamImportReport): string {
  return `新增 ${report.added} · 更新 ${report.updated} · 无变化 ${report.unchanged} · ` +
    `跳过 ${report.skipped.length} · 失败 ${report.failed.length}`;
}

function toExisting(game: Game, marker: string | null): SteamExistingState {
  return {
    gameId: game.id,
    title: game.title,
    titleAtImport: marker,
    coverURL: game.coverURL,
    platformNames: game.platformNames,
    importedPlaytimeSeconds: game.importedPlaytimeSeconds,
    deleted: game.deletedAt !== null
  };
}

export class SteamImportService {
  static async preview(
    context: common.Context,
    steamID: string,
    apiKey: string,
    client: SteamClient | null = null
  ): Promise<SteamImportPreview> {
    const api: SteamClient = client === null ? new SteamClient(apiKey) : client;
    const profile = await api.profile(steamID);
    const owned: SteamOwnedGame[] = await api.ownedGames(steamID);
    owned.sort((left: SteamOwnedGame, right: SteamOwnedGame): number => {
      const leftTime: number = left.playtime_forever === undefined ? 0 : left.playtime_forever;
      const rightTime: number = right.playtime_forever === undefined ? 0 : right.playtime_forever;
      if (leftTime !== rightTime) {
        return rightTime - leftTime;
      }
      return (left.name === undefined ? '' : left.name).localeCompare(right.name === undefined ? '' : right.name);
    });

    const candidates: SteamImportCandidate[] = [];
    let fallbackCount: number = 0;
    let deletedCount: number = 0;
    let added: number = 0;
    let updated: number = 0;
    let unchanged: number = 0;
    let skipped: number = 0;
    let totalSeconds: number = 0;

    for (let i = 0; i < owned.length; i++) {
      const imported: SteamImported = SteamMapping.imported(owned[i]);
      if (imported.titleFallback) {
        fallbackCount += 1;
      }
      totalSeconds += imported.playtimeSeconds;
      const game: Game | null = await SteamStore.gameBySteamId(context, imported.appId);
      const marker: string | null = game === null ? null : await SteamStore.titleAtImport(context, game.id);
      const decision: SteamDecision = SteamMapping.decide(game === null ? null : toExisting(game, marker), imported);
      if (decision.action === 'create') {
        added += 1;
      } else if (decision.action === 'update') {
        updated += 1;
      } else if (decision.action === 'skip') {
        skipped += 1;
        deletedCount += 1;
      } else {
        unchanged += 1;
      }
      candidates.push({ imported: imported, decision: decision });
    }

    const warnings: string[] = [];
    if (owned.length === 0) {
      warnings.push('这个账号没有可导入的游戏。');
    }
    if (fallbackCount > 0) {
      warnings.push(`${fallbackCount} 个游戏没有名称，已用 App <id> 占位。`);
    }
    if (deletedCount > 0) {
      warnings.push(`${deletedCount} 个游戏在本地已删除，导入不会复活它们。`);
    }
    warnings.push('Steam 不提供历史逐次会话：累计时长会单独计入总览，不生成播放日期。');

    return {
      personaName: profile.personaname,
      steamId: profile.steamid,
      candidates: candidates,
      warnings: warnings,
      added: added,
      updated: updated,
      unchanged: unchanged,
      skipped: skipped,
      totalImportedSeconds: totalSeconds
    };
  }

  static async apply(context: common.Context, preview: SteamImportPreview): Promise<SteamImportReport> {
    const startedAt: string = nowIso();
    let added: number = 0;
    let updated: number = 0;
    let unchanged: number = 0;
    const skipped: SteamImportIssue[] = [];
    const failed: SteamImportIssue[] = [];
    let totalSeconds: number = 0;

    for (let i = 0; i < preview.candidates.length; i++) {
      const imported: SteamImported = preview.candidates[i].imported;
      totalSeconds += imported.playtimeSeconds;
      try {
        const existing: Game | null = await SteamStore.gameBySteamId(context, imported.appId);
        const marker: string | null = existing === null ? null : await SteamStore.titleAtImport(context, existing.id);
        const decision: SteamDecision = SteamMapping.decide(
          existing === null ? null : toExisting(existing, marker),
          imported
        );

        if (decision.action === 'create') {
          const draft: GameDraft = {
            title: imported.title,
            source: 'steam',
            sourceGameId: imported.appId,
            coverURL: imported.coverURL,
            coverArtURL: null,
            heroArtURL: null,
            artworkAttribution: null,
            artworkSourceURL: null,
            platformNames: imported.platformNames,
            status: 'backlog',
            rating: null,
            tags: [],
            genres: [],
            releaseYear: null,
            startedAt: null,
            completedAt: null,
            notes: null,
            importedPlaytimeSeconds: imported.playtimeSeconds
          };
          const created: Game = await GameStore.create(context, draft);
          await SteamStore.setTitleAtImport(context, created.id, imported.title);
          added += 1;
        } else if (decision.action === 'update') {
          const gameId: string = decision.gameId;
          await GameStore.update(context, gameId, (game: Game): void => {
            if (decision.setTitle && decision.title !== null) {
              game.title = decision.title;
            }
            if (decision.setCover && decision.coverURL !== null) {
              game.coverURL = decision.coverURL;
            }
            if (decision.setPlatforms) {
              game.platformNames = decision.platformNames;
            }
            if (decision.setPlaytime) {
              game.importedPlaytimeSeconds = decision.importedPlaytimeSeconds;
            }
          });
          if (decision.setTitle) {
            await SteamStore.setTitleAtImport(context, gameId, imported.title);
          } else if (existing !== null && existing.title === imported.title) {
            await SteamStore.setTitleAtImport(context, gameId, imported.title);
          }
          updated += 1;
        } else if (decision.action === 'skip') {
          skipped.push({
            appId: imported.appId,
            title: imported.title,
            reason: decision.reason.length === 0 ? 'skipped' : decision.reason,
            retryable: false
          });
        } else {
          if (existing !== null && existing.title === imported.title && marker === null) {
            await SteamStore.setTitleAtImport(context, existing.id, imported.title);
          }
          unchanged += 1;
        }
      } catch (error) {
        const failure: Error = error as Error;
        failed.push({
          appId: imported.appId,
          title: imported.title,
          reason: failure.message === undefined ? '写入失败' : failure.message,
          retryable: true
        });
      }
    }

    const report: SteamImportReport = {
      startedAt: startedAt,
      finishedAt: nowIso(),
      added: added,
      updated: updated,
      unchanged: unchanged,
      skipped: skipped,
      failed: failed,
      totalImportedSeconds: totalSeconds
    };
    await SteamStore.saveLastReport(context, JSON.stringify(report));
    return report;
  }

  /** On-demand store metadata with a 7-day cache; returns null when skipped. */
  static async refreshMetadata(
    context: common.Context,
    gameID: string,
    apiKey: string,
    force: boolean = false
  ): Promise<SteamAppDetails | null> {
    const game: Game | null = await GameStore.get(context, gameID);
    if (game === null || game.source !== 'steam' || game.sourceGameId === null) {
      return null;
    }
    const appID: string = game.sourceGameId;
    if (appID.length === 0) {
      return null;
    }
    if (!force) {
      const fetchedAt: string | null = await SteamStore.metadataAt(context, gameID);
      const millis: number = isoToMillis(fetchedAt);
      if (millis > 0 && Date.now() - millis < METADATA_TTL_MS) {
        return null;
      }
    }

    const client: SteamClient = new SteamClient(apiKey);
    const details: SteamAppDetails | null = await client.appDetails(appID);
    if (details === null) {
      throw new SyncException('steam_details_unavailable', 'Steam 没有提供该游戏的商店信息', true);
    }
    const update: SteamMetadataUpdate = SteamMapping.mergeMetadata(
      game.genres,
      game.releaseYear,
      game.coverURL,
      SteamMapping.metadata(details)
    );
    if (update.changed) {
      await GameStore.update(context, gameID, (target: Game): void => {
        if (update.setGenres) {
          target.genres = update.genres;
        }
        if (update.setReleaseYear) {
          target.releaseYear = update.releaseYear;
        }
        if (update.setCover) {
          target.coverURL = update.coverURL;
        }
      });
    }
    await SteamStore.markMetadataFetched(context, gameID);
    return details;
  }
}
