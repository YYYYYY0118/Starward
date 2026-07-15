import { BoardPage } from './BoardPage';
import { ChatPage } from './ChatPage';
import { SettingsPage } from './SettingsPage';
import { themeTokens } from '../models';
import { goalRepository } from '../data/GoalRepository';

@Entry
@Component
struct Index {
  @State currentTab: number = 0;
  @State private ready: boolean = false;
  @State private loadError: string = '';
  @StorageLink('theme')
  theme: string = 'liquid';

  aboutToAppear(): void {
    this.loadData();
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
  tabBar(title: string, icon: Resource, iconActive: Resource, index: number) {
    Column({ space: 1 }) {
      SymbolGlyph(this.currentTab === index ? iconActive : icon)
        .fontSize(20)
        .fontColor([this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary])
      Text(title)
        .fontSize(10)
        .fontColor(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
    }
    .height(50)
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(themeTokens(this.theme).pageBg)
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
        }.tabBar(this.tabBar('今日', $r('sys.symbol.sun_min'), $r('sys.symbol.sun_min_fill'), 0))

        TabContent() {
          BoardPage()
        }.tabBar(this.tabBar('星图', $r('sys.symbol.star'), $r('sys.symbol.star_fill'), 1))

        TabContent() {
          SettingsPage()
        }.tabBar(this.tabBar('我的', $r('sys.symbol.person'), $r('sys.symbol.person_fill'), 2))
      }
      .divider({ strokeWidth: 0 })
      .onChange((index: number) => {
        this.currentTab = index;
      })
      .backgroundColor(themeTokens(this.theme).pageBg)
      .width('100%')
      .height('100%')
    }
  }
}
