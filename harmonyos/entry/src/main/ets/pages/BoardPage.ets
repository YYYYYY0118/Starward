// 星图页（F6 目标看板 · v2 重构为「星图」，对齐 iOS-v2 设计图）
// 长期目标：精简面板 + 点击展开底部详情 Sheet（北极星指标 + 里程碑 + 当前行动 + AI 评估）
// 短期冲刺：行动清单 + 截止 D-day
// 候航区：原停车场（暂存想法，周检视回收）
import {
  Goal,
  ParkItem,
  Health,
  KRItem,
  KRMilestone,
  ActionItem
} from '../models';
import { themeTokens, uiTokens } from '../theme';
import { RepoSnapshot, EMPTY_REPO_SNAPSHOT } from '../data/GoalRepository';
import { BottomSheet } from '../components/BottomSheet';
import { getStatusBarHeight } from '../utils/systemBar';
import { StarMap } from '../components/StarMap';
import { LongGoalDetailSheet } from '../sheets/LongGoalDetailSheet';
import { ShortGoalDetailSheet } from '../sheets/ShortGoalDetailSheet';
import { healthColor, formatDueDays, ACCENT_WARN, computePlanProgress } from '../utils/goalLogic';
import { window, promptAction } from '@kit.ArkUI';

// 长期目标精简卡片副标题：当前关键步骤 / 停滞提示 / 北极星指标兜底
function longCardSubtitle(g: Goal): string {
  const krs: KRItem[] = g.krs ?? [];
  if (krs.length === 0) {
    return g.polaris ?? '';
  }
  for (const kr of krs) {
    const ms: KRMilestone[] = kr.milestones ?? [];
    const active: KRMilestone | undefined = ms.find((m: KRMilestone): boolean => m.status === 'active');
    if (active) {
      return active.note ? `${active.title} · ${active.note}` : active.title;
    }
  }
  const firstMs: KRMilestone[] = krs[0].milestones ?? [];
  if (firstMs.length > 0) {
    return firstMs[0].title;
  }
  return krs[0].title;
}

@Component
export struct BoardPage {
  // 全部目标（@State 持有；createGoal 后引用更新 → ForEach 即时刷新；规避隐藏 Tab 间接触发不到重 build 的陷阱）
  // ⑨ 应用级快照：仓库独占写，本页经 @StorageLink 单向读（I6）；派生计数由快照算好，无需本地镜像
  @StorageLink('repoSnapshot')
  snapshot: RepoSnapshot = EMPTY_REPO_SNAPSHOT;
  @State showDetail: boolean = false;
  @State selectedGoal: Goal = {} as Goal;
  @State showShortDetail: boolean = false;
  @State selectedShortGoal: Goal = {} as Goal;
  @State hangarExpanded: boolean = false;
  @StorageLink('theme')
  theme: string = 'liquid';
  @State statusBarH: number = 0; // 顶部状态栏高度(vp)，全屏沉浸下用于把顶部标题下移到状态栏正下方

  @Builder
  sectionTitle(title: string, count?: number) {
    Row() {
      Text(title)
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontColor(themeTokens(this.theme).textSecondary)
      if (count !== undefined) {
        Text(` · ${count}`)
          .fontSize(12)
          .fontColor(themeTokens(this.theme).textTertiary)
      }
    }
    .alignSelf(ItemAlign.Start)
    .padding({ left: 16, top: 12, bottom: 4 })
  }

  // 我的星空：星系总览卡片（已抽至独立组件 StarMap，见 components/StarMap.ets）

  openDetail(g: Goal): void {
    this.selectedGoal = g;
    this.showDetail = true;
  }

  openShortDetail(g: Goal): void {
    this.selectedShortGoal = g;
    this.showShortDetail = true;
  }

