import { common } from '@kit.AbilityKit';
import { router } from '@kit.ArkUI';
import {
  ACCENT, ACCENT_SOFT_BG, CARD_BG, DANGER_TEXT, NEUTRAL_SOFT_BG, TEXT_PRIMARY, TEXT_SECONDARY, TEXT_TERTIARY
} from '../common/Theme';
import { Settings } from '../data/Settings';
import { SyncService } from '../services/sync/SyncService';

/**
 * Full-screen first-run flow. It is a page, not a dialog: the user either
 * finishes setup or skips to the library, and the app never shows a dimmed
 * modal card over a half-initialized home screen.
 */
@Entry
@Component
struct Onboarding {
  @State step: number = 0;
  @State serverURL: string = '';
  @State token: string = '';
  @State error: string = '';
  @State connecting: boolean = false;

  private async finish(): Promise<void> {
    const context: common.Context = getContext(this) as common.Context;
    await Settings.set(context, 'onboarding.completed', '1');
    router.replaceUrl({ url: 'pages/Index' });
  }

  private async connect(): Promise<void> {
    if (this.connecting) {
      return;
    }
    this.error = '';
    this.connecting = true;
    const context: common.Context = getContext(this) as common.Context;
    try {
      await SyncService.connect(context, this.serverURL, this.token);
      this.step = 2;
    } catch (failure) {
      this.error = (failure as Error).message;
    } finally {
      this.connecting = false;
    }
  }

