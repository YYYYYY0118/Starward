// 长期目标详情 Sheet（底部上拉弹窗）。由 BoardPage 配合 BottomSheet 使用，
// 自身负责 70% 高度、顶部圆角与上滑过渡；关闭通过 @Link show 反写。
import { Goal, KRItem, KRMilestone } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { milestoneColor, milestoneLabel, ACCENT_WARN, SUCCESS_GREEN, SUCCESS_BG, krProgress, computePlanProgress } from '../utils/goalLogic';

@Component
export struct LongGoalDetailSheet {
  goal: Goal = {} as Goal;
  @Link show: boolean;
  @StorageLink('theme')
  theme: string = 'liquid';

  // 跨所有 KR 找进行中的关键步骤标题（副标题用）
  getActiveMilestoneTitle(): string {
    const krs: KRItem[] = this.goal.krs ?? [];
    for (const kr of krs) {
      const ms: KRMilestone[] = kr.milestones ?? [];
      const active: KRMilestone | undefined = ms.find((m: KRMilestone): boolean => m.status === 'active');
      if (active) {
        return active.title;
      }
    }
    return '';
  }

  // 目标总进度：与 BoardPage 卡片同口径（短期=行动完成率 / 长期=各 KR 进度均值）
  overallProgress(): number {
    return computePlanProgress(this.goal);
  }

  hasKrs(): boolean {
    return this.goal.krs !== undefined && this.goal.krs.length > 0;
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

          // 总进度（与 BoardPage 卡片同口径：短期=行动完成率 / 长期=各 KR 进度均值）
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

          // KR 树（KR 量化进度 + 关键步骤）
          if (this.hasKrs()) {
            Column({ space: uiTokens.listSpace }) {
              Text('关键结果')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
                .alignSelf(ItemAlign.Start)
              ForEach(this.goal.krs ?? [], (kr: KRItem, idx: number) => {
                Column({ space: 6 }) {
                  Row({ space: 8 }) {
                    Text(kr.title)
                      .fontSize(15)
                      .fontColor(themeTokens(this.theme).textPrimary)
                      .layoutWeight(1)
                    if (kr.kr) {
                      Text(`${krProgress(kr.kr)}%`)
                        .fontSize(13)
                        .fontWeight(FontWeight.Bold)
                        .fontColor(uiTokens.accentGold)
                    }
                  }
                  .width('100%')
                  if (kr.kr) {
                    Row() {
                      Row()
                        .width(`${krProgress(kr.kr)}%`)
                        .height('100%')
                        .backgroundColor(uiTokens.accentGold)
                        .borderRadius(2)
                        .margin({ top: 2 })
                    }
                    .width('100%')
                    .height(4)
                    .backgroundColor(themeTokens(this.theme).bubbleAi)
                    .borderRadius(2)
                  }
                  if (kr.milestones && kr.milestones.length > 0) {
                    ForEach(kr.milestones, (m: KRMilestone) => {
                      Row({ space: 10 }) {
                        Circle()
                          .width(10)
                          .height(10)
                          .fill(milestoneColor(m.status ?? 'todo'))
                          .margin({ top: 4 })
                        Column({ space: 2 }) {
                          Text(m.title)
                            .fontSize(13)
                            .fontColor(m.status === 'todo' ? themeTokens(this.theme).textTertiary : themeTokens(this.theme).textPrimary)
                            .width('100%')
                          if (m.note) {
                            Text(`${milestoneLabel(m.status ?? 'todo')} · ${m.note}`)
                              .fontSize(12)
                              .fontColor(m.status === 'active' ? ACCENT_WARN : themeTokens(this.theme).textTertiary)
                              .width('100%')
                          }
                        }
                        .layoutWeight(1)
                        .alignItems(HorizontalAlign.Start)
                      }
                      .width('100%')
                    }, (m: KRMilestone, i: number) => 'km_' + idx.toString() + '_' + i.toString())
                  }
                }
                .width('100%')
                .padding(10)
                .backgroundColor(themeTokens(this.theme).bubbleAi)
                .borderRadius(12)
              }, (kr: KRItem, idx: number) => 'kr_' + idx.toString())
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
