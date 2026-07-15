// 星图页（F6 目标看板 · v2 重构为「星图」，对齐 iOS-v2 设计图）
// 长期目标：精简面板 + 点击展开底部详情 Sheet（北极星指标 + 里程碑 + 当前行动 + AI 评估）
// 短期冲刺：行动清单 + 截止 D-day
// 候航区：原停车场（暂存想法，周检视回收）
import {
  Goal,
  ParkItem,
  Milestone,
  MilestoneStatus,
  Health,
  themeTokens,
  uiTokens
} from '../models';
import { goalRepository } from '../data/GoalRepository';
import { BottomSheet } from '../components/BottomSheet';
import { LongGoalDetailSheet } from '../sheets/LongGoalDetailSheet';
import { ShortGoalDetailSheet } from '../sheets/ShortGoalDetailSheet';
import { healthColor, formatDueDays, PREVIEW_GOAL_COUNT, ACCENT_WARN } from '../utils/goalLogic';

// 星系装饰小星（显式类型，规避 arkts-no-untyped-obj-literals / arkts-no-noninferrable-arr-literals）
interface DecorStar {
  x: number;
  y: number;
  r: number;
}

// 确定性伪随机（同一 seed 永远返回相同值，避免 onReady/onAreaChange 两次重绘时星星位置乱跳闪烁）
function jitter(seed: number): number {
  const x = Math.sin(seed * 127.1) * 43758.5453;
  return x - Math.floor(x);
}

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

  // 我的星空 Canvas 上下文
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  @State starW: number = 360; // 星系画布宽度，onAreaChange 更新为真实值
  private starH: number = 140;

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

  // 我的星空：星系总览卡片
  @Builder
  starMapCard() {
    Column({ space: uiTokens.listSpace }) {
      Row() {
        Text('我的星空')
          .fontSize(10)
          .fontColor('#E8D49E')
        Text(`${this.longCount} 长期 · ${this.shortCount} 冲刺`)
          .fontSize(8)
          .fontColor('#E8D49E')
      }
      .width('100%')
      .justifyContent(FlexAlign.SpaceBetween)

      Stack() {
        Canvas(this.context)
          .width('100%')
          .height(this.starH)
          .backgroundColor('transparent')
          .onReady(() => {
            this.drawStarMap();
          })
          .onAreaChange((_: SizeOptions, newArea: SizeOptions) => {
            const w = newArea.width as number;
            if (w > 0) {
              this.starW = w;
              this.drawStarMap();
            }
          })
      }
      .width('100%')
      .height(this.starH)
    }
    .width('100%')
    .padding(16)
    .backgroundColor('#1B1F2B')
    .borderRadius(24)
  }

  // 绘制星系：北极星 + 连线 + 所有计划节点
  drawStarMap(): void {
    this.context.clearRect(0, 0, this.starW, this.starH); // 每次重绘先清屏，避免 onReady/onAreaChange 两次绘制叠加
    const w = this.starW;
    const h = this.starH;
    const ctx = this.context;
    const cx = w / 2;
    const cy = h * 0.20;
    const nodeR = 22;
    const ringR = 18;

    // 装饰小星
    ctx.fillStyle = 'rgba(255,255,255,0.35)';
    const decorStars: DecorStar[] = [
      { x: w * 0.12, y: h * 0.18, r: 1.2 },
      { x: w * 0.88, y: h * 0.22, r: 1.5 },
      { x: w * 0.75, y: h * 0.12, r: 1 },
      { x: w * 0.18, y: h * 0.62, r: 1 },
      { x: w * 0.92, y: h * 0.72, r: 1.3 },
      { x: w * 0.06, y: h * 0.85, r: 1 }
    ];
    decorStars.forEach((s: DecorStar) => {
      ctx.beginPath();
      ctx.arc(s.x, s.y, s.r, 0, 2 * Math.PI);
      ctx.fill();
    });

    // 节点布局：仅展示两个计划，分布在北极星下方的半圆（左右+下边），带确定性随机抖动避免重绘乱跳
    // canvas 的 y 轴向下，极角 φ∈[0,π] 时 sin(φ)>0 即落在北极星正下方，cos(φ) 决定左右
    const allGoals = goalRepository.getGoals().slice(0, PREVIEW_GOAL_COUNT);
    const n = allGoals.length;
    const baseOrbitR = Math.min(w, h) * 0.46;
    const angleArr: number[] = [];
    const radiusArr: number[] = [];
    for (let i = 0; i < n; i++) {
      const basePhi = (i + 0.5) * Math.PI / n; // n=2 时：右下(0.25π)、左下(0.75π)
      const j = (jitter(i + 3) - 0.5) * 0.6; // ±0.3 rad 随机抖动
      angleArr.push(basePhi + j);
      radiusArr.push(baseOrbitR * (0.82 + jitter(i + 9) * 0.2));
    }

    // 连线（虚线）从北极星到各节点
    ctx.setLineDash([4, 4]);
    ctx.strokeStyle = 'rgba(232,212,158,0.35)';
    ctx.lineWidth = 1;
    allGoals.forEach((g: Goal, i: number) => {
      const phi = angleArr[i];
      const rr = radiusArr[i];
      const nx = cx + rr * Math.cos(phi);
      const ny = cy + rr * Math.sin(phi);
      ctx.beginPath();
      ctx.moveTo(cx, cy);
      ctx.lineTo(nx, ny);
      ctx.stroke();
    });
    ctx.setLineDash([]);

    // 北极星发光
    const glow = ctx.createRadialGradient(cx, cy, 2, cx, cy, 22);
    glow.addColorStop(0, 'rgba(232,212,158,0.9)');
    glow.addColorStop(0.5, 'rgba(232,212,158,0.25)');
    glow.addColorStop(1, 'rgba(232,212,158,0)');
    ctx.fillStyle = glow;
    ctx.beginPath();
    ctx.arc(cx, cy, 22, 0, 2 * Math.PI);
    ctx.fill();

    // 北极星本体（四角星）
    ctx.fillStyle = '#E8D49E';
    ctx.shadowBlur = 16;
    ctx.shadowColor = 'rgba(232,212,158,0.8)';
    ctx.beginPath();
    for (let i = 0; i < 8; i++) {
      const angleDeg = i * 45;
      const outer = i % 2 === 0;
      const r = outer ? 11 : 4;
      const rad = (90 - angleDeg) * Math.PI / 180;
      const sx = cx + r * Math.cos(rad);
      const sy = cy + r * Math.sin(rad);
      if (i === 0) {
        ctx.moveTo(sx, sy);
      } else {
        ctx.lineTo(sx, sy);
      }
    }
    ctx.closePath();
    ctx.fill();
    ctx.shadowBlur = 0;

    // 北极星标签
    ctx.fillStyle = '#E8D49E';
    ctx.font = '24px sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText('北极星', cx, cy + 34);

    // 各计划节点
    allGoals.forEach((g: Goal, i: number) => {
      const phi = angleArr[i];
      const rr = radiusArr[i];
      const nx = cx + rr * Math.cos(phi);
      const ny = cy + rr * Math.sin(phi);
      const color = healthColor(g.health);

      // 节点圆环背景
      ctx.beginPath();
      ctx.arc(nx, ny, ringR, 0, 2 * Math.PI);
      ctx.strokeStyle = 'rgba(255,255,255,0.12)';
      ctx.lineWidth = 3;
      ctx.stroke();

      // 节点进度弧
      const progressAngle = -Math.PI / 2 + (2 * Math.PI * (g.progress / 100));
      ctx.beginPath();
      ctx.arc(nx, ny, ringR, -Math.PI / 2, progressAngle);
      ctx.strokeStyle = color;
      ctx.lineWidth = 4;
      ctx.stroke();

      // 节点中心点
      ctx.beginPath();
      ctx.arc(nx, ny, 4, 0, 2 * Math.PI);
      ctx.fillStyle = color;
      ctx.fill();

      // 目标名
      ctx.fillStyle = '#FFFFFF';
      ctx.font = '24px sans-serif';
      ctx.textAlign = 'center';
      ctx.fillText(g.title, nx, ny + nodeR + 10);

      // 进度 + 状态
      ctx.fillStyle = '#E8D49E';
      ctx.font = '12px sans-serif';
      const statusText = g.health === 'red' ? `${g.progress}% · 停滞` : `${g.progress}%`;
      ctx.fillText(statusText, nx, ny + nodeR + 18);
    });
  }

  openDetail(g: Goal): void {
    this.selectedGoal = g;
    this.showDetail = true;
  }

  openShortDetail(g: Goal): void {
    this.selectedShortGoal = g;
    this.showShortDetail = true;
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
          .padding({ left: 16, right: 16, top: 18 })
          .alignItems(VerticalAlign.Center)

          // 我的星空：星系总览卡片（外层 Row 提供左右外间距，规避横向 margin 钳制）
          Row() {
            this.starMapCard()
          }
          .width('100%')
          .padding({ left: 16, right: 16 })

          // 长期目标区
          this.sectionTitle('长期目标', this.longCount)
          Column({ space: uiTokens.listSpace }) {
            ForEach(goalRepository.getGoals().filter((g: Goal) => g.type === 'long'), (g: Goal) => {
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
            ForEach(goalRepository.getGoals().filter((g: Goal) => g.type === 'short'), (g: Goal) => {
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
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)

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


