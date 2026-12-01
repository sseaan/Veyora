import { http } from '@kit.NetworkKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Game } from '../../domain/Models';
import { GameStore } from '../../data/GameStore';
import { SyncException } from '../sync/HttpTransport';

export const SGDB_GRID: string = 'grid';
export const SGDB_HERO: string = 'hero';
export const SGDB_BASE: string = 'https://www.steamgriddb.com/api/v2';
export const SGDB_SITE: string = 'https://steamgriddb.com';

export interface SGDBAuthor {
  name?: string;
  steam64?: string;
}

export interface SGDBImage {
  id: number;
  url: string;
  thumb?: string;
  width?: number;
  height?: number;
  style?: string;
  mime?: string;
  author?: SGDBAuthor;
}

interface SGDBEnvelope {
  success: boolean;
  data?: Object;
  errors?: string[];
}

interface CacheEntry {
  storedAt: number;
  images: SGDBImage[];
}

const CACHE_TTL_MS: number = 24 * 3600 * 1000;
const REQUEST_SPACING_MS: number = 300;

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}

export function previewURL(image: SGDBImage): string {
  return image.thumb === undefined || image.thumb.length === 0 ? image.url : image.thumb;
}

/**
 * SteamGridDB v2 artwork client. Only documented endpoints, 24 h in-memory
 * cache, 300 ms spacing and a bearer key that never leaves secure storage.
 */
export class SteamGridDBClient {
  private apiKey: string;
  private static cache: Map<string, CacheEntry> = new Map<string, CacheEntry>();
  private static lastRequestAt: number = 0;

  constructor(apiKey: string) {
    this.apiKey = apiKey.trim();
  }

  static isValidKey(value: string): boolean {
    return value.trim().length > 0;
  }

  static attribution(image: SGDBImage): string {
    if (image.author !== undefined && image.author.name !== undefined &&
      image.author.name.trim().length > 0) {
      return `SteamGridDB · ${image.author.name.trim()}`;
    }
    return 'SteamGridDB';
  }

  static sourceURL(image: SGDBImage, kind: string): string {
    return `${SGDB_SITE}/${kind === SGDB_GRID ? 'grid' : 'hero'}/${image.id}`;
  }

  async images(steamAppID: string, kind: string, force: boolean = false): Promise<SGDBImage[]> {
    const key: string = `${steamAppID}|${kind}`;
    const cached: CacheEntry | undefined = SteamGridDBClient.cache.get(key);
    if (!force && cached !== undefined && Date.now() - cached.storedAt < CACHE_TTL_MS) {
      return cached.images;
    }

    const gameID: number | null = await this.gameID(steamAppID);
    if (gameID === null) {
      SteamGridDBClient.cache.set(key, { storedAt: Date.now(), images: [] });
      return [];
    }

    let query: string = `types=static&mimes=image/png,image/jpeg&nsfw=false`;
    if (kind === SGDB_GRID) {
      query += '&dimensions=600x900&styles=alternate,white_logo,no_logo';
    }
    const endpoint: string = kind === SGDB_GRID ? 'grids' : 'heroes';
    const payload: Record<string, Object> = await this.request(`/${endpoint}/game/${gameID}?${query}`, true);
    const raw: Object[] = payload['data'] as Object[];
    const images: SGDBImage[] = [];
    for (let i = 0; i < raw.length; i++) {
      images.push(raw[i] as SGDBImage);
    }
    images.sort((left: SGDBImage, right: SGDBImage): number => {
      const leftWidth: number = left.width === undefined ? 0 : left.width;
      const rightWidth: number = right.width === undefined ? 0 : right.width;
      return rightWidth - leftWidth;
    });
    SteamGridDBClient.cache.set(key, { storedAt: Date.now(), images: images });
    return images;
  }

