// 短期目标详情 Sheet（底部上拉弹窗）。由 BoardPage 配合 BottomSheet 使用，
// 自身负责 70% 高度、顶部圆角与上滑过渡；关闭通过 @Link show 反写。
import { Goal, ActionItem } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { ACCENT_WARN, SUCCESS_GREEN, SUCCESS_BG } from '../utils/goalLogic';

@Component
export struct ShortGoalDetailSheet {
  goal: Goal = {} as Goal;
  @Link show: boolean;
  @StorageLink('theme')
  theme: string = 'liquid';

  build() {
    Column({ space: 0 }) {
      // 顶部短横条（固定，不随内容滚动；点击关闭）
      Row()
        .width(40)
        .height(4)
        .borderRadius(uiTokens.pillRadius)
        .backgroundColor(themeTokens(this.theme).textTertiary)
        .alignSelf(ItemAlign.Center)
        .margin({ top: 12, bottom: 12 })
        .onClick(() => {
          this.show = false;
        })

      Scroll() {
        Column({ space: 16 }) {
          // 标题行：类型标签 + 标题 + 关闭
          Row() {
            Column({ space: 4 }) {
              Text('短期冲刺')
                .fontSize(12)
                .fontColor(ACCENT_WARN)
              Text(this.goal.title)
                .fontSize(24)
                .fontWeight(FontWeight.Medium)
                .fontColor(themeTokens(this.theme).textPrimary)
            }
            .layoutWeight(1)
            .alignItems(HorizontalAlign.Start)
          }
          .width('100%')

          // 描述
          Text('短期冲刺不设里程碑，只排行动清单 + 截止倒计时')
            .fontSize(14)
            .fontColor(themeTokens(this.theme).textSecondary)
            .alignSelf(ItemAlign.Start)

          // 行动清单
          Column({ space: 8 }) {
            Text('行动清单')
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textTertiary)
              .alignSelf(ItemAlign.Start)
            ForEach(this.goal.actions ?? [], (a: ActionItem) => {
              Row({ space: 8 }) {
                Text(a.done ? '✓' : '○')
                  .fontSize(16)
                  .fontColor(a.done ? SUCCESS_GREEN : themeTokens(this.theme).textTertiary)
                Text(a.title)
                  .fontSize(14)
                  .fontColor(a.done ? themeTokens(this.theme).textSecondary : themeTokens(this.theme).textPrimary)
                  .layoutWeight(1)
              }
              .width('100%')
            }, (a: ActionItem, i: number) => 'act_' + i.toString() + '_' + a.title)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

          // AI 可行性评估
          Column({ space: 8 }) {
            Text('AI 可行性评估')
              .fontSize(12)
              .fontColor(SUCCESS_GREEN)
              .alignSelf(ItemAlign.Start)
            Text(this.goal.aiAssessment ?? '-')
              .fontSize(14)
              .fontColor(SUCCESS_GREEN)
              .alignSelf(ItemAlign.Start)
          }
          .width('100%')
          .padding(12)
          .backgroundColor(SUCCESS_BG)
          .borderRadius(12)
          .alignItems(HorizontalAlign.Start)

          // 底部截止信息 + 模拟按时完成
          Row() {
            Text(`截止 D-${this.goal.dueDays ?? '-'} · ${this.goal.endDate ?? '-'}`)
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textTertiary)
            Text('模拟按时完成')
              .fontSize(12)
              .fontColor(ACCENT_WARN)
          }
          .width('100%')
          .justifyContent(FlexAlign.SpaceBetween)

          // 底部留白
          Row().height(20)
        }
        .width('100%')
        .padding({ left: 24, right: 24, top: 8, bottom: 24 })
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.TopStart)
    }
    .width('100%')
    .height('70%')
    .backgroundColor(themeTokens(this.theme).sheetBg)
    .borderRadius({ topLeft: uiTokens.sheetRadius, topRight: uiTokens.sheetRadius })
    .hitTestBehavior(HitTestMode.Block)
    .transition(TransitionEffect.translate({ y: '100%' }).animation({ duration: 320, curve: Curve.EaseOut }))
  }
}
