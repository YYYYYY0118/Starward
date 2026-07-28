import { AbilityConstant, UIAbility, Want } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { window } from '@kit.ArkUI';
import { goalRepository, setMockMode } from '../data/GoalRepository';
import { initApiBaseUrl } from '../data/http';
import { applySystemBarProperties } from '../utils/systemBar';

const DOMAIN: number = 0x0000;
const TAG: string = 'Starward';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    hilog.info(DOMAIN, TAG, '%{public}s', 'Ability onCreate');
    // 测试注入点：Instrument UI 测试通过 Want 参数 weeklyForceMonday=true 强制"周一"
    this.applyWeeklyForceFlag(want);
    // 测试注入点：Want 带 mockData=true 时切到 MockGoalRepository 本地种子（无后端也能验证周报内容）
    this.applyMockFlag(want);
    // C2：注入 AbilityContext，使仓库加载/落盘今日打卡状态（持久化）
    goalRepository.init(this.context);
    // S2：从 string.json 读取 api_base_url，并按 ENFORCE_HTTPS 处理 scheme（防源码硬编码明文地址）
    initApiBaseUrl(this.context);
  }

  onNewWant(want: Want): void {
    this.applyWeeklyForceFlag(want);
    this.applyMockFlag(want);
  }

  // 测试注入点：Instrument UI 测试通过 Want 参数 weeklyForceMonday=true 强制"周一"，
  // 使周报弹出判定在任意一天也可触发。跨进程场景：参数随 Want 经 IPC 传入主 app 进程，
  // 在本进程 AppStorage 写入，Index 页面 @StorageLink 即可读到。生产环境无此参数，行为不变。
  private applyWeeklyForceFlag(want: Want): void {
    const params: Record<string, Object> | undefined =
      want.parameters as Record<string, Object> | undefined;
    const flag: Object | undefined = params !== undefined ? params['weeklyForceMonday'] : undefined;
    if (flag !== undefined && flag !== null && flag.toString() === 'true') {
      AppStorage.setOrCreate('weeklyForceMonday', true);
    }
  }

  // 测试注入点：Instrument UI 测试通过 Want 参数 mockData=true 切到 MockGoalRepository 本地种子，
  // 使无后端的真机也能生成确定性周报内容（5 目标 / 完成率 52% / 1 项偏离）。
  // 生产环境无此参数，_useMock 恒为 false → 始终走 HttpGoalRepository，行为不变。
  private applyMockFlag(want: Want): void {
    const params: Record<string, Object> | undefined =
      want.parameters as Record<string, Object> | undefined;
    const flag: Object | undefined = params !== undefined ? params['mockData'] : undefined;
    if (flag !== undefined && flag !== null && flag.toString() === 'true') {
      setMockMode(true);
    }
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
      win.setWindowLayoutFullScreen(true).catch(() => {});
      applySystemBarProperties(win, 'liquid');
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
