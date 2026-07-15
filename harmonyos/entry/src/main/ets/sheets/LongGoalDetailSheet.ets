// 长期目标详情 Sheet（底部上拉弹窗）。由 BoardPage 配合 BottomSheet 使用，
// 自身负责 70% 高度、顶部圆角与上滑过渡；关闭通过 @Link show 反写。
import { Goal, Milestone, MilestoneStatus, themeTokens, uiTokens } from '../models';

// 里程碑状态点颜色
function milestoneColor(s: MilestoneStatus): string {
  if (s === 'done') {
    return '#57A64B';
  }
  if (s === 'active') {
    return '#2F6FE4';
  }
  if (s === 'paused') {
    return '#E0443E';
  }
  return '#C7C7CC';
}

// 里程碑状态文案
function milestoneLabel(s: MilestoneStatus): string {
  if (s === 'done') {
    return '已完成';
  }
  if (s === 'active') {
    return '进行中';
  }
  if (s === 'paused') {
    return '已停滞';
  }
  return '未开始';
}

@Component
export struct LongGoalDetailSheet {
  goal: Goal = {} as Goal;
  @Link show: boolean;
  @StorageLink('theme')
  theme: string = 'liquid';

  getActiveMilestoneTitle(): string {
    const ms = this.goal.milestones ?? [];
    const active = ms.find((m: Milestone) => m.status === 'active');
    return active ? active.title : '';
  }

  build() {
    Column({ space: 0 }) {
      // 顶部短横条（点击关闭，与蒙层点击关闭一致）
      Row() {
        Row()
          .width(40)
          .height(4)
          .backgroundColor(themeTokens(this.theme).textTertiary)
          .borderRadius(uiTokens.pillRadius)
      }
      .width('100%')
      .padding({ top: 12, bottom: 12 })
      .justifyContent(FlexAlign.Center)
      .onClick(() => {
        this.show = false;
      })

      Scroll() {
        Column({ space: 20 }) {
          // 类型标签
          Text('长期目标')
            .fontSize(12)
            .fontColor('#E6A53C')
            .alignSelf(ItemAlign.Start)

          // 标题
          Text(this.goal.title)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textPrimary)
            .alignSelf(ItemAlign.Start)

          // 北极星指标
          if (this.goal.polaris) {
            Column({ space: 6 }) {
              Text('北极星指标')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              Text(this.goal.polaris)
                .fontSize(16)
                .fontColor(themeTokens(this.theme).textPrimary)
                .alignSelf(ItemAlign.Start)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          // 里程碑
          if (this.goal.milestones && this.goal.milestones.length > 0) {
            Column({ space: uiTokens.listSpace }) {
              Text('里程碑')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              ForEach(this.goal.milestones, (m: Milestone) => {
                Row({ space: 10 }) {
                  Circle()
                    .width(10)
                    .height(10)
                    .fill(milestoneColor(m.status))
                    .margin({ top: 4 })
                  Column({ space: 2 }) {
                    Text(m.title)
                      .fontSize(15)
                      .fontColor(m.status === 'todo' ? themeTokens(this.theme).textTertiary : themeTokens(this.theme).textPrimary)
                      .fontWeight(m.status === 'active' ? FontWeight.Medium : FontWeight.Normal)
                    if (m.note) {
                      Text(`${milestoneLabel(m.status)} · ${m.note}`)
                        .fontSize(12)
                        .fontColor(m.status === 'active' ? '#E6A53C' : themeTokens(this.theme).textTertiary)
                    }
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                }
                .width('100%')
              }, (m: Milestone) => m.id)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          // 当前行动清单
          if (this.goal.currentActions && this.goal.currentActions.length > 0) {
            Column({ space: 8 }) {
              Text(`当前行动清单 · ${this.getActiveMilestoneTitle()}`)
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              ForEach(this.goal.currentActions, (a: string) => {
                Text('· ' + a)
                  .fontSize(15)
                  .fontColor(themeTokens(this.theme).textSecondary)
                  .alignSelf(ItemAlign.Start)
              }, (a: string) => a)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          // AI 评估
          if (this.goal.aiAssessment) {
            Column({ space: 6 }) {
              Text('AI 可行性评估')
                .fontSize(12)
                .fontColor('#57A64B')
                .alignSelf(ItemAlign.Start)
              Text(this.goal.aiAssessment)
                .fontSize(14)
                .fontColor('#57A64B')
                .alignSelf(ItemAlign.Start)
            }
            .width('100%')
            .padding(12)
            .backgroundColor('rgba(87,166,75,0.08)')
            .borderRadius(12)
            .alignItems(HorizontalAlign.Start)
          }

          // 起止时间
          Text(`开始 ${this.goal.startDate ?? '-'} · 目标 ${this.goal.endDate ?? '-'}`)
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
            .alignSelf(ItemAlign.Start)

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
    }
    .width('100%')
    .height('70%')
    .backgroundColor(themeTokens(this.theme).cardBg)
    .borderRadius({ topLeft: 24, topRight: 24 })
    .hitTestBehavior(HitTestMode.Block)
    .transition(TransitionEffect.translate({ y: '100%' }).animation({ duration: 320, curve: Curve.EaseOut }))
  }
}
