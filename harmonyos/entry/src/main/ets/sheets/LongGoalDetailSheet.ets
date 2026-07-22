// 长期目标详情 Sheet（底部上拉弹窗）。由 BoardPage 配合 BottomSheet 使用，
// 自身负责 70% 高度、顶部圆角与上滑过渡；关闭通过 @Link show 反写。
import { Goal, Milestone, MilestoneStatus, PlanItem } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { milestoneColor, milestoneLabel, ACCENT_WARN, SUCCESS_GREEN, SUCCESS_BG, planItemProgress, computePlanProgress } from '../utils/goalLogic';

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

  // 目标总进度：与 BoardPage 卡片同口径（优先加权计划树，无计划树回退 goal.progress）
  overallProgress(): number {
    return computePlanProgress(this.goal);
  }

  hasPlan(): boolean {
    return this.goal.plan !== undefined && this.goal.plan.length > 0;
  }

  // 计划节点类型标签（量化 / 节奏 / 节点）
  planKindTag(it: PlanItem): string {
    switch (it.kind) {
      case 'kr': return '量化';
      case 'cadence': return '节奏';
      default: return '节点';
    }
  }

  // 计划节点副文案（按 kind 展示关键字段）
  planSub(it: PlanItem): string {
    switch (it.kind) {
      case 'kr': {
        const k = it.kr;
        if (!k) { return ''; }
        const u: string = k.unit ? k.unit : '';
        return `${k.currentValue}${u} / ${k.targetValue}${u}（起 ${k.startValue}${u}）`;
      }
      case 'cadence': {
        const c = it.cadence;
        if (!c) { return ''; }
        return `本周 ${c.doneThisWeek} / ${c.freqPerWeek} 次`;
      }
      default:
        return it.done ? '已完成' : '未开始';
    }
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
            .fontColor(ACCENT_WARN)
            .alignSelf(ItemAlign.Start)

          // 标题
          Text(this.goal.title)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textPrimary)
            .alignSelf(ItemAlign.Start)

          // 总进度（与 BoardPage 卡片同口径：加权计划树，无计划树回退 goal.progress）
          Column({ space: 6 }) {
            Row() {
              Text('总进度')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
              Text(`${this.overallProgress()}%`)
                .fontSize(16)
                .fontWeight(FontWeight.Bold)
                .fontColor(uiTokens.accentGold)
                .layoutWeight(1)
                .textAlign(TextAlign.End)
            }
            .width('100%')
            // 进度条
            Row() {
              Row()
                .width(`${this.overallProgress()}%`)
                .height('100%')
                .backgroundColor(uiTokens.accentGold)
                .borderRadius(uiTokens.pillRadius)
            }
            .width('100%')
            .height(6)
            .backgroundColor(themeTokens(this.theme).bubbleAi)
            .borderRadius(uiTokens.pillRadius)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)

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

          // 统一计划树（有则渲染；取代下方旧 milestones 展示）
          if (this.hasPlan()) {
            Column({ space: uiTokens.listSpace }) {
              Text('计划')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              ForEach(this.goal.plan ?? [], (it: PlanItem, idx: number) => {
                Row({ space: 10 }) {
                  Text(this.planKindTag(it))
                    .fontSize(10)
                    .fontColor(ACCENT_WARN)
                    .margin({ top: 4 })
                  Column({ space: 2 }) {
                    Text(it.title)
                      .fontSize(15)
                      .fontColor(it.kind === 'milestone' && !it.done
                        ? themeTokens(this.theme).textTertiary
                        : themeTokens(this.theme).textPrimary)
                      Text(this.planSub(it))
                        .fontSize(12)
                        .fontColor(themeTokens(this.theme).textTertiary)
                    // 进度条（kr/cadence 有量化进度时展示）
                    if (it.kind !== 'milestone') {
                      Row()
                        .width(`${planItemProgress(it)}%`)
                        .height(4)
                        .backgroundColor(uiTokens.accentGold)
                        .borderRadius(2)
                        .margin({ top: 2 })
                    }
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Text(`${planItemProgress(it)}%`)
                    .fontSize(13)
                    .fontWeight(FontWeight.Bold)
                    .fontColor(uiTokens.accentGold)
                }
                .width('100%')
              }, (_it: PlanItem, idx: number) => 'plan-' + idx)
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
          }

          // 里程碑（仅无统一计划树时回退展示）
          if (!this.hasPlan() && this.goal.milestones && this.goal.milestones.length > 0) {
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
                        .fontColor(m.status === 'active' ? ACCENT_WARN : themeTokens(this.theme).textTertiary)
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
                .fontColor(SUCCESS_GREEN)
                .alignSelf(ItemAlign.Start)
              Text(this.goal.aiAssessment)
                .fontSize(14)
                .fontColor(SUCCESS_GREEN)
                .alignSelf(ItemAlign.Start)
            }
            .width('100%')
            .padding(12)
            .backgroundColor(SUCCESS_BG)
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
