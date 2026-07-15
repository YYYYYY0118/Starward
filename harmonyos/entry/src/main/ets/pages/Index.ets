import { BoardPage } from './BoardPage';
import { ChatPage } from './ChatPage';
import { SettingsPage } from './SettingsPage';
import { themeTokens } from '../models';

@Entry
@Component
struct Index {
  @State currentTab: number = 0;
  @StorageLink('theme')
  theme: string = 'liquid';

  @Builder
  dividerLine() {
    Row() {}
      .width('100%')
      .height(0.5)
      .backgroundColor(themeTokens(this.theme).isDark ? 'rgba(255,255,255,0.14)' : 'rgba(0,0,0,0.08)')
  }

  @Builder
  tabBar(title: string, icon: Resource, index: number) {
    Column({ space: 1 }) {
      SymbolGlyph(icon)
        .fontSize(20)
        .fontColor([this.currentTab === index ? $r('app.color.accent_blue') : themeTokens(this.theme).textTertiary])
      Text(title)
        .fontSize(10)
        .fontColor(this.currentTab === index ? $r('app.color.accent_blue') : themeTokens(this.theme).textTertiary)
    }
    .height(50)
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(themeTokens(this.theme).pageBg)
    // tab 栏背景跟随主题质感（liquid 下趋近白），上边缘分隔线随 isDark 切换
    .overlay(this.dividerLine, { align: Alignment.Top })
  }

  build() {
    // 打开即达：默认进入今日 Tab（对齐 v2 设计：今日/星图/我的）
    Tabs({ barPosition: BarPosition.End }) {
      TabContent() {
        ChatPage()
      }.tabBar(this.tabBar('今日', $r('sys.symbol.sun_min'), 0))

      TabContent() {
        BoardPage()
      }.tabBar(this.tabBar('星图', $r('sys.symbol.star'), 1))

      TabContent() {
        SettingsPage()
      }.tabBar(this.tabBar('我的', $r('sys.symbol.person'), 2))
    }
    .onChange((index: number) => {
      this.currentTab = index;
    })
    .backgroundColor(themeTokens(this.theme).pageBg)
    .width('100%')
    .height('100%')
  }
}
