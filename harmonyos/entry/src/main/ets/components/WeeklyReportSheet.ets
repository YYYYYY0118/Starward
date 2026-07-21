// 周报卡片（F9）：每周一首开弹出的半屏交互卡片，展示本周目标进展与计划（快照语义）。
// 复用通用 BottomSheet 的遮罩 + 开关机制；本组件自管半屏高度、顶部圆角与内容布局。
// 用法：BottomSheet({ show: $showWeeklySheet }) { WeeklyReportSheet({ report: this.weeklyReport, show: $showWeeklySheet, onViewStarMap: ... }) }
import { themeTokens, uiTokens } from '../theme';
import { WeeklyReport } from '../models';

@Component
export struct WeeklyReportSheet {
  @StorageLink('theme')
  theme: string = 'liquid';
  @Link show: boolean;
  report: WeeklyReport | null = null;
  onViewStarMap: () => void = () => {};

  @Builder
  section(title: string, body: string) {
    Column({ space: 6 }) {
      Text(title)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(uiTokens.accentGold)
      Text(body)
        .fontSize(14)
        .fontColor(themeTokens(this.theme).textSecondary)
        .lineHeight(20)
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      // 顶部拖拽条
      Column()
        .width(36)
        .height(4)
        .borderRadius(2)
        .backgroundColor(themeTokens(this.theme).textTertiary)
        .opacity(0.4)
        .margin({ top: 10, bottom: 14 })

      if (this.report !== null) {
        Column({ space: 18 }) {
          // 标题区
          Column({ space: 4 }) {
            Text('本周目标进展与计划')
              .fontSize(18)
              .fontWeight(FontWeight.Bold)
              .fontColor(themeTokens(this.theme).textPrimary)
            Text('统计截至 ' + this.report.weekStart)
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textTertiary)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          // 进度环
          Stack({ alignContent: Alignment.Center }) {
            Progress({ value: this.report.completionRate, total: 100, type: ProgressType.Ring })
              .width(96)
              .height(96)
              .style({ strokeWidth: 9 })
              .color(uiTokens.accentGold)
            Text(this.report.completionRate.toString() + '%')
              .fontSize(20)
              .fontWeight(FontWeight.Bold)
              .fontColor(themeTokens(this.theme).textPrimary)
          }
          .width('100%')
          .margin({ top: 4, bottom: 4 })

          // 三段
          this.section('本周进展', this.report.summary)
          if (this.report.gaps.length > 0) {
            this.section('待补缺口', this.report.gaps)
          }
          this.section('本周计划', this.report.nextWeekPlan)
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }

      // 底部按钮
      Row({ space: 12 }) {
        Button('记下了')
          .height(44)
          .layoutWeight(1)
          .borderRadius(uiTokens.pillRadius)
          .backgroundColor(uiTokens.accentGold)
          .fontColor(uiTokens.selectedBtnText)
          .onClick(() => {
            this.show = false;
          })
        Button('看星图')
          .height(44)
          .layoutWeight(1)
          .borderRadius(uiTokens.pillRadius)
          .backgroundColor(themeTokens(this.theme).cardBg)
          .fontColor(themeTokens(this.theme).textPrimary)
          .border({ width: 1, color: themeTokens(this.theme).cardBorder })
          .onClick(() => {
            this.onViewStarMap();
          })
      }
      .width('100%')
      .margin({ top: 8 })
    }
    .width('100%')
    .height('80%')
    .backgroundColor(themeTokens(this.theme).sheetBg)
    .borderRadius({ topLeft: uiTokens.sheetRadius, topRight: uiTokens.sheetRadius })
    .padding({ left: 20, right: 20, bottom: 24 })
  }
}
