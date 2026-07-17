// 星图页（F6 目标看板 · v2 重构为「星图」，对齐 iOS-v2 设计图）
// 长期目标：精简面板 + 点击展开底部详情 Sheet（北极星指标 + 里程碑 + 当前行动 + AI 评估）
// 短期冲刺：行动清单 + 截止 D-day
// 候航区：原停车场（暂存想法，周检视回收）
import {
  Goal,
  ParkItem,
  Milestone,
  MilestoneStatus,
  Health
} from '../models';
import { themeTokens, uiTokens } from '../theme';
import { goalRepository } from '../data/GoalRepository';
import { BottomSheet } from '../components/BottomSheet';
import { StarMap } from '../components/StarMap';
import { LongGoalDetailSheet } from '../sheets/LongGoalDetailSheet';
import { ShortGoalDetailSheet } from '../sheets/ShortGoalDetailSheet';
import { healthColor, formatDueDays, ACCENT_WARN } from '../utils/goalLogic';
import { window } from '@kit.ArkUI';

// 长期目标精简卡片副标题：当前里程碑 / 停滞提示 / 北极星指标兜底
function longCardSubtitle(g: Goal): string {
  const ms = g.milestones ?? [];
  const active = ms.find((m: Milestone) => m.status === 'active');
  if (active) {
    return active.note ? `${active.title} · ${active.note}` : active.title;
  }
  const paused = ms.find((m: Milestone) => m.status === 'paused');
  if (paused) {
    return '已停滞 · 点击查看纠偏诊断';
  }
  if (ms.length > 0) {
    return ms[0].title;
  }
  return g.polaris ?? '';
}

@Component
export struct BoardPage {
  // 全部目标（@State 持有；createGoal 后引用更新 → ForEach 即时刷新；规避隐藏 Tab 间接触发不到重 build 的陷阱）
  @State goals: ReadonlyArray<Goal> = goalRepository.getGoals();
  @State longCount: number = goalRepository.getGoals().filter((g: Goal) => g.type === 'long').length;
  @State shortCount: number = goalRepository.getGoals().filter((g: Goal) => g.type === 'short').length;
  @State totalStardust: number = goalRepository.getGoals().reduce((sum: number, g: Goal) => sum + (g.stardust ?? 0), 0);
  @State alertCount: number = goalRepository.getAlerts().length;
  @State showDetail: boolean = false;
  @State selectedGoal: Goal = {} as Goal;
  @State showShortDetail: boolean = false;
  @State selectedShortGoal: Goal = {} as Goal;
  @State hangarExpanded: boolean = false;
  @StorageLink('theme')
  theme: string = 'liquid';
  @State statusBarH: number = 0; // 顶部状态栏高度(vp)，全屏沉浸下用于把顶部标题下移到状态栏正下方
  private goalUnsub: (() => void) | null = null; // 仓库订阅注销句柄（P2.4：新建目标即时刷新星图）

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

  // 重算数据（订阅仓库变更 / 本页变为可见时调用；@State goals 引用更新驱动 ForEach 重渲染）
  refreshCounts(): void {
    this.goals = goalRepository.getGoals();
    this.longCount = this.goals.filter((g: Goal) => g.type === 'long').length;
    this.shortCount = this.goals.filter((g: Goal) => g.type === 'short').length;
    this.totalStardust = this.goals.reduce((sum: number, g: Goal) => sum + (g.stardust ?? 0), 0);
    this.alertCount = goalRepository.getAlerts().length;
  }

  aboutToAppear(): void {
    this.refreshCounts();
    this.goalUnsub = goalRepository.subscribe((): void => {
      this.refreshCounts();
    });
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      const sysArea: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      this.statusBarH = px2vp(sysArea.topRect.height);
    }).catch(() => {});
  }

  aboutToDisappear(): void {
    if (this.goalUnsub !== null) {
      this.goalUnsub();
      this.goalUnsub = null;
    }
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
                Text(`星尘 ${this.totalStardust}`)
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
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: this.statusBarH })
          .alignItems(VerticalAlign.Center)

          // 我的星空：星系总览卡片（外层 Row 提供左右外间距，规避横向 margin 钳制）
          Row() {
            StarMap()
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          // 长期目标区
          this.sectionTitle('长期目标', this.longCount)
          Column({ space: uiTokens.listSpace }) {
            ForEach(this.goals.filter((g: Goal) => g.type === 'long'), (g: Goal) => {
              LongGoalCard({
                goal: g,
                onTap: () => this.openDetail(g)
              });
            }, (g: Goal) => g.id)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          // 短期冲刺区
          this.sectionTitle('短期冲刺', this.shortCount)
          Column({ space: uiTokens.listSpace }) {
            ForEach(this.goals.filter((g: Goal) => g.type === 'short'), (g: Goal) => {
              ShortGoalCard({
                goal: g,
                onTap: () => this.openShortDetail(g)
              });
            }, (g: Goal) => g.id)
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          // 候航区（可折叠，原停车场）
          Column() {
            Column({ space: uiTokens.listSpace }) {
              // 标题行：标题 + 展开/收起
              Row() {
                Text(`候航区 · ${goalRepository.getParkItems().length}`)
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
                  ForEach(goalRepository.getParkItems().slice(), (p: ParkItem) => {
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
        .width('100%')
        .padding({ bottom: 24 })
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Auto)
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)
    .onVisibleAreaChange([0, 1], (isVisible: boolean, _ratio: number): void => {
      // 切回星图 Tab 时强制重读仓库（隐藏期间发生的 createGoal 变更不会触发重 build，需此处兜底）
      if (isVisible) {
        this.refreshCounts();
      }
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

  build() {
    Column({ space: uiTokens.listSpace }) {
      Row() {
        Text(this.goal.title)
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor(themeTokens(this.theme).textPrimary)
          .layoutWeight(1)
        Row({ space: 4 }) {
          Text(`${this.goal.progress}%`)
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
          .width(`${this.goal.progress}%`)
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
  return `${shortStatusLabel(g)} · 行动清单 ${g.currentActions?.length ?? 0} 项`;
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
          .width(`${this.goal.progress}%`)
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


