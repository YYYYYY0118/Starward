import { BoardPage } from './BoardPage';
import { ChatPage } from './ChatPage';
import { SettingsPage } from './SettingsPage';
import { themeTokens, uiTokens, SYS_BAR_TRANSPARENT } from '../theme';
import { goalRepository } from '../data/GoalRepository';
import { window } from '@kit.ArkUI';

@Entry
@Component
struct Index {
  @State currentTab: number = 0;
  @State private ready: boolean = false;
  @State private loadError: string = '';
  @StorageLink('theme')
  @Watch('onThemeChange')
  theme: string = 'liquid';

  private mainWin: window.Window | null = null;

  aboutToAppear(): void {
    this.loadData();
    // 跟随主题同步状态栏/导航条：系统栏默认是系统色，与页面 pageBg 不融合；
    // 此处把背景设为当前主题兜底底色 pageBg、内容色取 textPrimary（暗色主题自动反白），
    // 使顶部消息栏与北极星背景一致、且时间/电量始终可读。
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.mainWin = win;
      this.applySystemBar();
    }).catch(() => {});
  }

  // 主题切换（@Watch）或窗口就绪时调用：把系统栏（顶部状态栏 + 底部导航条）配色同步为当前主题
  private onThemeChange(): void {
    this.applySystemBar();
  }

  private applySystemBar(): void {
    if (!this.mainWin) {
      return;
    }
    const t = themeTokens(this.theme);
    this.mainWin.setWindowSystemBarProperties({
      statusBarColor: SYS_BAR_TRANSPARENT,
      statusBarContentColor: t.textPrimary,
      navigationBarColor: SYS_BAR_TRANSPARENT,
      navigationBarContentColor: t.textPrimary
    }).catch(() => {});
  }

  // 启动门控：先登录拿 token，再拉真实看板；完成后才放行三 Tab 页面的首次渲染
  // （三页面在 build 时同步读 goalRepository，必须先有数据再挂载，否则首屏空白）。
  private async loadData(): Promise<void> {
    try {
      await goalRepository.bootstrap();
      this.ready = true;
    } catch (e) {
      this.loadError = (e instanceof Error) ? e.message : String(e);
    }
  }

  @Builder
  tabBar(title: string, icon: Resource, iconActive: Resource, index: number, useSunIcon: boolean) {
    Column({ space: 1 }) {
      if (useSunIcon) {
        // 太阳图标（中心圆 + 4 射线；选中圆 fill 实色，未选中仅描边）。
        // 放大思路（用户自改）：不把几何塞进 24×24 viewPort，而是把路径坐标直接写到 24 之外
        // （中心≈(36,36)、最大到 64），让太阳物理绘制远超 Shape 的 24vp 框 → 真正放大。
        // 关键认知：ArkUI Shape.viewPort 是子组件逻辑坐标系、非裁剪框，子 Path 坐标超出 viewPort
        // 仍可绘制（Shape 不 clip 时），按 缩放系数(=Shape尺寸/viewPort尺寸) 映射到显示区。
        // 圆盘 `A14,14` 配 M36,22…36,50（两点距 28 = 2r，半径声明正确、渲染器不再隐式放大）；
        // 4 条射线为上下左右 cardinal（M=tip、L=inner，tip 到 8/64、inner 到 14/58）；strokeWidth 1.5。
        Shape() {
          Path()
            .width(24)
            .height(24)
            .commands('M36,22 A14,14 0 1,1 36,50 A14,14 0 1,1 36,22 Z')
            .fill(this.currentTab === index ? themeTokens(this.theme).tabActive : 'rgba(0,0,0,0)')
            .stroke(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
            .strokeWidth(1.5)
          Path()
            .width(24)
            .height(24)
            .commands('M36,8 L36,14 M36,58 L36,64 M8,36 L14,36 M58,36 L64,36')
            .fill('rgba(0,0,0,0)')
            .stroke(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
            .strokeWidth(1.5)
            .strokeLineCap(LineCapStyle.Round)
        }
        .viewPort({ x: 0, y: 0, width: 24, height: 24 })
        .width(24)
        .height(24)
      } else {
        SymbolGlyph(this.currentTab === index ? iconActive : icon)
          .fontSize(20)
          .fontColor([this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary])
      }
      Text(title)
        .fontSize(10)
        .fontColor(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
    }
    .height(50)
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(themeTokens(this.theme).pageBg)
    .expandSafeArea()
  }

  // 门控页：加载中 / 加载失败（带重试）
  @Builder
  private gateView(): void {
    Column() {
      if (this.loadError.length > 0) {
        Text('星图加载失败')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(themeTokens(this.theme).textPrimary)
        Text(this.loadError)
          .fontSize(13)
          .fontColor('#D97706')
          .margin({ top: 8, bottom: 16 })
          .constraintSize({ maxWidth: '80%' })
        Button('重试').onClick(() => {
          this.loadError = '';
          this.loadData();
        })
      } else {
        LoadingProgress()
          .width(36)
          .height(36)
          .color(themeTokens(this.theme).textSecondary)
        Text('正在唤醒你的星图…')
          .fontSize(14)
          .fontColor(themeTokens(this.theme).textSecondary)
          .margin({ top: 12 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(themeTokens(this.theme).pageBg)
  }

  build() {
    if (!this.ready) {
      this.gateView();
    } else {
      // 打开即达：默认进入今日 Tab（对齐 v2 设计：今日/星图/我的）
      Tabs({ barPosition: BarPosition.End }) {
        TabContent() {
          ChatPage()
        }.tabBar(this.tabBar('今日', $r('sys.symbol.checkmark_circle'), $r('sys.symbol.checkmark_circle_fill'), 0, true))

        TabContent() {
          BoardPage()
        }.tabBar(this.tabBar('星图', $r('sys.symbol.star'), $r('sys.symbol.star_fill'), 1, false))

        TabContent() {
          SettingsPage()
        }.tabBar(this.tabBar('我的', $r('sys.symbol.person'), $r('sys.symbol.person_fill'), 2, false))
      }
      .divider({ strokeWidth: 0 })
      .onChange((index: number) => {
        this.currentTab = index;
      })
      .backgroundColor(themeTokens(this.theme).pageBg)
      .expandSafeArea()
      .padding({ bottom: uiTokens.tabBarLift })
      .width('100%')
      .height('100%')
    }
  }
}
