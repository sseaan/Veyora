import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { DeviceIdentity } from '../data/DeviceIdentity';
import { SyncService } from '../services/sync/SyncService';
import { Settings } from '../data/Settings';

const DOMAIN: number = 0x0000;
const TAG: string = 'Veyora';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EntryAbility onCreate');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    this.start(windowStage);
  }

  private async start(windowStage: window.WindowStage): Promise<void> {
    let page: string = 'pages/Index';
    try {
      await DeviceIdentity.initialize(this.context);
      await SyncService.initialize(this.context);
      const completed: string | null = await Settings.get(this.context, 'onboarding.completed');
      page = completed === '1' ? 'pages/Index' : 'pages/Onboarding';
    } catch (error) {
      hilog.error(DOMAIN, TAG, '初始化失败: %{public}s', (error as Error).message);
      page = 'pages/Index';
    }

    try {
      const mainWindow = windowStage.getMainWindowSync();
      mainWindow.setWindowLayoutFullScreen(true);
    } catch (error) {
      hilog.warn(DOMAIN, TAG, '全屏布局设置失败: %{public}s', (error as Error).message);
    }

    windowStage.loadContent(page, (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, '加载页面失败: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, '已加载 %{public}s', page);
    });
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'EntryAbility onForeground');
    SyncService.requestSync(this.context, 0);
  }
}
