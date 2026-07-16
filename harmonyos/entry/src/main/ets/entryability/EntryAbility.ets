import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { goalRepository } from '../data/GoalRepository';
import { themeTokens, SYS_BAR_TRANSPARENT } from '../theme';

const DOMAIN: number = 0x0000;
const TAG: string = 'GoalKeeper';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onCreate');
    // C2：注入 AbilityContext，使仓库加载/落盘今日打卡状态（持久化）
    goalRepository.init(this.context);
  }

  onDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onDestroy');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageCreate');

    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(DOMAIN, TAG, 'Failed to load the content. Cause: %{public}s', JSON.stringify(err));
        return;
      }
      hilog.info(DOMAIN, TAG, '%{public}s', 'Succeeded in loading the content.');
    });

    // 沉浸式：开全屏让系统栏（状态栏/导航条）透明，页面背景可延伸到其下方，与 app 背景融为一体。
    // 状态栏颜色不再填纯色块（那样仍是两个拼接区域），而是透明露出页面背景；内容色随主题取反（dark 下浅色）。
    windowStage.getMainWindow().then((win: window.Window) => {
      const t = themeTokens('liquid');
      win.setWindowLayoutFullScreen(true).catch(() => {});
      win.setWindowSystemBarProperties({
        statusBarColor: SYS_BAR_TRANSPARENT,
        statusBarContentColor: t.textPrimary,
        navigationBarColor: SYS_BAR_TRANSPARENT,
        navigationBarContentColor: t.textPrimary
      }).catch(() => {});
    }).catch(() => {});
  }

  onWindowStageDestroy(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onWindowStageDestroy');
  }

  onForeground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onForeground');
  }

  onBackground(): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onBackground');
  }
}
