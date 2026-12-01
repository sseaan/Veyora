import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { Device } from '../../domain/Models';
import { nowIso } from '../../domain/Time';
import { Settings } from '../../data/Settings';
import { LocalSnapshot, SyncStore } from '../../data/SyncStore';
import { DeviceIdentity } from '../../data/DeviceIdentity';
import { SyncException, HttpTransport } from './HttpTransport';
import { SyncTransport } from './Transport';
import { BackendSecrets } from './Credentials';
import { FileTransport } from './file/FileTransport';
import {
  S3Configuration, S3ObjectStore, defaultS3Configuration, validateS3Configuration
} from './file/S3Store';
import {
  WebDavConfiguration, WebDavObjectStore, defaultWebDavConfiguration, validateWebDavConfiguration
} from './file/WebDavStore';
import { FileSnapshot } from './file/Manifest';

export const BACKEND_GO: string = 'go';
export const BACKEND_S3: string = 's3';
export const BACKEND_WEBDAV: string = 'webdav';
export const BACKENDS: string[] = [BACKEND_GO, BACKEND_S3, BACKEND_WEBDAV];

export interface BackendSettings {
  kind: string;
  goServerURL: string;
  s3: S3Configuration;
  webdav: WebDavConfiguration;
}

export interface SwitchPlan {
  from: string;
  to: string;
  requiresConfirmation: boolean;
  pendingUploads: number;
  localGames: number;
  warnings: string[];
}

export function backendLabel(kind: string): string {
  if (kind === BACKEND_S3) {
    return 'S3 兼容存储';
  }
  if (kind === BACKEND_WEBDAV) {
    return 'WebDAV';
  }
  return '自部署服务';
}

export function backendDetail(kind: string): string {
  if (kind === BACKEND_S3) {
    return '对象存储 + 客户端加密（口令不上传）';
  }
  if (kind === BACKEND_WEBDAV) {
    return '任意 WebDAV 目录 + 客户端加密（口令不上传）';
  }
  return 'Go 服务 + SQLite，令牌认证，依赖 HTTPS';
}

export function backendRequiresPassphrase(kind: string): boolean {
  return kind === BACKEND_S3 || kind === BACKEND_WEBDAV;
}

export function emptyBackendSettings(): BackendSettings {
  return {
    kind: BACKEND_GO,
    goServerURL: '',
    s3: defaultS3Configuration(),
    webdav: defaultWebDavConfiguration()
  };
}

const KEY_BACKEND: string = 'sync.backend';
const KEY_CONFIGURED: string = 'sync.backendConfigured';
const KEY_SERVER_URL: string = 'sync.serverURL';
const KEY_S3: string = 'sync.s3.config';
const KEY_WEBDAV: string = 'sync.webdav.config';
const KEY_PREVIOUS: string = 'sync.previousBackend';
const KEY_SWITCHED_AT: string = 'sync.backendSwitchedAt';

/** Persistence and transport construction for the three interchangeable backends. */
export class Backends {
  static async load(context: common.Context): Promise<BackendSettings> {
    const settings: BackendSettings = emptyBackendSettings();
    const kind: string | null = await Settings.get(context, KEY_BACKEND);
    if (kind !== null) {
      settings.kind = kind;
    }
    const serverURL: string | null = await Settings.get(context, KEY_SERVER_URL);
    if (serverURL !== null) {
      settings.goServerURL = serverURL;
    }
    const s3Text: string | null = await Settings.get(context, KEY_S3);
    if (s3Text !== null && s3Text.length > 0) {
      try {
        settings.s3 = JSON.parse(s3Text) as S3Configuration;
      } catch (error) {
        settings.s3 = defaultS3Configuration();
      }
    }
    const webdavText: string | null = await Settings.get(context, KEY_WEBDAV);
    if (webdavText !== null && webdavText.length > 0) {
      try {
        settings.webdav = JSON.parse(webdavText) as WebDavConfiguration;
      } catch (error) {
        settings.webdav = defaultWebDavConfiguration();
      }
    }
    return settings;
  }

  static async configuredKind(context: common.Context): Promise<string | null> {
    const configured: string | null = await Settings.get(context, KEY_CONFIGURED);
    if (configured === '0') {
      return null;
    }
    const kind: string | null = await Settings.get(context, KEY_BACKEND);
    if (kind !== null) {
      return kind;
    }
    const serverURL: string | null = await Settings.get(context, KEY_SERVER_URL);
    return serverURL === null || serverURL.length === 0 ? null : BACKEND_GO;
  }

