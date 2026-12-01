import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

const ALIAS_TOKEN: string = 'veyora.sync.token';
const ALIAS_S3_SECRET: string = 'veyora.sync.s3.secret';
const ALIAS_WEBDAV_PASSWORD: string = 'veyora.sync.webdav.password';
const ALIAS_PASSPHRASE: string = 'veyora.sync.passphrase';
const ALIAS_STEAM: string = 'veyora.steam.apiKey';
const ALIAS_SGDB: string = 'veyora.steamgriddb.apiKey';

/** Keys used with `Credentials.saveSecret` / `loadSecret`. */
export const SECRET_S3: string = 's3';
export const SECRET_WEBDAV: string = 'webdav';
export const SECRET_PASSPHRASE: string = 'passphrase';
export const SECRET_STEAM: string = 'steam';
export const SECRET_SGDB: string = 'steamgriddb';

/** All secrets for the configured backend. Never persisted outside the Asset Store. */
export interface BackendSecrets {
  goToken: string;
  s3SecretAccessKey: string;
  webdavPassword: string;
  passphrase: string;
}

export function emptySecrets(): BackendSecrets {
  return { goToken: '', s3SecretAccessKey: '', webdavPassword: '', passphrase: '' };
}

function encode(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

function aliasBytes(alias: string): Uint8Array {
  return encode(alias);
}

function queryMap(alias: string): asset.AssetMap {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, aliasBytes(alias));
  return query;
}

/**
 * Device-local secrets: sync token, S3 secret, WebDAV password and the sync
 * passphrase. They never enter the database, logs or synchronized data, and a
 * new device must enter them again.
 */
export class Credentials {
  private static async saveAlias(alias: string, value: string): Promise<void> {
    await Credentials.removeAlias(alias);
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, aliasBytes(alias));
    attributes.set(asset.Tag.SECRET, encode(value));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    await asset.add(attributes);
  }

  private static async loadAlias(alias: string): Promise<string | null> {
    try {
      const query: asset.AssetMap = queryMap(alias);
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const results: asset.AssetMap[] = await asset.query(query);
      if (results.length === 0) {
        return null;
      }
      const stored: Object | undefined = results[0].get(asset.Tag.SECRET);
      if (!(stored instanceof Uint8Array)) {
        return null;
      }
      const text: string = new util.TextDecoder('utf-8').decodeToString(stored as Uint8Array);
      return text.length === 0 ? null : text;
    } catch (error) {
      return null;
    }
  }

  private static async removeAlias(alias: string): Promise<void> {
    try {
      await asset.remove(queryMap(alias));
    } catch (error) {
      // Nothing stored is a normal state.
    }
  }

  static async saveToken(token: string): Promise<void> {
    await Credentials.saveAlias(ALIAS_TOKEN, token);
  }

  static async loadToken(): Promise<string | null> {
    return Credentials.loadAlias(ALIAS_TOKEN);
  }

  static async saveSecret(kind: string, value: string): Promise<void> {
    if (value.length === 0) {
      return;
    }
    if (kind === SECRET_S3) {
      await Credentials.saveAlias(ALIAS_S3_SECRET, value);
    } else if (kind === SECRET_WEBDAV) {
      await Credentials.saveAlias(ALIAS_WEBDAV_PASSWORD, value);
    } else if (kind === SECRET_PASSPHRASE) {
      await Credentials.saveAlias(ALIAS_PASSPHRASE, value);
    } else if (kind === SECRET_STEAM) {
      await Credentials.saveAlias(ALIAS_STEAM, value);
    } else if (kind === SECRET_SGDB) {
      await Credentials.saveAlias(ALIAS_SGDB, value);
    }
  }

  static async loadSecret(kind: string): Promise<string | null> {
    if (kind === SECRET_S3) {
      return Credentials.loadAlias(ALIAS_S3_SECRET);
    }
    if (kind === SECRET_WEBDAV) {
      return Credentials.loadAlias(ALIAS_WEBDAV_PASSWORD);
    }
    if (kind === SECRET_PASSPHRASE) {
      return Credentials.loadAlias(ALIAS_PASSPHRASE);
    }
    if (kind === SECRET_STEAM) {
      return Credentials.loadAlias(ALIAS_STEAM);
    }
    if (kind === SECRET_SGDB) {
      return Credentials.loadAlias(ALIAS_SGDB);
    }
    return null;
  }

  static async loadSecrets(): Promise<BackendSecrets> {
    const token: string | null = await Credentials.loadAlias(ALIAS_TOKEN);
    const s3: string | null = await Credentials.loadAlias(ALIAS_S3_SECRET);
    const webdav: string | null = await Credentials.loadAlias(ALIAS_WEBDAV_PASSWORD);
    const passphrase: string | null = await Credentials.loadAlias(ALIAS_PASSPHRASE);
    return {
      goToken: token === null ? '' : token,
      s3SecretAccessKey: s3 === null ? '' : s3,
      webdavPassword: webdav === null ? '' : webdav,
      passphrase: passphrase === null ? '' : passphrase
    };
  }

  static async saveSecrets(secrets: BackendSecrets): Promise<void> {
    await Credentials.saveSecret(SECRET_S3, secrets.s3SecretAccessKey);
    await Credentials.saveSecret(SECRET_WEBDAV, secrets.webdavPassword);
    await Credentials.saveSecret(SECRET_PASSPHRASE, secrets.passphrase);
    if (secrets.goToken.length > 0) {
      await Credentials.saveToken(secrets.goToken);
    }
  }

  /** Clears the Go token only; used by the legacy disconnect path. */
  static async clear(): Promise<void> {
    await Credentials.removeAlias(ALIAS_TOKEN);
  }

  static async clearSteam(): Promise<void> {
    await Credentials.removeAlias(ALIAS_STEAM);
    await Credentials.removeAlias(ALIAS_SGDB);
  }

  static async clearSGDB(): Promise<void> {
    await Credentials.removeAlias(ALIAS_SGDB);
  }

  static async clearAll(): Promise<void> {
    await Credentials.removeAlias(ALIAS_TOKEN);
    await Credentials.removeAlias(ALIAS_S3_SECRET);
    await Credentials.removeAlias(ALIAS_WEBDAV_PASSWORD);
    await Credentials.removeAlias(ALIAS_PASSPHRASE);
  }
}
