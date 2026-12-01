import { common } from '@kit.AbilityKit';
import { ACCENT, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY } from '../common/Theme';
import { SectionCard } from '../components/Widgets';
import { ConflictRecord } from '../domain/Models';
import { DeviceIdentity } from '../data/DeviceIdentity';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { SyncStore } from '../data/SyncStore';
import { SyncService } from '../services/sync/SyncService';
import { ConflictService } from '../services/sync/ConflictService';
import { formatTimestamp } from '../domain/Time';

@Component
export struct SettingsPage {
  @State serverURL: string = '';
  @State token: string = '';
  @State deviceName: string = '';
  @State deviceId: string = '';
  @State gamesCount: number = 0;
  @State sessionsCount: number = 0;
  @State conflicts: ConflictRecord[] = [];
  @State connecting: boolean = false;
  @State message: string = '';
  @State isConfigured: boolean = false;
  @StorageLink('sync.phase') phase: string = 'disabled';
  @StorageLink('sync.pending') pending: number = 0;
  @StorageLink('sync.conflicts') conflictCount: number = 0;
  @StorageLink('sync.lastSyncAt') lastSyncAt: string = '';
  @StorageLink('sync.error') syncError: string = '';
  @StorageLink('library.revision') @Watch('onRevision') revision: number = 0;

  aboutToAppear(): void {
    this.reload();
  }

  onRevision(): void {
    this.reload();
  }

