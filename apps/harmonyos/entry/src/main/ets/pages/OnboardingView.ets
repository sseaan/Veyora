import { common } from '@kit.AbilityKit';
import { ACCENT, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY } from '../common/Theme';
import { Settings } from '../data/Settings';
import { SyncService } from '../services/sync/SyncService';

@Component
export struct OnboardingView {
  onDone: () => void = () => {};
  @State step: number = 0;
  @State serverURL: string = '';
  @State token: string = '';
  @State error: string = '';
  @State connecting: boolean = false;

  private async finish(context: common.Context): Promise<void> {
    await Settings.set(context, 'onboarding.completed', '1');
    this.onDone();
  }

  private async connect(): Promise<void> {
    this.error = '';
    this.connecting = true;
    const context: common.Context = getContext(this) as common.Context;
    try {
      await SyncService.connect(context, this.serverURL, this.token);
      await this.finish(context);
    } catch (failure) {
      this.error = (failure as Error).message;
    } finally {
      this.connecting = false;
    }
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#B3000000')

      Column({ space: 18 }) {
        if (this.step === 0) {
          this.welcome()
        } else {
          this.syncSetup()
        }
      }
      .width('90%')
      .constraintSize({ maxWidth: 520 })
      .padding(26)
      .backgroundColor('#FFFFFF')
      .borderRadius(24)
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }

  @Builder
  welcome() {
    Row({ space: 14 }) {
      Stack() {
        Text('V')
          .fontSize(30)
          .fontWeight(FontWeight.Bold)
          .fontColor('#FFFFFF')
      }
      .width(56)
      .height(56)
      .borderRadius(16)
      .backgroundColor(ACCENT)

      Column({ space: 4 }) {
        Text('欢迎使用 Veyora')
          .fontSize(24)
          .fontWeight(FontWeight.Bold)
          .fontColor(TEXT_PRIMARY)
        Text('本地优先的个人游戏记录工具')
          .fontSize(12)
          .fontColor(TEXT_SECONDARY)
      }
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')

    this.feature('本地优先', '所有记录先写入本机数据库，离线也能完整使用；网络恢复后自动增量同步。')
    this.feature('逐次记录', '每次游玩记一条会话，时长、日期、平台和备注都由你决定。')
    this.feature('数据属于你', '同步令牌保存在系统安全存储；未来的 S3/WebDAV 将使用你自己的同步口令加密。')

    Button('稍后配置，先开始记录')
      .width('100%')
      .height(44)
      .backgroundColor(ACCENT)
      .fontColor('#FFFFFF')
      .fontSize(14)
      .onClick(async () => {
        const context: common.Context = getContext(this) as common.Context;
        await this.finish(context);
      })

    Button('下一步：配置同步')
      .width('100%')
      .height(42)
      .backgroundColor('#F1EFF6')
      .fontColor(ACCENT)
      .fontSize(14)
      .onClick(() => {
        this.step = 1;
      })
  }

  @Builder
  syncSetup() {
    Text('配置同步（可选）')
      .fontSize(22)
      .fontWeight(FontWeight.Bold)
      .fontColor(TEXT_PRIMARY)
      .width('100%')

    Text('填写你自部署的 Veyora 同步服务。跳过也可以，随时在设置里配置。')
      .fontSize(12)
      .fontColor(TEXT_SECONDARY)
      .width('100%')

    TextInput({ text: this.serverURL, placeholder: 'http://127.0.0.1:8787' })
      .height(42)
      .onChange((value: string) => {
        this.serverURL = value;
      })

    TextInput({ text: this.token, placeholder: '实例令牌 vey_…' })
      .height(42)
      .type(InputType.Password)
      .onChange((value: string) => {
        this.token = value;
      })

    if (this.error.length > 0) {
      Text(this.error)
        .fontSize(11)
        .fontColor('#A33B3B')
        .width('100%')
    }

    Text('还没有服务？运行 veyora-server init 生成令牌，详见 docs/deployment.md。')
      .fontSize(10)
      .fontColor(TEXT_TERTIARY)
      .width('100%')

    Row({ space: 10 }) {
      Button('上一步')
        .layoutWeight(1)
        .height(42)
        .backgroundColor('#F1EFF6')
        .fontColor(TEXT_SECONDARY)
        .fontSize(13)
        .onClick(() => {
          this.step = 0;
        })
      Button(this.connecting ? '连接中…' : '连接并开始')
        .layoutWeight(1)
        .height(42)
        .backgroundColor(ACCENT)
        .fontColor('#FFFFFF')
        .fontSize(13)
        .enabled(!this.connecting && this.token.trim().length > 0)
        .onClick(() => this.connect())
    }
    .width('100%')

    Button('跳过')
      .width('100%')
      .height(36)
      .backgroundColor(Color.Transparent)
      .fontColor(TEXT_TERTIARY)
      .fontSize(12)
      .onClick(async () => {
        const context: common.Context = getContext(this) as common.Context;
        await this.finish(context);
      })
  }

  @Builder
  feature(title: string, detail: string) {
    Row({ space: 10 }) {
      Circle()
        .width(6)
        .height(6)
        .fill(ACCENT)
        .margin({ top: 6 })
      Column({ space: 2 }) {
        Text(title)
          .fontSize(13)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
        Text(detail)
          .fontSize(11)
          .fontColor(TEXT_SECONDARY)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
  }
}
