import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';

const ALIAS: string = 'veyora.sync.token';

function encode(value: string): Uint8Array {
  return new util.TextEncoder().encodeInto(value);
}

function aliasBytes(): Uint8Array {
  return encode(ALIAS);
}

function queryMap(): asset.AssetMap {
  const query: asset.AssetMap = new Map();
  query.set(asset.Tag.ALIAS, aliasBytes());
  return query;
}

/** Sync token storage. Only the system Asset Store ever sees the secret. */
export class Credentials {
  static async saveToken(token: string): Promise<void> {
    await Credentials.clear();
    const attributes: asset.AssetMap = new Map();
    attributes.set(asset.Tag.ALIAS, aliasBytes());
    attributes.set(asset.Tag.SECRET, encode(token));
    attributes.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    await asset.add(attributes);
  }

  static async loadToken(): Promise<string | null> {
    try {
      const query: asset.AssetMap = queryMap();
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

  static async clear(): Promise<void> {
    try {
      await asset.remove(queryMap());
    } catch (error) {
      // No token stored is a normal disconnected state.
    }
  }
}
