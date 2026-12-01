import { common } from '@kit.AbilityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { Database } from './Database';
import { Settings } from './Settings';
import { Device, PLATFORM_HARMONYOS } from '../domain/Models';
import { nowIso } from '../domain/Time';
import { relationalStore } from '@kit.ArkData';

/** Stable per-install identity, generated locally so records can be created offline. */
export class DeviceIdentity {
  private static deviceIdValue: string = '';
  private static deviceNameValue: string = '';

  static async initialize(context: common.Context): Promise<void> {
    const id: string = await Settings.ensure(context, 'device.id', () => util.generateRandomUUID(true));
    const name: string = await Settings.ensure(context, 'device.name', () => DeviceIdentity.defaultName());
    DeviceIdentity.deviceIdValue = id;
    DeviceIdentity.deviceNameValue = name;

    const store: relationalStore.RdbStore = await Database.get(context);
    const values: relationalStore.ValuesBucket = {
      'device_id': id,
      'display_name': name,
      'platform': PLATFORM_HARMONYOS,
      'created_at': nowIso()
    };
    await store.insert('devices', values, relationalStore.ConflictResolution.ON_CONFLICT_REPLACE);
  }

  private static defaultName(): string {
    try {
      const market: string = deviceInfo.marketName;
      if (market.length > 0) {
        return market;
      }
    } catch (error) {
      // Fall through to a neutral name.
    }
    return '我的 HarmonyOS 设备';
  }

  static deviceId(): string {
    return DeviceIdentity.deviceIdValue;
  }

  static deviceName(): string {
    return DeviceIdentity.deviceNameValue;
  }

  static async rename(context: common.Context, name: string): Promise<void> {
    const trimmed: string = name.trim();
    if (trimmed.length === 0 || trimmed.length > 80) {
      throw new Error('设备名称需为 1–80 个字符');
    }
    DeviceIdentity.deviceNameValue = trimmed;
    await Settings.set(context, 'device.name', trimmed);
    const store: relationalStore.RdbStore = await Database.get(context);
    const values: relationalStore.ValuesBucket = { 'display_name': trimmed };
    const predicates = new relationalStore.RdbPredicates('devices');
    predicates.equalTo('device_id', DeviceIdentity.deviceIdValue);
    await store.update(values, predicates);
  }

  static current(): Device {
    return {
      deviceId: DeviceIdentity.deviceIdValue,
      displayName: DeviceIdentity.deviceNameValue,
      platform: PLATFORM_HARMONYOS,
      lastSeenAt: nowIso()
    };
  }
}