  build() {
    Stack() {
      Circle()
        .width(320)
        .height(320)
        .fill('#1F6F5AE7')
        .position({ x: -110, y: -90 })

      Circle()
        .width(260)
        .height(260)
        .fill('#146F5AE7')
        .position({ x: 250, y: 120 })

      Column() {
        Row({ space: 6 }) {
          ForEach([0, 1, 2], (index: number) => {
            Rect()
              .width(this.step === index ? 22 : 6)
              .height(6)
              .radius(3)
              .fill(this.step === index ? ACCENT : NEUTRAL_SOFT_BG)
          }, (index: number) => index.toString())
        }
        .width('100%')
        .padding({ top: 12, bottom: 22 })

        if (this.step === 0) {
          this.welcomeStep()
        } else if (this.step === 1) {
          this.syncStep()
        } else {
          this.readyStep()
        }
      }
      .width('100%')
      .height('100%')
      .padding({ left: 24, right: 24, top: 52, bottom: 24 })
      .justifyContent(FlexAlign.Start)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.onboarding_bg'))
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }

  @Builder
  welcomeStep() {
    Scroll() {
      Column({ space: 18 }) {
        Stack() {
          Text('V')
            .fontSize(40)
            .fontWeight(FontWeight.Bold)
            .fontColor('#FFFFFF')
        }
        .width(78)
        .height(78)
        .borderRadius(22)
        .linearGradient({ angle: 135, colors: [[ACCENT, 0], ['#8E7BFF', 1]] })
        .shadow({ radius: 24, color: '#406F5AE7', offsetY: 10 })

        Column({ space: 6 }) {
          Text('欢迎使用 Veyora')
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor(TEXT_PRIMARY)
          Text('本地优先的个人游戏记录工具')
            .fontSize(13)
            .fontColor(TEXT_SECONDARY)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')

        this.feature('本地优先', '所有记录先写入本机数据库，离线也能完整使用；网络恢复后自动增量同步。')
        this.feature('逐次记录', '每次游玩记一条会话，时长、日期、平台和备注都由你决定。')
        this.feature('数据属于你', '同步令牌保存在系统安全存储；未来的 S3/WebDAV 将使用你自己的同步口令加密。')

        Blank().height(8)
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
    }
    .layoutWeight(1)
    .scrollBar(BarState.Off)
    .align(Alignment.Top)

    Button('开始设置')
      .width('100%')
      .height(46)
      .fontSize(14)
      .fontColor('#FFFFFF')
      .backgroundColor(ACCENT)
      .borderRadius(23)
      .onClick(() => {
        this.step = 1;
      })

    Button('直接进入，稍后配置')
      .width('100%')
      .height(40)
      .fontSize(12)
      .fontColor(TEXT_SECONDARY)
      .backgroundColor(Color.Transparent)
      .onClick(async () => {
        await this.finish();
      })
  }

  @Builder
  syncStep() {
    Column({ space: 14 }) {
      Text('接入同步（可选）')
        .fontSize(26)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)
        .width('100%')

      Text('填写你自部署的 Veyora 服务；也可以跳过，随时在设置里连接。')
        .fontSize(12)
        .fontColor(TEXT_SECONDARY)
        .width('100%')

      Text('服务地址')
        .fontSize(11)
        .fontColor(TEXT_TERTIARY)
        .width('100%')
      TextInput({ text: this.serverURL, placeholder: 'http://127.0.0.1:8787' })
        .height(44)
        .fontSize(13)
        .backgroundColor(CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.serverURL = value;
        })

      Text('实例令牌')
        .fontSize(11)
        .fontColor(TEXT_TERTIARY)
        .width('100%')
      TextInput({ text: this.token, placeholder: 'vey_…' })
        .height(44)
        .fontSize(13)
        .type(InputType.Password)
        .backgroundColor(CARD_BG)
        .borderRadius(12)
        .onChange((value: string) => {
          this.token = value;
        })

      if (this.error.length > 0) {
        Text(this.error)
          .fontSize(11)
          .fontColor(DANGER_TEXT)
          .width('100%')
      }

      Text('还没有服务？运行 veyora-server init 生成令牌，详见 docs/deployment.md。')
        .fontSize(10)
        .fontColor(TEXT_TERTIARY)
        .width('100%')

      Blank()

      Button(this.connecting ? '连接中…' : '连接并继续')
        .width('100%')
        .height(46)
        .fontSize(14)
        .fontColor('#FFFFFF')
        .backgroundColor(ACCENT)
        .borderRadius(23)
        .onClick(() => this.connect())

      Button('稍后再说')
        .width('100%')
        .height(40)
        .fontSize(12)
        .fontColor(TEXT_SECONDARY)
        .backgroundColor(Color.Transparent)
        .onClick(() => {
          this.step = 2;
        })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  readyStep() {
    Column({ space: 16 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
          .fontSize(48)
          .fontColor([ACCENT])
      }
      .width(82)
      .height(82)
      .borderRadius(41)
      .backgroundColor(ACCENT_SOFT_BG)
      .margin({ top: 20 })

      Text('准备好了')
        .fontSize(28)
        .fontWeight(FontWeight.Bold)
        .fontColor(TEXT_PRIMARY)

      Text('你的游戏库、游玩记录和统计都在本机；随时可以在设置里连接同步。')
        .fontSize(12)
        .fontColor(TEXT_SECONDARY)
        .textAlign(TextAlign.Center)
        .padding({ left: 12, right: 12 })

      this.readyRow('本地优先', '断网也能继续记录')
      this.readyRow('逐次记录', '时长与日期由你填写')
      this.readyRow('可随时修改', '所有内容都能编辑或删除')

      Blank()
    }
    .layoutWeight(1)
    .width('100%')
    .alignItems(HorizontalAlign.Center)

    Button('进入 Veyora')
      .width('100%')
      .height(46)
      .fontSize(14)
      .fontColor('#FFFFFF')
      .backgroundColor(ACCENT)
      .borderRadius(23)
      .onClick(async () => {
        await this.finish();
      })
  }

  @Builder
  feature(title: string, detail: string) {
    Row({ space: 12 }) {
      Circle()
        .width(7)
        .height(7)
        .fill(ACCENT)
        .margin({ top: 7 })
      Column({ space: 3 }) {
        Text(title)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(TEXT_PRIMARY)
        Text(detail)
          .fontSize(11)
          .fontColor(TEXT_SECONDARY)
          .lineHeight(17)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding(14)
    .backgroundColor(CARD_BG)
    .borderRadius(16)
  }

  @Builder
  readyRow(title: string, detail: string) {
    Row({ space: 10 }) {
      SymbolGlyph($r('sys.symbol.checkmark'))
        .fontSize(14)
        .fontColor([ACCENT])
      Text(title)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(TEXT_PRIMARY)
      Text(detail)
        .fontSize(11)
        .fontColor(TEXT_TERTIARY)
      Blank()
    }
    .width('100%')
    .padding({ left: 14, right: 14, top: 12, bottom: 12 })
    .backgroundColor(CARD_BG)
    .borderRadius(14)
  }
}
