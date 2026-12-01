import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { SyncException } from '../sync/HttpTransport';

/** Steam Web API subset. Mirrors SteamClient.swift; the key is never logged. */
export interface SteamProfile {
  steamid: string;
  personaname: string;
  avatarfull?: string;
  profileurl?: string;
}

export interface SteamOwnedGame {
  appid: number;
  name?: string;
  playtime_forever?: number;
  playtime_2weeks?: number;
  rtime_last_played?: number;
  img_icon_url?: string;
}

export interface SteamGenre {
  id: string;
  description: string;
}

export interface SteamReleaseDate {
  coming_soon: boolean;
  date: string;
}

export interface SteamAppDetails {
  type?: string;
  name?: string;
  header_image?: string;
  genres?: SteamGenre[];
  release_date?: SteamReleaseDate;
}

interface PlayersBody {
  players?: SteamProfile[];
}

interface PlayersEnvelope {
  response: PlayersBody;
}

interface OwnedGamesBody {
  game_count?: number;
  games?: SteamOwnedGame[];
}

interface OwnedGamesEnvelope {
  response: OwnedGamesBody;
}

interface AppDetailsEntry {
  success: boolean;
  data?: SteamAppDetails;
}

export const STEAM_CDN: string = 'https://cdn.cloudflare.steamstatic.com/steam/apps';

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve: () => void) => {
    setTimeout(resolve, ms);
  });
}

/** Thin Steam Web API client with bounded retries. */
export class SteamClient {
  private apiKey: string;

  constructor(apiKey: string) {
    this.apiKey = apiKey.trim();
  }

  static isValidSteamID(value: string): boolean {
    const trimmed: string = value.trim();
    if (trimmed.length !== 17) {
      return false;
    }
    for (let i = 0; i < trimmed.length; i++) {
      const code: number = trimmed.charCodeAt(i);
      if (code < 48 || code > 57) {
        return false;
      }
    }
    return true;
  }

  static isValidAPIKey(value: string): boolean {
    const trimmed: string = value.trim();
    if (trimmed.length !== 32) {
      return false;
    }
    for (let i = 0; i < trimmed.length; i++) {
      const ch: string = trimmed.charAt(i).toLowerCase();
      const isHex: boolean = (ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'f');
      if (!isHex) {
        return false;
      }
    }
    return true;
  }

  static validate(steamID: string, apiKey: string): void {
    if (!SteamClient.isValidSteamID(steamID)) {
      throw new SyncException('steam_invalid_steamid', 'SteamID 必须是 17 位数字', false);
    }
    if (!SteamClient.isValidAPIKey(apiKey)) {
      throw new SyncException('steam_invalid_key_format', 'Steam API Key 必须是 32 位十六进制字符', false);
    }
  }

  async profile(steamID: string): Promise<SteamProfile> {
    SteamClient.validate(steamID, this.apiKey);
    const url: string =
      `https://api.steampowered.com/ISteamUser/GetPlayerSummaries/v2/?key=${encodeURIComponent(this.apiKey)}` +
      `&steamids=${encodeURIComponent(steamID)}&format=json`;
    const text: string = await this.get(url);
    const envelope: PlayersEnvelope = JSON.parse(text) as PlayersEnvelope;
    const players: SteamProfile[] | undefined = envelope.response.players;
    if (players === undefined || players.length === 0) {
      throw new SyncException('steam_unknown_user', '找不到这个 SteamID，或资料不可见', false);
    }
    return players[0];
  }

  async ownedGames(steamID: string): Promise<SteamOwnedGame[]> {
    SteamClient.validate(steamID, this.apiKey);
    const url: string =
      `https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/?key=${encodeURIComponent(this.apiKey)}` +
      `&steamid=${encodeURIComponent(steamID)}&include_appinfo=1&include_played_free_games=1&format=json`;
    const text: string = await this.get(url);
    const envelope: OwnedGamesEnvelope = JSON.parse(text) as OwnedGamesEnvelope;
    if (envelope.response.game_count === undefined) {
      throw new SyncException('steam_private_profile', '无法读取游戏库：Steam 资料可能为私有', true);
    }
    const games: SteamOwnedGame[] | undefined = envelope.response.games;
    return games === undefined ? [] : games;
  }

  async appDetails(appID: string): Promise<SteamAppDetails | null> {
    const url: string = 'https://store.steampowered.com/api/appdetails?' +
      `appids=${encodeURIComponent(appID)}&l=english&filters=basic,genres,release_date`;
    const text: string = await this.get(url);
    const decoded: Record<string, AppDetailsEntry> = JSON.parse(text) as Record<string, AppDetailsEntry>;
    const entry: AppDetailsEntry | undefined = decoded[appID];
    if (entry === undefined || !entry.success || entry.data === undefined) {
      return null;
    }
    return entry.data;
  }

  private async get(url: string): Promise<string> {
    let attempt: number = 0;
    while (true) {
      attempt += 1;
      const client: http.HttpRequest = http.createHttp();
      try {
        const options: http.HttpRequestOptions = {
          method: http.RequestMethod.GET,
          header: { 'Accept': 'application/json' },
          expectDataType: http.HttpDataType.STRING,
          connectTimeout: 15000,
          readTimeout: 20000
        };
        const response: http.HttpResponse = await client.request(url, options);
        const status: number = response.responseCode;
        const text: string = typeof response.result === 'string'
          ? response.result as string
          : JSON.stringify(response.result);
        if (status >= 200 && status < 300) {
          return text;
        }
        if (status === 401 || status === 403) {
          throw new SyncException('steam_invalid_key', 'API Key 无效或已撤销', false);
        }
        if (status === 400) {
          throw new SyncException('steam_invalid_steamid', 'SteamID 格式不被接受', false);
        }
        if (status === 429) {
          if (attempt < 3) {
            await sleep(1200 * attempt);
            continue;
          }
          throw new SyncException('steam_rate_limited', 'Steam 限流，请稍后再试', true);
        }
        if (status >= 500 && attempt < 3) {
          await sleep(600 * attempt);
          continue;
        }
        throw new SyncException('steam_unavailable', `Steam 暂时不可用：HTTP ${status}`, true);
      } catch (error) {
        if (error instanceof SyncException) {
          throw error as SyncException;
        }
        if (attempt < 3) {
          await sleep(600 * attempt);
          continue;
        }
        const failure: BusinessError = error as BusinessError;
        const message: string = failure.message === undefined ? '网络不可用' : failure.message;
        throw new SyncException('offline', `网络不可用：${message}`, true, true);
      } finally {
        client.destroy();
      }
    }
  }
}