  aboutToAppear(): void {
    // ⑨ 数据经 @StorageLink('repoSnapshot') 响应式驱动，无需手动 subscribe/refresh
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.statusBarH = getStatusBarHeight(win);
    }).catch(() => {});
  }

  build() {
    Stack() {
      Scroll() {
        Column({ space: 16 }) {
          // 顶部：星图标题 + 星尘 + 添加按钮
          Row({ space: 8 }) {
            Row({ space: 8 }) {
              Text('星图')
                .fontSize(22)
                .fontWeight(FontWeight.Bold)
                .fontColor(themeTokens(this.theme).textPrimary)
              Row({ space: 4 }) {
                Text('✦')
                  .fontSize(12)
                  .fontColor(themeTokens(this.theme).textTertiary)
                Text(`星尘 ${this.snapshot.totalStardust}`)
                  .fontSize(12)
                  .fontColor(themeTokens(this.theme).textTertiary)
              }
              .alignItems(VerticalAlign.Center)
            }
            .layoutWeight(1)
            .alignItems(VerticalAlign.Center)

            Row({ space: 4 }) {
              Text('+')
                .fontSize(14)
                .fontColor('#FFFFFF')
                .fontWeight(FontWeight.Medium)
              Text('添加')
                .fontSize(14)
                .fontColor('#FFFFFF')
                .fontWeight(FontWeight.Medium)
            }
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .backgroundColor('#1D1D1F')
            .borderRadius(uiTokens.pillRadius)
            .onClick(() => {
              promptAction.showToast({ message: '去「今日」页说出你的第一个目标' });
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: this.statusBarH })
          .alignItems(VerticalAlign.Center)

          // 我的星空：星系总览卡片（外层 Row 提供左右外间距，规避横向 margin 钳制）
          Row() {
            StarMap({
              onCreate: () => {
                promptAction.showToast({ message: '去「今日」页说出你的第一个目标' });
              }
            })
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          if (this.snapshot.goals.length > 0 || this.snapshot.parkItems.length > 0) {
          // 长期目标区（无长期目标时整区隐藏）
          if (this.snapshot.longCount > 0) {
          this.sectionTitle('长期目标', this.snapshot.longCount)
          Column({ space: uiTokens.listSpace }) {
            ForEach(this.snapshot.goals.filter((g: Goal) => g.type === 'long'), (g: Goal) => {
              LongGoalCard({
                goal: g,
                onTap: () => this.openDetail(g)
              });
            }, (g: Goal) => g.id)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }

          // 短期冲刺区（无短期目标时整区隐藏）
          if (this.snapshot.shortCount > 0) {
          this.sectionTitle('短期冲刺', this.snapshot.shortCount)
          Column({ space: uiTokens.listSpace }) {
            ForEach(this.snapshot.goals.filter((g: Goal) => g.type === 'short'), (g: Goal) => {
              ShortGoalCard({
                goal: g,
                onTap: () => this.openShortDetail(g)
              });
            }, (g: Goal) => g.id)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }

          // 候航区（可折叠，原停车场）：无候航目标时整区隐藏
          if (this.snapshot.parkItems.length > 0) {
          Column() {
            Column({ space: uiTokens.listSpace }) {
              // 标题行：标题 + 展开/收起
              Row() {
                Text(`候航区 · ${this.snapshot.parkItems.length}`)
                  .fontSize(16)
                  .fontWeight(FontWeight.Medium)
                  .fontColor(themeTokens(this.theme).textPrimary)
                  .layoutWeight(1)
                Text(this.hangarExpanded ? '收起 ▲' : '展开 ▼')
                  .fontSize(14)
                  .fontColor(ACCENT_WARN)
              }
              .width('100%')
              .onClick(() => this.hangarExpanded = !this.hangarExpanded)

              // 展开时列出项目
              if (this.hangarExpanded) {
                Column({ space: 10 }) {
                  ForEach(this.snapshot.parkItems.slice(), (p: ParkItem) => {
                    Row({ space: 8 }) {
                      Text('·')
                        .fontSize(20)
                        .fontColor(themeTokens(this.theme).textSecondary)
                        .margin({ top: -4 })
                      Text(`${p.text}${p.conflict ? '——' + p.conflict : ''}`)
                        .fontSize(14)
                        .fontColor(themeTokens(this.theme).textSecondary)
                        .layoutWeight(1)
                    }
                    .width('100%')
                  }, (p: ParkItem) => p.id)
                }
                .width('100%')
              }
            }
            .width('100%')
            .padding(16)
            .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
            .borderRadius(uiTokens.cardRadius)
            .border({
              width: 0.5,
              color: this.theme === 'dark' ? uiTokens.hangarDashDark : uiTokens.hangarDashLight,
              style: BorderStyle.Dashed
            })
            .borderColor(themeTokens(this.theme).textTertiary)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })
          }
          }
        }
        .width('100%')
        .padding({ bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
      .align(Alignment.TopStart)
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)
    .onVisibleAreaChange([0, 1], (_isVisible: boolean, _ratio: number): void => {
      // ⑨ 数据源已提升至 @StorageLink('repoSnapshot')，切回 Tab 时自动用最新快照重 build，无需手动刷新
    })

      // 长期目标详情 Sheet（底部弹窗，蒙层由 BottomSheet 统一处理）
      BottomSheet({ show: $showDetail }) {
        LongGoalDetailSheet({ goal: this.selectedGoal, show: $showDetail })
      }
      // 短期目标详情 Sheet（底部弹窗）
      BottomSheet({ show: $showShortDetail }) {
        ShortGoalDetailSheet({ goal: this.selectedShortGoal, show: $showShortDetail })
      }
    }
    .width('100%')
    .height('100%')
    .expandSafeArea()
  }
}

// 长期目标精简卡片：标题 + 进度百分比 + 进度条 + 当前里程碑/状态
@Component
struct LongGoalCard {
  goal: Goal = {} as Goal;
  onTap?: () => void;
  @StorageLink('theme')
  theme: string = 'liquid';

  getSubtitle(): string {
    return longCardSubtitle(this.goal);
  }

  // 卡片进度：有计划树(kr/milestone/cadence)时用加权统一进度，否则回退 goal.progress
  getProgress(): number {
    return computePlanProgress(this.goal);
  }

  build() {
    Column({ space: uiTokens.listSpace }) {
      Row() {
        Text(this.goal.title)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(themeTokens(this.theme).textPrimary)
          .layoutWeight(1)
        Row({ space: 4 }) {
          Text(`${this.getProgress()}%`)
            .fontSize(18)
            .fontWeight(FontWeight.Medium)
            .fontColor(healthColor(this.goal.health))
          Text('›')
            .fontSize(18)
            .fontColor(themeTokens(this.theme).textTertiary)
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')

      // 进度条
      Row() {
        Row()
          .width(`${this.getProgress()}%`)
          .height('100%')
          .backgroundColor(healthColor(this.goal.health))
          .borderRadius(uiTokens.pillRadius)
      }
      .width('100%')
      .height(6)
      .backgroundColor(themeTokens(this.theme).bubbleAi)
      .borderRadius(uiTokens.pillRadius)

      // 副标题
      Text(this.getSubtitle())
        .fontSize(13)
        .fontColor(this.goal.health === 'yellow' || this.goal.health === 'red'
          ? healthColor(this.goal.health)
          : themeTokens(this.theme).textTertiary)
        .alignSelf(ItemAlign.Start)
    }
    .width('100%')
    .padding(16)
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(uiTokens.cardRadius)
    .onClick(() => {
      if (this.onTap) {
        this.onTap();
      }
    })
  }
}


function shortStatusLabel(g: Goal): string {
  if (g.health === 'red') {
    return '已停滞';
  }
  if (g.health === 'yellow') {
    return '刚启程';
  }
  return '进行中';
}

function shortCardSubtitle(g: Goal): string {
  const actions: ActionItem[] = g.actions ?? [];
  const done: number = actions.filter((a: ActionItem): boolean => a.done).length;
  return `${shortStatusLabel(g)} · 行动 ${done}/${actions.length} 项`;
}

// 短期冲刺卡：精简面板 + 点击展开详情 Sheet
@Component
struct ShortGoalCard {
  goal: Goal = {} as Goal;
  onTap?: () => void;
  @StorageLink('theme')
  theme: string = 'liquid';

  getSubtitle(): string {
    return shortCardSubtitle(this.goal);
  }

  // 卡片进度：有计划树(kr/milestone/cadence)时用加权统一进度，否则回退 goal.progress
  getProgress(): number {
    return computePlanProgress(this.goal);
  }

  build() {
    Column({ space: uiTokens.listSpace }) {
      // 标题 + D-day + 箭头
      Row() {
        Text(this.goal.title)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(themeTokens(this.theme).textPrimary)
          .layoutWeight(1)
        Row({ space: 4 }) {
          if (this.goal.dueDays !== undefined) {
            Text(formatDueDays(this.goal.dueDays))
              .fontSize(13)
              .fontColor($r('app.color.countdown_text'))
              .padding({ left: 8, right: 8, top: 3, bottom: 3 })
              .backgroundColor($r('app.color.countdown_bg'))
              .borderRadius(10)
          }
          Text('›')
            .fontSize(18)
            .fontColor(themeTokens(this.theme).textTertiary)
        }
        .alignItems(VerticalAlign.Center)
      }
      .width('100%')

      // 进度条
      Row() {
        Row()
          .width(`${this.getProgress()}%`)
          .height('100%')
          .backgroundColor(healthColor(this.goal.health))
          .borderRadius(uiTokens.pillRadius)
      }
      .width('100%')
      .height(6)
      .backgroundColor(themeTokens(this.theme).bubbleAi)
      .borderRadius(uiTokens.pillRadius)

      // 副标题：状态 · 行动清单 N 项
      Text(this.getSubtitle())
        .fontSize(13)
        .fontColor(themeTokens(this.theme).textSecondary)
        .alignSelf(ItemAlign.Start)
    }
    .width('100%')
    .padding(16)
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(uiTokens.cardRadius)
    .onClick(() => {
      if (this.onTap) {
        this.onTap();
      }
    })
  }
}


