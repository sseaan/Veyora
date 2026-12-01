import { common } from '@kit.AbilityKit';
import {
  ACCENT, CARD_ALT_BG, CHIP_BG, DANGER_TEXT, DIVIDER, PAGE_BG, TEXT_PRIMARY, TEXT_SECONDARY,
  TEXT_TERTIARY
} from '../common/Theme';
import { SectionCard } from '../components/Widgets';
import { ConflictRecord } from '../domain/Models';
import { DeviceIdentity } from '../data/DeviceIdentity';
import { GameStore } from '../data/GameStore';
import { SessionStore } from '../data/SessionStore';
import { SyncStore } from '../data/SyncStore';
import { SyncService } from '../services/sync/SyncService';
import { ConflictService } from '../services/sync/ConflictService';
import {
  BACKEND_GO, BACKEND_S3, BACKEND_WEBDAV, BACKENDS, BackendSettings, Backends, SwitchPlan, backendDetail,
  backendLabel, backendRequiresPassphrase
} from '../services/sync/Backends';
import {
  BackendSecrets, SECRET_PASSPHRASE, SECRET_S3, SECRET_SGDB, SECRET_STEAM, SECRET_WEBDAV, Credentials
} from '../services/sync/Credentials';
import { SteamClient } from '../services/steam/SteamClient';
import {
  SteamImportIssue, SteamImportPreview, SteamImportReport, SteamImportService, reportSummary
} from '../services/steam/SteamImport';
import { SteamStore } from '../data/SteamStore';
import { Settings } from '../data/Settings';
import { Database } from '../data/Database';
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
  @State backendKind: string = BACKEND_GO;
  @State currentKind: string = BACKEND_GO;
  @State goURL: string = '';
  @State goToken: string = '';
  @State s3Endpoint: string = '';
  @State s3Bucket: string = '';
  @State s3Region: string = 'us-east-1';
  @State s3Prefix: string = 'veyora-sync';
  @State s3AccessKeyId: string = '';
  @State s3Secret: string = '';
  @State s3PathStyle: boolean = true;
  @State webdavURL: string = '';
  @State webdavPrefix: string = 'veyora-sync';
  @State webdavUsername: string = '';
  @State webdavPassword: string = '';
  @State passphrase: string = '';
  @State passphraseAccepted: boolean = false;
  @State switchAccepted: boolean = false;
  @State plan: SwitchPlan = {
    from: '', to: BACKEND_GO, requiresConfirmation: false, pendingUploads: 0, localGames: 0, warnings: []
  };
  @State steamID: string = '';
  @State steamKey: string = '';
  @State sgdbKey: string = '';
  @State hasSteamKey: boolean = false;
  @State hasSGDBKey: boolean = false;
  @State steamBusy: boolean = false;
  @State steamMessage: string = '';
  @State steamPreview: SteamImportPreview | null = null;
  @State steamReport: SteamImportReport | null = null;
  @State lastReportText: string = '';
  @State hasStoredToken: boolean = false;
  @State hasStoredS3Secret: boolean = false;
  @State hasStoredWebdavPassword: boolean = false;
  @State hasStoredPassphrase: boolean = false;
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
      this.deviceName = DeviceIdentity.deviceName();
      const settings: BackendSettings = await Backends.load(context);
      const configured: string | null = await Backends.configuredKind(context);
      this.isConfigured = SyncService.isConfigured();
      this.currentKind = configured === null ? settings.kind : configured;
      this.backendKind = this.currentKind;
      this.serverURL = settings.goServerURL;
      this.goURL = settings.goServerURL;
      this.s3Endpoint = settings.s3.endpoint;
      this.s3Bucket = settings.s3.bucket;
      this.s3Region = settings.s3.region.length === 0 ? 'us-east-1' : settings.s3.region;
      this.s3Prefix = settings.s3.prefix.length === 0 ? 'veyora-sync' : settings.s3.prefix;
      this.s3AccessKeyId = settings.s3.accessKeyId;
      this.s3PathStyle = settings.s3.pathStyle;
      this.webdavURL = settings.webdav.baseURL;
      this.webdavPrefix = settings.webdav.prefix.length === 0 ? 'veyora-sync' : settings.webdav.prefix;
      this.webdavUsername = settings.webdav.username;
      this.hasStoredToken = await Credentials.loadToken() !== null;
      this.hasStoredS3Secret = await Credentials.loadSecret(SECRET_S3) !== null;
      this.hasStoredWebdavPassword = await Credentials.loadSecret(SECRET_WEBDAV) !== null;
      this.hasStoredPassphrase = await Credentials.loadSecret(SECRET_PASSPHRASE) !== null;
      this.plan = await SyncService.switchPlan(context, this.backendKind);
      this.steamID = await Settings.getOr(context, 'steam.steamID', '');
      this.hasSteamKey = await Credentials.loadSecret(SECRET_STEAM) !== null;
      this.hasSGDBKey = await Credentials.loadSecret(SECRET_SGDB) !== null;
      const reportText: string | null = await SteamStore.lastReport(context);
      this.lastReportText = reportText === null ? '' : reportText;
      this.deviceId = DeviceIdentity.deviceId();
      this.gamesCount = (await GameStore.list(context)).length;
      this.sessionsCount = (await SessionStore.listAll(context)).length;
      this.conflicts = await SyncStore.conflicts(context, true);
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

  private selectBackend(kind: string): void {
    this.backendKind = kind;
    this.message = '';
    const context: common.Context = getContext(this) as common.Context;
    SyncService.switchPlan(context, kind).then((plan: SwitchPlan) => {
      this.plan = plan;
    });
  }

  private canConnect(): boolean {
    if (this.connecting) {
      return false;
    }
    if (backendRequiresPassphrase(this.backendKind)) {
      const hasStored: boolean = this.hasStoredPassphrase;
      if (this.passphrase.length < 8 && !(this.passphrase.length === 0 && hasStored)) {
        return false;
      }
      if (!this.passphraseAccepted && !(this.passphrase.length === 0 && hasStored)) {
        return false;
      }
    }
    if (this.plan.requiresConfirmation && !this.switchAccepted) {
      return false;
    }
    if (this.backendKind === BACKEND_GO) {
      return this.goURL.trim().length > 0 && (this.goToken.trim().length > 0 || this.hasStoredToken);
    }
    if (this.backendKind === BACKEND_S3) {
      return this.s3Endpoint.trim().length > 0 && this.s3Bucket.trim().length > 0 &&
        this.s3AccessKeyId.trim().length > 0 && (this.s3Secret.length > 0 || this.hasStoredS3Secret);
    }
    return this.webdavURL.trim().length > 0 && this.webdavUsername.trim().length > 0 &&
      (this.webdavPassword.length > 0 || this.hasStoredWebdavPassword);
  }

  private async connect(): Promise<void> {
    if (this.connecting) {
      return;
    }
    if (backendRequiresPassphrase(this.backendKind)) {
      const hasStored: boolean = this.hasStoredPassphrase;
      if (this.passphrase.length < 8 && !(this.passphrase.length === 0 && hasStored)) {
        this.message = '同步口令至少 8 个字符';
        return;
      }
      if (!this.passphraseAccepted && !(this.passphrase.length === 0 && hasStored)) {
        this.message = '请先确认口令无法找回的提示';
        return;
      }
    }
    if (this.plan.requiresConfirmation && !this.switchAccepted) {
      this.message = '切换同步后端需要先确认';
      return;
    }
    this.message = '';
    this.connecting = true;
    const context: common.Context = getContext(this) as common.Context;
    try {
      const settings: BackendSettings = await Backends.load(context);
      settings.kind = this.backendKind;
      const secrets: BackendSecrets = await Credentials.loadSecrets();
      if (this.backendKind === BACKEND_GO) {
        settings.goServerURL = this.goURL;
        if (this.goToken.trim().length > 0) {
          secrets.goToken = this.goToken;
        }
      } else if (this.backendKind === BACKEND_S3) {
        settings.s3 = {
          endpoint: this.s3Endpoint,
          bucket: this.s3Bucket,
          region: this.s3Region,
          prefix: this.s3Prefix,
          accessKeyId: this.s3AccessKeyId,
          pathStyle: this.s3PathStyle
        };
        if (this.s3Secret.length > 0) {
          secrets.s3SecretAccessKey = this.s3Secret;
        }
        if (this.passphrase.length > 0) {
          secrets.passphrase = this.passphrase;
        }
      } else {
        settings.webdav = {
          baseURL: this.webdavURL,
          prefix: this.webdavPrefix,
          username: this.webdavUsername
        };
        if (this.webdavPassword.length > 0) {
          secrets.webdavPassword = this.webdavPassword;
        }
        if (this.passphrase.length > 0) {
          secrets.passphrase = this.passphrase;
        }
      }
      await SyncService.connectBackend(context, settings, secrets,
        this.switchAccepted || !this.plan.requiresConfirmation);
      this.goToken = '';
      this.s3Secret = '';
      this.webdavPassword = '';
      this.passphrase = '';
      this.isConfigured = SyncService.isConfigured();
      this.currentKind = settings.kind;
      await this.reload();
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
      this.goURL = '';
      this.token = '';
      this.serverURL = '';
      this.passphrase = '';
      this.passphraseAccepted = false;
      this.switchAccepted = false;
      this.isConfigured = false;
      this.message = '已断开同步，本地数据保留';
      await this.reload();
    } catch (error) {
      this.message = (error as Error).message;
    }
  }

  // MARK: - Steam

  private async previewSteam(): Promise<void> {
    if (this.steamBusy) {
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    this.steamBusy = true;
    this.steamMessage = '';
    this.steamReport = null;
    try {
      const trimmedID: string = this.steamID.trim();
      if (!SteamClient.isValidSteamID(trimmedID)) {
        throw new Error('SteamID 必须是 17 位数字');
      }
      let key: string = this.steamKey.trim();
      if (key.length === 0) {
        const stored: string | null = await Credentials.loadSecret(SECRET_STEAM);
        key = stored === null ? '' : stored;
      }
      if (!SteamClient.isValidAPIKey(key)) {
        throw new Error('Steam API Key 必须是 32 位十六进制字符');
      }
      const preview: SteamImportPreview = await SteamImportService.preview(context, trimmedID, key);
      await Credentials.saveSecret(SECRET_STEAM, key);
      await Settings.set(context, 'steam.steamID', trimmedID);
      this.steamKey = '';
      this.hasSteamKey = true;
      this.steamPreview = preview;
    } catch (error) {
      this.steamMessage = (error as Error).message;
    } finally {
      this.steamBusy = false;
    }
  }

  private async confirmSteam(): Promise<void> {
    if (this.steamPreview === null) {
      return;
    }
    const context: common.Context = getContext(this) as common.Context;
    this.steamBusy = true;
    try {
      const report: SteamImportReport = await SteamImportService.apply(context, this.steamPreview);
      this.steamReport = report;
      this.lastReportText = JSON.stringify(report);
      this.steamPreview = null;
      SyncService.requestSync(context, 0);
      SyncService.bumpLibrary();
      await this.reload();
    } catch (error) {
      this.steamMessage = (error as Error).message;
    } finally {
      this.steamBusy = false;
    }
  }

  private async clearSteam(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    await Credentials.clearSteam();
    await Settings.set(context, 'steam.steamID', null);
    this.steamID = '';
    this.steamKey = '';
    this.sgdbKey = '';
    this.hasSteamKey = false;
    this.hasSGDBKey = false;
    this.steamPreview = null;
    this.steamReport = null;
    this.steamMessage = '';
  }

  private async saveSGDB(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    const trimmed: string = this.sgdbKey.trim();
    if (trimmed.length === 0) {
      this.steamMessage = '请先填写 SteamGridDB API Key';
      return;
    }
    try {
      await Credentials.saveSecret(SECRET_SGDB, trimmed);
      this.sgdbKey = '';
      this.hasSGDBKey = true;
      this.steamMessage = '';
    } catch (error) {
      this.steamMessage = (error as Error).message;
    }
  }

  private async clearSGDB(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    await Credentials.clearSGDB();
    this.hasSGDBKey = false;
    this.sgdbKey = '';
  }

  @Builder
  steamCard() {
    SectionCard({ title: 'Steam' }) {
      Column({ space: 10 }) {
        Text('SteamID 与 API Key 只保存在本机安全存储；导入前会先显示预览，累计时长与手动会话分开统计。')
          .fontSize(10)
          .fontColor(TEXT_TERTIARY)
        TextInput({ text: this.steamID, placeholder: 'SteamID64（17 位数字）' })
          .height(40)
          .onChange((value: string) => {
            this.steamID = value;
          })
        TextInput({
          text: this.steamKey,
          placeholder: this.hasSteamKey ? 'API Key 已保存（留空则沿用）' : 'Steam Web API Key（32 位）'
        })
          .height(40)
          .type(InputType.Password)
          .onChange((value: string) => {
            this.steamKey = value;
          })
        Row({ space: 8 }) {
          Button(this.steamBusy ? '读取中…' : '验证并预览')
            .fontSize(12)
            .height(34)
            .backgroundColor(ACCENT)
            .fontColor('#FFFFFF')
            .onClick(() => this.previewSteam())
          if (this.hasSteamKey) {
            Button('清除 Steam 凭据')
              .fontSize(12)
              .height(34)
              .backgroundColor(CHIP_BG)
              .fontColor(DANGER_TEXT)
              .onClick(() => this.clearSteam())
          }
          Blank()
        }
        .width('100%')

        if (this.steamMessage.length > 0) {
          Text(this.steamMessage)
            .fontSize(11)
            .fontColor(DANGER_TEXT)
        }

        if (this.steamPreview !== null) {
          Column({ space: 6 }) {
            Text(`预览：新增 ${this.steamPreview.added} · 更新 ${this.steamPreview.updated} · ` +
              `无变化 ${this.steamPreview.unchanged} · 跳过 ${this.steamPreview.skipped}`)
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT_PRIMARY)
            Text(`${this.steamPreview.personaName} · ${this.steamPreview.steamId}`)
              .fontSize(10)
              .fontColor(TEXT_TERTIARY)
            ForEach(this.steamPreview.warnings, (warning: string) => {
              Text(`• ${warning}`)
                .fontSize(10)
                .fontColor(TEXT_SECONDARY)
                .width('100%')
            }, (warning: string) => warning)
            Row({ space: 8 }) {
              Button('确认导入')
                .fontSize(12)
                .height(34)
                .backgroundColor(ACCENT)
                .fontColor('#FFFFFF')
                .enabled(!this.steamBusy)
                .onClick(() => this.confirmSteam())
              Button('取消')
                .fontSize(12)
                .height(34)
                .backgroundColor(CHIP_BG)
                .fontColor(TEXT_SECONDARY)
                .onClick(() => {
                  this.steamPreview = null;
                })
            }
            .width('100%')
          }
          .width('100%')
          .padding(10)
          .backgroundColor(CARD_ALT_BG)
          .borderRadius(10)
        }

        if (this.steamReport !== null) {
          Column({ space: 5 }) {
            Text('导入完成')
              .fontSize(11)
              .fontWeight(FontWeight.Medium)
              .fontColor(TEXT_PRIMARY)
            Text(reportSummary(this.steamReport))
              .fontSize(10)
              .fontColor(TEXT_SECONDARY)
            ForEach(this.steamReport.skipped, (issue: SteamImportIssue) => {
              Text(`跳过：${issue.title === null ? issue.appId : issue.title}（${issue.reason}）`)
                .fontSize(10)
                .fontColor(TEXT_TERTIARY)
            }, (issue: SteamImportIssue) => issue.appId)
            Button('关闭报告')
              .fontSize(11)
              .height(30)
              .backgroundColor(CHIP_BG)
              .fontColor(TEXT_SECONDARY)
              .onClick(() => {
                this.steamReport = null;
              })
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%')
          .padding(10)
          .backgroundColor(CARD_ALT_BG)
          .borderRadius(10)
        } else if (this.lastReportText.length > 0) {
          Text('上次导入报告已保存在本机。')
            .fontSize(10)
            .fontColor(TEXT_TERTIARY)
        }

        Divider().color(DIVIDER)

        Row() {
          Text('SteamGridDB 艺术图（可选）')
            .fontSize(11)
            .fontWeight(FontWeight.Medium)
            .fontColor(TEXT_PRIMARY)
          Blank()
          if (this.hasSGDBKey) {
            Button('清除 Key')
              .fontSize(10)
              .height(28)
              .backgroundColor(CHIP_BG)
              .fontColor(DANGER_TEXT)
              .onClick(() => this.clearSGDB())
          }
        }
        .width('100%')

        TextInput({
          text: this.sgdbKey,
          placeholder: this.hasSGDBKey ? 'SteamGridDB Key 已保存' : '可选：更换封面/横幅'
        })
          .height(40)
          .type(InputType.Password)
          .onChange((value: string) => {
            this.sgdbKey = value;
          })
        Button('保存 SteamGridDB Key')
          .fontSize(12)
          .height(34)
          .backgroundColor(this.sgdbKey.trim().length > 0 ? ACCENT : CHIP_BG)
          .fontColor(this.sgdbKey.trim().length > 0 ? '#FFFFFF' : TEXT_PRIMARY)
          .onClick(() => this.saveSGDB())
        Text('艺术图选择随同步数据同步；图片只保存链接，不下载素材。')
          .fontSize(10)
          .fontColor(TEXT_TERTIARY)
      }
      .width('100%')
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
        SectionCard({ title: this.isConfigured ? `同步（${backendLabel(this.currentKind)}）` : '同步' }) {
          Column({ space: 10 }) {
            if (this.isConfigured) {
              Row() {
                Text('状态').fontSize(11).fontColor(TEXT_TERTIARY)
                Blank()
                Text(this.phaseText()).fontSize(11).fontColor(TEXT_SECONDARY)
              }
              .width('100%')
              Row() {
                Text('待上传').fontSize(11).fontColor(TEXT_TERTIARY)
                Blank()
                Text(`${this.pending}`).fontSize(11).fontColor(TEXT_SECONDARY)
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
              Row({ space: 8 }) {
                Button('断开同步')
                  .fontSize(12)
                  .height(34)
                  .backgroundColor(CHIP_BG)
                  .fontColor(DANGER_TEXT)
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
                Blank()
              }
              .width('100%')
            } else {
              Row({ space: 6 }) {
                ForEach(BACKENDS, (kind: string) => {
                  Button(backendLabel(kind))
                    .fontSize(11)
                    .height(32)
                    .layoutWeight(1)
                    .backgroundColor(this.backendKind === kind ? ACCENT : CHIP_BG)
                    .fontColor(this.backendKind === kind ? '#FFFFFF' : TEXT_PRIMARY)
                    .onClick(() => this.selectBackend(kind))
                }, (kind: string) => kind)
              }
              .width('100%')

              Text(backendDetail(this.backendKind))
                .fontSize(10)
                .fontColor(TEXT_TERTIARY)

              if (this.backendKind === BACKEND_GO) {
                TextInput({ text: this.goURL, placeholder: 'https://veyora.example.com' })
                  .height(40)
                  .type(InputType.Normal)
                  .onChange((value: string) => {
                    this.goURL = value;
                  })
                TextInput({
                  text: this.goToken,
                  placeholder: this.hasStoredToken ? '令牌已保存在系统安全存储（留空不修改）' : 'vey_…'
                })
                  .height(40)
                  .type(InputType.Password)
                  .onChange((value: string) => {
                    this.goToken = value;
                  })
              }

              if (this.backendKind === BACKEND_S3) {
                TextInput({ text: this.s3Endpoint, placeholder: 'Endpoint（https://s3.us-east-1.amazonaws.com）' })
                  .height(40)
                  .type(InputType.Normal)
                  .onChange((value: string) => {
                    this.s3Endpoint = value;
                  })
                Row({ space: 8 }) {
                  TextInput({ text: this.s3Bucket, placeholder: 'Bucket' })
                    .height(40)
                    .layoutWeight(1)
                    .onChange((value: string) => {
                      this.s3Bucket = value;
                    })
                  TextInput({ text: this.s3Region, placeholder: 'Region' })
                    .height(40)
                    .width(120)
                    .onChange((value: string) => {
                      this.s3Region = value;
                    })
                }
                .width('100%')
                TextInput({ text: this.s3Prefix, placeholder: 'veyora-sync' })
                  .height(40)
                  .onChange((value: string) => {
                    this.s3Prefix = value;
                  })
                TextInput({ text: this.s3AccessKeyId, placeholder: 'Access Key ID' })
                  .height(40)
                  .onChange((value: string) => {
                    this.s3AccessKeyId = value;
                  })
                TextInput({
                  text: this.s3Secret,
                  placeholder: this.hasStoredS3Secret ? 'Secret 已保存（留空不修改）' : 'Secret Access Key'
                })
                  .height(40)
                  .type(InputType.Password)
                  .onChange((value: string) => {
                    this.s3Secret = value;
                  })
                Row() {
                  Text('使用路径风格地址（MinIO / 自建）').fontSize(11).fontColor(TEXT_SECONDARY)
                  Blank()
                  Toggle({ type: ToggleType.Switch, isOn: this.s3PathStyle })
                    .onChange((value: boolean) => {
                      this.s3PathStyle = value;
                    })
                }
                .width('100%')
              }

              if (this.backendKind === BACKEND_WEBDAV) {
                TextInput({ text: this.webdavURL, placeholder: 'https://dav.example.com/…/Veyora' })
                  .height(40)
                  .onChange((value: string) => {
                    this.webdavURL = value;
                  })
                TextInput({ text: this.webdavPrefix, placeholder: 'veyora-sync' })
                  .height(40)
                  .onChange((value: string) => {
                    this.webdavPrefix = value;
                  })
                TextInput({ text: this.webdavUsername, placeholder: '用户名' })
                  .height(40)
                  .onChange((value: string) => {
                    this.webdavUsername = value;
                  })
                TextInput({
                  text: this.webdavPassword,
                  placeholder: this.hasStoredWebdavPassword ? '密码已保存（留空不修改）' : '密码 / 应用密码'
                })
                  .height(40)
                  .type(InputType.Password)
                  .onChange((value: string) => {
                    this.webdavPassword = value;
                  })
              }

              if (backendRequiresPassphrase(this.backendKind)) {
                TextInput({
                  text: this.passphrase,
                  placeholder: this.hasStoredPassphrase ? '同步口令已保存（留空不修改）' : '同步口令（至少 8 个字符）'
                })
                  .height(40)
                  .type(InputType.Password)
                  .onChange((value: string) => {
                    this.passphrase = value;
                  })
                Row({ space: 8 }) {
                  Toggle({ type: ToggleType.Checkbox, isOn: this.passphraseAccepted })
                    .onChange((value: boolean) => {
                      this.passphraseAccepted = value;
                    })
                  Text('我已理解：口令遗忘后远端数据无法解密，也无法找回')
                    .fontSize(10)
                    .fontColor(TEXT_SECONDARY)
                    .layoutWeight(1)
                }
                .width('100%')
              }

              if (this.plan.requiresConfirmation) {
                Column({ space: 5 }) {
                  Text('切换后端确认')
                    .fontSize(11)
                    .fontWeight(FontWeight.Medium)
                    .fontColor(TEXT_PRIMARY)
                  ForEach(this.plan.warnings, (warning: string) => {
                    Text(`• ${warning}`)
                      .fontSize(10)
                      .fontColor(TEXT_SECONDARY)
                  }, (warning: string) => warning)
                  Row({ space: 8 }) {
                    Toggle({ type: ToggleType.Checkbox, isOn: this.switchAccepted })
                      .onChange((value: boolean) => {
                        this.switchAccepted = value;
                      })
                    Text(`我已确认切换到「${backendLabel(this.backendKind)}」`)
                      .fontSize(10)
                      .fontColor(TEXT_SECONDARY)
                      .layoutWeight(1)
                  }
                  .width('100%')
                }
                .width('100%')
                .padding(10)
                .backgroundColor(CARD_ALT_BG)
                .borderRadius(10)
              }

              Row({ space: 8 }) {
                Button(this.connecting ? '连接中…' : '连接并同步')
                  .fontSize(12)
                  .height(34)
                  .backgroundColor(ACCENT)
                  .fontColor('#FFFFFF')
                  .onClick(() => this.connect())
                Blank()
                Row({ space: 4 }) {
                  Circle().width(7).height(7).fill(TEXT_TERTIARY)
                  Text('仅本地')
                    .fontSize(10)
                    .fontColor(TEXT_TERTIARY)
                }
              }
              .width('100%')

              Text(backendRequiresPassphrase(this.backendKind)
                ? '口令与访问凭据只保存在系统安全存储。远端对象用 AES-256-GCM 加密，口令不上传、不进入同步数据；忘记口令后无法恢复远端数据，但本地数据不受影响。'
                : '令牌只保存在系统安全存储，不会写入数据库或同步数据；断开同步不会删除本地记录。')
                .fontSize(10)
                .fontColor(TEXT_TERTIARY)
            }

            if (this.message.length > 0) {
              Text(this.message)
                .fontSize(11)
                .fontColor(DANGER_TEXT)
            }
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
                .backgroundColor(CHIP_BG)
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
              Text(`HarmonyOS · db schema v${Database.latestVersion()}`).fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
          }
          .width('100%')
        }

        this.steamCard()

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
                      .backgroundColor(CHIP_BG)
                      .fontColor(ACCENT)
                      .onClick(() => {
                        const context: common.Context = getContext(this) as common.Context;
                        ConflictService.resolve(context, conflict, false).then(() => this.reload());
                      })
                    Button('保留远端')
                      .fontSize(10)
                      .height(28)
                      .backgroundColor(CHIP_BG)
                      .fontColor(ACCENT)
                      .onClick(() => {
                        const context: common.Context = getContext(this) as common.Context;
                        ConflictService.resolve(context, conflict, true).then(() => this.reload());
                      })
                    Button('已手动合并')
                      .fontSize(10)
                      .height(28)
                      .backgroundColor(CHIP_BG)
                      .fontColor(TEXT_SECONDARY)
                      .onClick(() => {
                        const context: common.Context = getContext(this) as common.Context;
                        ConflictService.markResolved(context, conflict.id).then(() => this.reload());
                      })
                  }
                }
                .width('100%')
                .padding(10)
                .backgroundColor(CARD_ALT_BG)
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
              Text('Veyora 1.0.0').fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Row() {
              Text('同步契约').fontSize(11).fontColor(TEXT_TERTIARY)
              Blank()
              Text('schema v1 · sync-v1').fontSize(11).fontColor(TEXT_SECONDARY)
            }
            .width('100%')
            Text('三种后端共用同一套操作日志、游标与冲突规则；Steam 导入与艺术图在设置中配置。')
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
