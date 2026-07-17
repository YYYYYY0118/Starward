// 星图页"我的星空"星系总览卡片 + Canvas 绘制逻辑。
// 从 BoardPage.ets 抽出，消除其 God file（原 drawStarMap 内联 135 行绘制 + Canvas 上下文字段）。
// 组件自包含：直接从 goalRepository 读目标并自算长期/冲刺计数，不依赖外部传参，与页面解耦。
// 星空卡背景恒为深色（跨主题固定），故内部配色硬编码视为该组件专属视觉，不在主题令牌体系内。

import { Goal } from '../models';
import { goalRepository } from '../data/GoalRepository';
import { healthColor } from '../utils/goalLogic';
import { uiTokens } from '../theme';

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

@Component
export struct StarMap {
  // 我的星空 Canvas 上下文
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  @State starW: number = 360; // 星系画布宽度，onAreaChange 更新为真实值
  private starH: number = 140;

  // 长期 / 短期计数（自算，与页面解耦）；@State 驱动标题与画布随仓库变化刷新
  @State longCount: number = goalRepository.getGoals().filter((g: Goal) => g.type === 'long').length;
  @State shortCount: number = goalRepository.getGoals().filter((g: Goal) => g.type === 'short').length;
  private starUnsub: (() => void) | null = null; // 仓库订阅注销句柄（数据变化即时重绘星系）

  // 绘制星系：北极星 + 连线 + 所有计划节点
  drawStarMap(): void {
    this.context.clearRect(0, 0, this.starW, this.starH); // 每次重绘先清屏，避免 onReady/onAreaChange 两次绘制叠加
    const w = this.starW;
    const h = this.starH;
    const ctx = this.context;
    const cx = w / 2;
    const cy = h * 0.20;
    // 节点尺寸 ringR 改为随目标数量自适应，于下方 n 计算后定义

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
    const allGoals = goalRepository.getGoals();
    const n = allGoals.length;
    // 节点尺寸/字号随目标数量自适应：目标越多，星星越小、标题越短，避免半圆重叠压字
    const titleFont: number = n <= 2 ? 24 : (n <= 4 ? 13 : 10);
    const statusFont: number = n <= 2 ? 12 : (n <= 4 ? 10 : 8);
    const ringR: number = n <= 2 ? 18 : (n <= 4 ? 13 : 10);
    const labelMax: number = n <= 2 ? 99 : (n <= 4 ? 8 : 5);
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
      ctx.lineWidth = Math.max(1, ringR * 0.18);
      ctx.stroke();

      // 节点进度弧
      const progressAngle = -Math.PI / 2 + (2 * Math.PI * (g.progress / 100));
      ctx.beginPath();
      ctx.arc(nx, ny, ringR, -Math.PI / 2, progressAngle);
      ctx.strokeStyle = color;
      ctx.lineWidth = Math.max(2, ringR * 0.3);
      ctx.stroke();

      // 节点中心点
      ctx.beginPath();
      ctx.arc(nx, ny, ringR * 0.25, 0, 2 * Math.PI);
      ctx.fillStyle = color;
      ctx.fill();

      // 目标名（目标多时截断，避免半圆内文字互相压叠）
      const t: string = g.title.length > labelMax ? g.title.slice(0, labelMax) + '…' : g.title;
      ctx.fillStyle = '#FFFFFF';
      ctx.font = `${titleFont}px sans-serif`;
      ctx.textAlign = 'center';
      ctx.fillText(t, nx, ny + ringR + 10);

      // 进度 + 状态
      ctx.fillStyle = '#E8D49E';
      ctx.font = `${statusFont}px sans-serif`;
      const statusText: string = g.health === 'red' ? `${g.progress}% · 停滞` : `${g.progress}%`;
      ctx.fillText(statusText, nx, ny + ringR + 10 + titleFont * 0.8);
    });
  }

  // 仓库数据变更或本组件变为可见时调用：重算计数并立即重绘星系画布
  private refresh(): void {
    this.longCount = goalRepository.getGoals().filter((g: Goal) => g.type === 'long').length;
    this.shortCount = goalRepository.getGoals().filter((g: Goal) => g.type === 'short').length;
    this.drawStarMap();
  }

  aboutToAppear(): void {
    this.starUnsub = goalRepository.subscribe((): void => {
      this.refresh();
    });
  }

  aboutToDisappear(): void {
    if (this.starUnsub !== null) {
      this.starUnsub();
      this.starUnsub = null;
    }
  }

  build() {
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
    .onVisibleAreaChange([0, 1], (isVisible: boolean, _ratio: number): void => {
      if (isVisible) {
        this.refresh();
      }
    })
  }
}
