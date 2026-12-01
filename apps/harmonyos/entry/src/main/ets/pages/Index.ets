import { HdsNavigation, HdsNavigationTitleMode, HdsTabs, HdsTabsController } from '@kit.UIDesignKit';
import { GameRoute, SessionEditParams } from '../common/Nav';
import { MainTabIcon } from '../components/MainTabIcon';
import { immersiveTitleBar, titleBarAction } from '../common/TitleBarOptions';
import { ImmersiveMaterial } from '../common/ImmersiveMaterial';
import { PAGE_BG } from '../common/Theme';
import { LibraryPage } from './LibraryPage';
import { TimelinePage } from './TimelinePage';
import { StatsPage } from './StatsPage';
import { SettingsPage } from './SettingsPage';
import { GameDetailPage } from './GameDetailPage';
import { GameEditPage } from './GameEditPage';
import { SessionEditPage } from './SessionEditPage';
import { SessionCreateSheet } from '../components/SessionCreateSheet';

@Entry
@Component
struct Index {
  @Provide('pathStack') pathStack: NavPathStack = new NavPathStack();
  private tabsController: HdsTabsController = new HdsTabsController();
  @State currentTab: number = 0;
  @StorageLink('session.create.open') showSessionSheet: boolean = false;
  @StorageLink('session.create.gameId') sessionSheetGameId: string = '';

  private titles: ResourceStr[] = ['游戏库', '记录', '统计', '设置'];
  private icons: Resource[] = [
    $r('sys.symbol.square_fill_grid_2x2'),
    $r('sys.symbol.clock'),
    $r('sys.symbol.histogram'),
    $r('sys.symbol.gearshape')
  ];

  build() {
    HdsNavigation(this.pathStack) {
      HdsTabs({ controller: this.tabsController }) {
        TabContent() {
          LibraryPage()
        }.tabBar(this.tabIcon(0))

        TabContent() {
          TimelinePage()
        }.tabBar(this.tabIcon(1))

        TabContent() {
          StatsPage()
        }.tabBar(this.tabIcon(2))

        TabContent() {
          SettingsPage()
        }.tabBar(this.tabIcon(3))
      }
      .barOverlap(true)
      .barPosition(BarPosition.End)
      .barMode(BarMode.Fixed)
      .scrollable(false)
      .animationDuration(280)
      .barFloatingStyle({
        barWidth: { smallWidth: 340, mediumWidth: 420, largeWidth: 500 },
        barSideMargin: 12,
        barBottomMargin: 20,
        adaptToHandedness: true,
        lightColor: '#336F5AE7',
        systemMaterialEffect: {
          materialType: ImmersiveMaterial.type(),
          materialLevel: ImmersiveMaterial.level()
        }
      })
      .onChange((index: number) => {
        this.currentTab = index;
      })
      .width('100%')
      .height('100%')
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    }
    .titleBar(this.rootTitleBar())
    .titleMode(HdsNavigationTitleMode.MINI)
    .mode(NavigationMode.Stack)
    .navDestination(this.pageMap)
    .hideBackButton(true)
    .backgroundColor(PAGE_BG)
    .width('100%')
    .height('100%')
    .bindSheet(this.showSessionSheet, this.sessionSheetBuilder(), {
      height: SheetSize.FIT_CONTENT,
      dragBar: false,
      showClose: false,
      blurStyle: BlurStyle.COMPONENT_ULTRA_THICK,
      backgroundColor: $r('app.color.sheet_bg'),
      radius: { topLeft: 32, topRight: 32, bottomLeft: 0, bottomRight: 0 },
      onDisappear: () => {
        AppStorage.setOrCreate('session.create.open', false);
      }
    })
  }

  @Builder
  sessionSheetBuilder() {
    SessionCreateSheet({
      initialGameId: this.sessionSheetGameId,
      onSaved: () => {
        AppStorage.setOrCreate('session.create.open', false);
      },
      onClose: () => {
        AppStorage.setOrCreate('session.create.open', false);
      },
      onAddGame: () => {
        AppStorage.setOrCreate('session.create.open', false);
        const route: GameRoute = { id: '' };
        this.pathStack.pushPathByName('gameEdit', route);
      }
    })
  }

  private rootTitleBar(): Record<string, Object> {
    const actions: Record<string, Object>[] = [];
    if (this.currentTab === 0) {
      actions.push(titleBarAction('新建游戏', $r('sys.symbol.plus'), () => {
        const route: GameRoute = { id: '' };
        this.pathStack.pushPathByName('gameEdit', route);
      }));
    } else if (this.currentTab === 1) {
      actions.push(titleBarAction('记录游玩', $r('sys.symbol.plus'), () => {
        AppStorage.setOrCreate('session.create.gameId', '');
        AppStorage.setOrCreate('session.create.open', true);
      }));
    }
    return immersiveTitleBar(this.titles[this.currentTab], actions);
  }

  @Builder
  tabIcon(index: number) {
    MainTabIcon({
      title: this.titles[index],
      icon: this.icons[index],
      active: this.currentTab === index
    })
  }

  @Builder
  pageMap(name: string, param: object) {
    if (name === 'gameDetail') {
      GameDetailPage({ gameId: (param as GameRoute).id })
    } else if (name === 'gameEdit') {
      GameEditPage({ gameId: (param as GameRoute).id })
    } else if (name === 'sessionEdit') {
      SessionEditPage({ params: param as SessionEditParams })
    }
  }
}