  private async reload(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      this.serverURL = await SyncStore.serverURL(context);
      this.deviceName = DeviceIdentity.deviceName();
      this.deviceId = DeviceIdentity.deviceId();
      this.gamesCount = (await GameStore.list(context)).length;
      this.sessionsCount = (await SessionStore.listAll(context)).length;
      this.conflicts = await SyncStore.conflicts(context, true);
      this.isConfigured = SyncService.isConfigured();
    } catch (error) {
      this.message = '无法读取本地数据';
    }
  }

  private phaseText(): string {
    switch (this.phase) {
      case 'syncing': return '同步中…';
      case 'offline': return '离线，本地数据已保留';
      case 'failed': return this.syncError.length > 0 ? this.syncError : '同步失败';
      case 'disabled': return '仅本地';
      default:
        return this.pending > 0 ? `${this.pending} 项待同步` : '正常';
    }
  }

  private async connect(): Promise<void> {
    this.message = '';
    this.connecting = true;
    const context: common.Context = getContext(this) as common.Context;
    try {
      await SyncService.connect(context, this.serverURL, this.token);
      this.token = '';
      this.isConfigured = true;
      this.serverURL = await SyncStore.serverURL(context);
    } catch (error) {
      this.message = (error as Error).message;
    } finally {
      this.connecting = false;
    }
  }

  private async disconnect(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    try {
      await SyncService.disconnect(context);
      this.serverURL = '';
      this.isConfigured = false;
      this.message = '已断开同步，本地数据保留';
    } catch (error) {
      this.message = (error as Error).message;
    }
  }

  private displayValue(text: string): string {
    try {
      const value: Object | null = JSON.parse(text) as Object | null;
      if (value === null) {
        return '（空）';
      }
      if (typeof value === 'string') {
        return value as string;
      }
      if (Array.isArray(value)) {
        return (value as Object[]).join(', ');
      }
      return JSON.stringify(value);
    } catch (error) {
      return text;
    }
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        SectionCard({ title: '同步（自部署服务）' }) {
          Column({ space: 10 }) {
            TextInput({ text: this.serverURL, placeholder: 'https://veyora.example.com' })
              .height(40)
              .type(InputType.Normal)
              .enabled(!this.isConfigured)
              .onChange((value: string) => {
                this.serverURL = value;
              })
            TextInput({ text: this.token, placeholder: this.isConfigured ? '令牌已保存在系统安全存储' : 'vey_…' })
              .height(40)
              .type(InputType.Password)
              .enabled(!this.isConfigured)
              .onChange((value: string) => {
                this.token = value;
              })

            Row({ space: 8 }) {
              if (this.isConfigured) {
                Button('断开同步')
                  .fontSize(12)
                  .height(34)
                  .backgroundColor('#F1EFF6')
                  .fontColor('#A33B3B')
                  .onClick(() => this.disconnect())
                Button('立即同步')
                  .fontSize(12)
                  .height(34)
                  .backgroundColor(ACCENT)
                  .fontColor('#FFFFFF')
                  .enabled(this.phase !== 'syncing')
                  .onClick(() => {
                    const context: common.Context = getContext(this) as common.Context;
                    SyncService.syncNow(context);
                  })
              } else {
                Button(this.connecting ? '连接中…' : '连接并同步')
                  .fontSize(12)
                  .height(34)
                  .backgroundColor(ACCENT)
                  .fontColor('#FFFFFF')
                  .enabled(!this.connecting && this.token.trim().length > 0)
                  .onClick(() => this.connect())
              }
              Blank()
              Row({ space: 4 }) {
                Circle().width(7).height(7).fill(this.isConfigured ? '#35A46A' : '#B9B6C3')
                Text(this.isConfigured ? '已配置' : '仅本地')
                  .fontSize(10)
                  .fontColor(TEXT_TERTIARY)
              }
            }

            if (this.message.length > 0) {
              Text(this.message)
                .fontSize(11)
                .fontColor('#A33B3B')
            }
            if (this.isConfigured) {
              Row() {
                Text('状态').fontSize(11).fontColor(TEXT_TERTIARY)
                Blank()
                Text(this.phaseText()).fontSize(11).fontColor(TEXT_SECONDARY)
              }
              .width('100%')
              if (this.lastSyncAt.length > 0) {
                Row() {
                  Text('上次同步').fontSize(11).fontColor(TEXT_TERTIARY)
                  Blank()
                  Text(formatTimestamp(this.lastSyncAt)).fontSize(11).fontColor(TEXT_SECONDARY)
                }
                .width('100%')
              }
            }
            Text('令牌只保存在系统安全存储，不会写入数据库或同步数据；断开同步不会删除本地记录。')
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
          .width('100%')
        }

        SectionCard({ title: '设备' }) {
          Column({ space: 10 }) {
            Row({ space: 8 }) {
              TextInput({ text: this.deviceName, placeholder: '设备名称' })
                .height(38)
                .layoutWeight(1)
                .onChange((value: string) => {
                  this.deviceName = value;
                })
              Button('保存')
                .fontSize(12)
                .height(34)
                .backgroundColor('#F1EFF6')
                .fontColor(ACCENT)
                .onClick(async () => {
                  const context: common.Context = getContext(this) as common.Context;
                  try {
                    await DeviceIdentity.rename(context, this.deviceName);
                    this.deviceName = DeviceIdentity.deviceName();
                    SyncService.requestSync(context, 0);
                  } catch (error) {
                    this.message = (error as Error).message;
                  }
                })
            }
            .width('100%')
            Row() {
              Text('设备 ID').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text(this.deviceId.length > 8 ? this.deviceId.substring(0, 8) + '…' : this.deviceId)
                .fontSize(11)
                .fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Row() {
              Text('平台').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text('HarmonyOS · schema v1').fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
          }
          .width('100%')
        }

        if (this.conflicts.length > 0) {
          SectionCard({ title: `冲突（${this.conflicts.length}）` }) {
            Column({ space: 12 }) {
              ForEach(this.conflicts, (conflict: ConflictRecord) => {
                Column({ space: 5 }) {
                  Row() {
                    Text(conflict.field)
                      .fontSize(12)
                      .fontWeight(FontWeight.Medium)
                      .fontColor(TEXT_PRIMARY)
                    Blank()
                    Text(conflict.winner === 'local' ? '本地胜出' : '远端胜出')
                      .fontSize(10)
                      .fontColor(TEXT_TERTIARY)
                  }
                  Row({ space: 8 }) {
                    Text(`本地：${this.displayValue(conflict.localValue)}`)
                      .fontSize(10)
                      .fontColor(TEXT_SECONDARY)
                      .layoutWeight(1)
                      .maxLines(1)
                    Text(`远端：${this.displayValue(conflict.remoteValue)}`)
                      .fontSize(10)
                      .fontColor(TEXT_SECONDARY)
                      .layoutWeight(1)
                      .maxLines(1)
                  }
                  Row({ space: 8 }) {
                    Button('保留本地')
                      .fontSize(10)
                      .height(28)
                      .backgroundColor('#F1EFF6')
                      .fontColor(ACCENT)
                      .onClick(() => {
                        const context: common.Context = getContext(this) as common.Context;
                        ConflictService.resolve(context, conflict, false).then(() => this.reload());
                      })
                    Button('保留远端')
                      .fontSize(10)
                      .height(28)
                      .backgroundColor('#F1EFF6')
                      .fontColor(ACCENT)
                      .onClick(() => {
                        const context: common.Context = getContext(this) as common.Context;
                        ConflictService.resolve(context, conflict, true).then(() => this.reload());
                      })
                    Button('已手动合并')
                      .fontSize(10)
                      .height(28)
                      .backgroundColor('#F1EFF6')
                      .fontColor(TEXT_SECONDARY)
                      .onClick(() => {
                        const context: common.Context = getContext(this) as common.Context;
                        ConflictService.markResolved(context, conflict.id).then(() => this.reload());
                      })
                  }
                }
                .width('100%')
                .padding(10)
                .backgroundColor('#FBFAFD')
                .borderRadius(10)
              }, (conflict: ConflictRecord) => conflict.id)
            }
            .width('100%')
          }
        }

        SectionCard({ title: '数据' }) {
          Column({ space: 8 }) {
            Row() {
              Text('游戏').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text(`${this.gamesCount}`).fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Row() {
              Text('会话').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text(`${this.sessionsCount}`).fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Row() {
              Text('未解决冲突').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text(`${this.conflictCount}`).fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Text('所有修改先写入本机 SQLite，网络恢复后自动增量同步。')
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
          .width('100%')
        }

        SectionCard({ title: '关于' }) {
          Column({ space: 6 }) {
            Row() {
              Text('版本').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text('Veyora 0.1.0（阶段 4）').fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Row() {
              Text('同步契约').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text('schema v1').fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Text('Steam 导入与 S3/WebDAV 同步将在后续阶段提供。')
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
          }
          .width('100%')
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 8, bottom: 104 })
    }
    .width('100%')
    .height('100%')
    .padding({ top: 80 })
    .backgroundColor(PAGE_BG)
    .scrollBar(BarState.Off)
  }
}