  private async gameID(steamAppID: string): Promise<number | null> {
    try {
      const payload: Record<string, Object> = await this.request(`/games/steam/${steamAppID}`, false);
      const data: Record<string, Object> = payload['data'] as Record<string, Object>;
      const id: Object = data['id'];
      return typeof id === 'number' ? id as number : null;
    } catch (error) {
      const failure: SyncException = error as SyncException;
      if (failure.code === 'sgdb_not_found') {
        return null;
      }
      throw failure;
    }
  }

  private static async gate(): Promise<void> {
    const wait: number = SteamGridDBClient.lastRequestAt + REQUEST_SPACING_MS - Date.now();
    if (wait > 0) {
      await sleep(wait);
    }
    SteamGridDBClient.lastRequestAt = Date.now();
  }

  /** `images` requests return a list; an empty list is not an error. */
  private async request(path: string, images: boolean): Promise<Record<string, Object>> {
    await SteamGridDBClient.gate();
    const client: http.HttpRequest = http.createHttp();
    try {
      const options: http.HttpRequestOptions = {
        method: http.RequestMethod.GET,
        header: {
          'Accept': 'application/json',
          'Authorization': `Bearer ${this.apiKey}`
        },
        expectDataType: http.HttpDataType.STRING,
        connectTimeout: 15000,
        readTimeout: 20000
      };
      const response: http.HttpResponse = await client.request(`${SGDB_BASE}${path}`, options);
      const status: number = response.responseCode;
      const text: string = typeof response.result === 'string'
        ? response.result as string
        : JSON.stringify(response.result);
      if (status === 401 || status === 403) {
        throw new SyncException('sgdb_invalid_key', 'SteamGridDB API Key 无效或已被撤销', false);
      }
      if (status === 404) {
        throw new SyncException('sgdb_not_found', 'SteamGridDB 没有这张游戏的艺术图', false);
      }
      if (status === 429) {
        throw new SyncException('sgdb_rate_limited', 'SteamGridDB 限流，请稍后再试', true);
      }
      if (status < 200 || status >= 300) {
        throw new SyncException('sgdb_unavailable', `SteamGridDB 暂时不可用：HTTP ${status}`, true);
      }
      let envelope: SGDBEnvelope;
      try {
        envelope = JSON.parse(text) as SGDBEnvelope;
      } catch (error) {
        throw new SyncException('sgdb_decoding', 'SteamGridDB 响应无法解析', false);
      }
      if (!envelope.success || envelope.data === undefined) {
        if (images) {
          // "success: false" means "no matches" for list endpoints.
          return { 'data': [] };
        }
        throw new SyncException('sgdb_not_found', 'SteamGridDB 没有这张游戏的艺术图', false);
      }
      return envelope as Object as Record<string, Object>;
    } catch (error) {
      if (error instanceof SyncException) {
        throw error as SyncException;
      }
      const failure: BusinessError = error as BusinessError;
      const message: string = failure.message === undefined ? '网络不可用' : failure.message;
      throw new SyncException('offline', `网络不可用：${message}`, true, true);
    } finally {
      client.destroy();
    }
  }
}

/** Writes the user's choice into the synced artwork fields. */
export class ArtworkService {
  static async apply(
    context: common.Context,
    gameId: string,
    kind: string,
    image: SGDBImage
  ): Promise<void> {
    const attribution: string = SteamGridDBClient.attribution(image);
    const source: string = SteamGridDBClient.sourceURL(image, kind);
    await GameStore.update(context, gameId, (game: Game): void => {
      if (kind === SGDB_GRID) {
        game.coverArtURL = image.url;
      } else {
        game.heroArtURL = image.url;
      }
      game.artworkAttribution = attribution;
      game.artworkSourceURL = source;
    });
  }

  static async reset(context: common.Context, gameId: string): Promise<void> {
    await GameStore.update(context, gameId, (game: Game): void => {
      game.coverArtURL = null;
      game.heroArtURL = null;
      game.artworkAttribution = null;
      game.artworkSourceURL = null;
    });
  }
}