  /** Keeps every backend's form values; only `sync.backend` selects the active one. */
  static async save(context: common.Context, settings: BackendSettings): Promise<void> {
    await Settings.set(context, KEY_BACKEND, settings.kind);
    await Settings.set(context, KEY_CONFIGURED, '1');
    await Settings.set(context, KEY_SERVER_URL, settings.goServerURL.length === 0 ? null : settings.goServerURL);
    await Settings.set(context, KEY_S3, JSON.stringify(settings.s3));
    await Settings.set(context, KEY_WEBDAV, JSON.stringify(settings.webdav));
  }

  static async markDisconnected(context: common.Context): Promise<void> {
    await Settings.set(context, KEY_CONFIGURED, '0');
    await Settings.set(context, KEY_BACKEND, null);
    await Settings.set(context, KEY_SERVER_URL, null);
    await Settings.set(context, 'sync.resume', null);
    await SyncStore.setRegistered(context, false);
  }

  static async previousKind(context: common.Context): Promise<string | null> {
    return Settings.get(context, KEY_PREVIOUS);
  }

  /** Clears the applied-stream position while keeping the library and outbox. */
  static async resetSyncState(context: common.Context, previousKind: string): Promise<void> {
    await SyncStore.setCursor(context, {});
    await SyncStore.setResumeToken(context, '');
    await SyncStore.setRegistered(context, false);
    await Settings.set(context, KEY_SWITCHED_AT, nowIso());
    await Settings.set(context, KEY_PREVIOUS, previousKind);
  }

  static async switchPlan(context: common.Context, to: string): Promise<SwitchPlan> {
    const from: string | null = await Backends.configuredKind(context);
    const pending: number = await SyncStore.pendingCount(context);
    const games: number = (await SyncStore.gameCount(context));
    const warnings: string[] = [];
    if (pending > 0) {
      warnings.push(`${pending} 条本地操作将上传到新的后端`);
    }
    if (backendRequiresPassphrase(to)) {
      warnings.push('S3 / WebDAV 使用客户端加密：口令丢失后远端数据无法恢复');
    }
    if (from !== null && from !== to) {
      warnings.push('新后端已有的数据会被拉取并与本地库合并，本地数据不会被删除');
    }
    return {
      from: from === null ? '' : from,
      to: to,
      requiresConfirmation: from !== null && from !== to,
      pendingUploads: pending,
      localGames: games,
      warnings: warnings
    };
  }

  /** Builds the transport for a backend, with a snapshot provider for file backends. */
  static async makeTransport(
    context: common.Context,
    settings: BackendSettings,
    secrets: BackendSecrets
  ): Promise<SyncTransport> {
    if (settings.kind === BACKEND_GO) {
      const url: string = settings.goServerURL.trim();
      if (url.length === 0) {
        throw new SyncException('invalid_configuration', '请填写同步服务地址', false);
      }
      if (secrets.goToken.length === 0) {
        throw new SyncException('invalid_configuration', '请填写同步令牌', false);
      }
      return new HttpTransport(url, secrets.goToken);
    }

    if (settings.kind === BACKEND_S3) {
      if (secrets.s3SecretAccessKey.length === 0) {
        throw new SyncException('invalid_configuration', '请填写 S3 Secret Access Key', false);
      }
      Backends.validatePassphrase(secrets.passphrase);
      const validated: S3Configuration = validateS3Configuration(settings.s3);
      const store: S3ObjectStore = new S3ObjectStore(validated, secrets.s3SecretAccessKey);
      return new FileTransport(
        store,
        validated.prefix,
        secrets.passphrase,
        500,
        20,
        3,
        (): Promise<FileSnapshot> => Backends.snapshot(context)
      );
    }

    if (secrets.webdavPassword.length === 0) {
      throw new SyncException('invalid_configuration', '请填写 WebDAV 密码或应用密码', false);
    }
    Backends.validatePassphrase(secrets.passphrase);
    const validated: WebDavConfiguration = validateWebDavConfiguration(settings.webdav);
    const store: WebDavObjectStore = new WebDavObjectStore(validated, secrets.webdavPassword);
    return new FileTransport(
      store,
      validated.prefix,
      secrets.passphrase,
      500,
      20,
      3,
      (): Promise<FileSnapshot> => Backends.snapshot(context)
    );
  }

  static validatePassphrase(passphrase: string): void {
    if (passphrase.length < 8) {
      throw new SyncException('invalid_configuration', '同步口令至少 8 个字符，且无法找回', false);
    }
  }

  static async snapshot(context: common.Context): Promise<FileSnapshot> {
    const local: LocalSnapshot = await SyncStore.localSnapshot(context);
    const device: Device = DeviceIdentity.current();
    return {
      schemaVersion: 1,
      format: 'sync-v1',
      snapshotId: util.generateRandomUUID(true),
      createdAt: nowIso(),
      deviceId: device.deviceId,
      cursor: local.cursor,
      games: local.games,
      sessions: local.sessions
    };
  }
}
