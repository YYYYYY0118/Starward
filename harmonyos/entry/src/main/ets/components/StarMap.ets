// 星图页"我的星空"星系总览卡片 + Canvas 绘制逻辑。
// 从 BoardPage.ets 抽出，消除其 God file（原 drawStarMap 内联 135 行绘制 + Canvas 上下文字段）。
// 组件自包含：经 @StorageLink('repoSnapshot') 读目标快照，不依赖外部传参，与页面解耦。
// 星空卡背景恒为深色（跨主题固定），故内部配色硬编码视为该组件专属视觉，不在主题令牌体系内。
//
// 立体星空（v2）：鸿蒙 Canvas 为 2D，无 WebGL，故用「伪 3D 透视」模拟立体感——
//   · 北极星锚定屏幕中心，位置永不随拖放改变；目标星盘也固定不动——拖放手势只平移宇宙背景（星云+星点），产生视差。
//   · 北极星渲染为罗盘式方向锚点（暖金立体钻 + 外圈刻度环 + 金色发光），与目标星蓝水晶明显区分，点明"方向来源"语义。
//   · 焦点 = 离北极星最近的节点星(静态放大+完整标题)，不随拖放移动；背景星点场环绕无缝滚动。
//   · 星盘保持倾斜透视 → 前方(z 大)的星更大更亮、后方更小更暗(景深)。
//   · 立体四角钻：每颗星由 4 个三角面(受光亮面/背光暗面) + 偏移暗色厚度底 + 中心高光构成。
//   · 背景宇宙感：深空径向底 + 加色混合的星云团(lighter) + 确定性散布星点场，重绘不乱跳。

import { Goal, Deviation } from '../models';
import { RepoSnapshot, EMPTY_REPO_SNAPSHOT } from '../data/GoalRepository';
import { themeTokens, uiTokens } from '../theme';
import { CanvasChart } from './CanvasChart';

// 星云团（加色混合叠加，营造宇宙弥漫感），位置/半径用相对画布比例，rgb 为团色
interface NebulaCloud {
  x: number;
  y: number;
  r: number;
  rgb: number[];
}

// 单颗节点星的屏幕投影结果
interface NodeProj {
  idx: number;
  sx: number;
  sy: number;
  sz: number;      // 深度（前正后负），用于排序与景深缩放
  scale: number;   // 景深缩放（前大后小）
  bright: number;  // 综合亮度（进度亮度 × 景深 × 偏离压暗）
  title: string;
  progress: number;
  deviating: boolean;
  isFocus: boolean;
}

// 确定性伪随机（同一 seed 永远返回相同值，避免重绘时星星位置乱跳闪烁）
function jitter(seed: number): number {
  const x = Math.sin(seed * 127.1) * 43758.5453;
  return x - Math.floor(x);
}

// 星盘倾斜系数（y 方向透视压缩），1=正视圆盘，越小越"侧躺"（星轨呈倾斜椭圆）
const DISK_TILT: number = 0.4;
// 星轨景深缩放范围：按星轨深度 sz(前正后负) 驱动 —— 屏幕前方(近侧, sz 大)的星更大更亮，
// 北极星后方(远侧, sz 小/负)的星更小更暗，中间 smoothstep 渐进（贴合"屏幕↔北极星"景深语义）
const SCALE_MIN: number = 0.5;  // 北极星后方(远侧)最小尺寸系数
const SCALE_MAX: number = 1.3;  // 屏幕前方(近侧)最大尺寸系数（焦点星再额外放大突出）
const ALPHA_MIN: number = 0.35; // 北极星后方最低亮度
const ALPHA_MAX: number = 1.0;  // 屏幕前方最高亮度
// 左右滑动切换灵敏度：手指横向滑动 1px 对应星轨旋转弧度
const ROT_PER_PX: number = 0.009;
// 星轨焦点位的屏幕角度（正上方，北极星正上方）
const FOCUS_ANGLE: number = -Math.PI / 2;
// 北极星在画布纵向的比例锚点（固定屏幕中心，星轨绕其旋转）
const POLARIS_CY_RATIO: number = 0.5;

@Component
export struct StarMap {
  // 我的星空 Canvas 上下文
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private context: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  @State starW: number = 360; // 星系画布宽度，由 CanvasChart onAreaChange 回写真实值
  private starH: number = 220; // 星空卡片画布高度，由根 Stack onAreaChange 动态回写真实值（铺满整卡）
  onCreate?: () => void; // 空状态 CTA 回调（由 BoardPage 传入，引导用户创建第一个目标）

  // —— 星体亮度渐进动画状态（避免进度变化时生硬跳变）——
  private displayProgress: number[] = []; // 各节点动画当前显示进度（按节点索引）
  private animTargets: number[] = [];      // 各节点动画目标进度
  private animRunning: boolean = false;    // 是否正在播放缓动动画
  private animTimer: number = 0;           // setInterval 句柄，用于 aboutToDisappear 取消

  // —— 星轨旋转切换状态（左右滑动旋转星轨，切换焦点目标）——
  private rotation: number = 0;        // 星轨当前旋转弧度（跟手临时值）
  private rotationTarget: number = 0;  // 吸附目标弧度，缓动收敛到此
  private rotationStart: number = 0;   // 手势起点 rotation，用于跟手计算

  // ⑨ 应用级快照：仓库独占写，本组件经 @StorageLink 单向读（I6）；@Watch 在快照变更时触发 Canvas 重绘
  @StorageLink('repoSnapshot') @Watch('onSnapshotChange')
  snapshot: RepoSnapshot = EMPTY_REPO_SNAPSHOT;
  @StorageLink('theme')
  theme: string = 'liquid';

  // 绘制星系：北极星固定屏幕中心 + 目标星环绕成倾斜星轨（rotation 旋转切换焦点）
  drawStarMap(): void {
    this.context.clearRect(0, 0, this.starW, this.starH);
    const w = this.starW;
    const h = this.starH;
    const ctx = this.context;
    const cx = w / 2;
    const cy = h * POLARIS_CY_RATIO; // 北极星纵向锚点（固定屏幕中心）
    // 北极星位置固定屏幕中心，星轨绕其旋转；背景/星轨均不随手势平移
    const pcx: number = cx;
    const pcy: number = cy;

    // 宇宙背景：深空底 + 星云团 + 星点场（固定，不随手势变化）
    this.drawNebula(ctx, w, h);

    const allGoals: ReadonlyArray<Goal> = this.snapshot.goals;
    const n = allGoals.length;

    // 北极星：罗盘式方向锚点（区别于环绕的目标星纯净水晶），含刻度环 + 指北标记 + 暖金立体钻
    this.drawPolaris(ctx, pcx, pcy, 12);

    if (n === 0) {
      return;
    }

    // 节点基础尺寸随目标数量自适应
    const baseR: number = n <= 3 ? 17 : (n <= 6 ? 13 : 10);
    const orbitR: number = Math.min(w, h) * 0.38; // 星轨半径（正圆轨道，投影后倾斜成椭圆）

    // 1) 计算每颗星沿星轨的屏幕投影 + 景深 + 亮度；几何判定焦点（离顶部焦点位最近者）
    const items: NodeProj[] = [];
    let focusIdx: number = 0;
    let minDelta: number = Number.POSITIVE_INFINITY; // 与顶部焦点位角度差最小者即焦点
    for (let i = 0; i < n; i++) {
      const g: Goal = allGoals[i];
      const baseAngle: number = FOCUS_ANGLE + (i / n) * 2 * Math.PI; // 偏移焦点角，使 i=0(rotation=0) 正好落在顶部焦点位(中间)
      const angle: number = baseAngle + this.rotation;          // 当前旋转后的角
      const sx: number = cx + orbitR * Math.cos(angle);
      const sz: number = orbitR * Math.sin(angle);             // 深度：正前(+y 屏幕下方)为正
      const sy: number = cy + sz * DISK_TILT;
      // 焦点判定：角度与顶部焦点位(FOCUS_ANGLE)的归一化差最小者
      let delta: number = (angle - FOCUS_ANGLE) % (2 * Math.PI);
      if (delta > Math.PI) { delta = delta - 2 * Math.PI; }
      if (delta < -Math.PI) { delta = delta + 2 * Math.PI; }
      delta = Math.abs(delta);
      if (delta < minDelta) {
        minDelta = delta;
        focusIdx = i;
      }

      // 星轨景深：sz 为深度坐标(前正后负，范围 [-orbitR,+orbitR])，归一化 depthT[0,1]
      // （0=北极星后方/远侧，1=屏幕前方/近侧），smoothstep 缓动让中段过渡自然；
      // 前方(屏幕侧)的星更大更亮，后方(北极星后)更小更暗，焦点星仍由下方 *1.25 额外突出。
      const depthT: number = (sz + orbitR) / (2 * orbitR); // [-orbitR,+orbitR] → [0,1]
      const easeD: number = depthT * depthT * (3 - 2 * depthT); // smoothstep
      const nodeScale: number = SCALE_MIN + (SCALE_MAX - SCALE_MIN) * easeD; // 前方大、后方小
      const depthAlpha: number = ALPHA_MIN + (ALPHA_MAX - ALPHA_MIN) * easeD; // 前方亮、后方暗

      const deviating: boolean = this.snapshot.deviations.some((d: Deviation): boolean => d.goalId === g.id);
      const shownProgress: number = (i < this.displayProgress.length) ? this.displayProgress[i] : g.progress;
      const p: number = shownProgress / 100;
      let bright: number = (0.22 + 0.78 * p) * depthAlpha;
      if (deviating) {
        bright = bright * 0.6;
      }
      bright = Math.max(0.12, bright);

      items.push({
        idx: i,
        sx: sx,
        sy: sy,
        sz: sz,
        scale: nodeScale,
        bright: bright,
        title: g.title,
        progress: shownProgress,
        deviating: deviating,
        isFocus: false
      });
    }
    if (items.length > 0) {
      items[focusIdx].isFocus = true;
    }

    // 2) 深度排序：后方(sz 小)先画、前方(sz 大)后画覆盖；焦点星恒置顶确保不被遮挡
    items.sort((a: NodeProj, b: NodeProj): number => {
      if (a.isFocus !== b.isFocus) {
        return a.isFocus ? 1 : -1;
      }
      return a.sz - b.sz;
    });

    // 2.5) 星轨：倾斜椭圆轨道线（虚线淡金），强化"环绕成星轨"的语义
    ctx.setLineDash([2, 6]);
    ctx.strokeStyle = 'rgba(232,212,158,0.18)';
    ctx.lineWidth = 0.8;
    ctx.beginPath();
    ctx.ellipse(cx, cy, orbitR, orbitR * DISK_TILT, 0, 0, 2 * Math.PI);
    ctx.stroke();
    ctx.setLineDash([]);

    // 3) 连线（虚线，从北极星到各节点，越靠后越淡）
    ctx.setLineDash([3, 5]);
    items.forEach((it: NodeProj) => {
      const la: number = 0.15 + 0.2 * it.bright;
      ctx.strokeStyle = `rgba(232,212,158,${la.toFixed(3)})`;
      ctx.lineWidth = 0.6;
      ctx.beginPath();
      ctx.moveTo(pcx, pcy);
      ctx.lineTo(it.sx, it.sy);
      ctx.stroke();
    });
    ctx.setLineDash([]);

    // 4) 绘制节点星（立体四角钻）
    const labelMax: number = 6;
    items.forEach((it: NodeProj) => {
      // 焦点星在邻近度最大尺寸基础上再放大突出，其余按距焦点远近缩放
      const baseScale: number = it.isFocus ? 1.25 : it.scale;
      const r: number = baseR * baseScale;
      const bb: number = it.isFocus ? Math.min(1, it.bright + 0.35) : it.bright; // 焦点星提亮
      const pp: number = it.progress / 100;
      this.drawNodePoint(ctx, it.sx, it.sy, r, bb, pp);

      if (it.deviating) {
        ctx.beginPath();
        ctx.arc(it.sx, it.sy, r + 3, 0, 2 * Math.PI);
        ctx.strokeStyle = 'rgba(255,107,107,0.9)';
        ctx.lineWidth = 1.5;
        ctx.stroke();
      }

      // 焦点星显示完整标题 + 进度，其余只显示截断短标题（景深弱化）
      const t: string = it.isFocus
        ? it.title
        : (it.title.length > labelMax ? it.title.slice(0, labelMax) + '…' : it.title);
      const titleFont: number = it.isFocus ? 13 : 9;
      ctx.fillStyle = it.deviating ? 'rgba(255,255,255,0.5)' : '#FFFFFF';
      ctx.font = `${titleFont}px sans-serif`;
      ctx.textAlign = 'center';
      ctx.fillText(t, it.sx, it.sy + r + 12);

      const shownPct: number = Math.round(it.progress);
      ctx.fillStyle = it.deviating ? 'rgba(232,212,158,0.55)' : '#E8D49E';
      const statusFont: number = it.isFocus ? 11 : 8;
      ctx.font = `${statusFont}px sans-serif`;
      const statusText: string = it.deviating ? `${shownPct}% · 停滞` : `${shownPct}%`;
      ctx.fillText(statusText, it.sx, it.sy + r + 12 + titleFont * 0.9);

    });
  }

  // 宇宙背景：深空径向底 + 加色星云团 + 确定性星点场（背景固定，不随手势变化）
  private drawNebula(ctx: CanvasRenderingContext2D, w: number, h: number): void {
    // 1) 深空径向底：中心略亮深蓝紫 → 边缘近黑，奠定宇宙底色（不随拖放移动，作为恒定基底）
    const bg: CanvasGradient = ctx.createRadialGradient(w / 2, h * 0.5, 8, w / 2, h * 0.5, Math.max(w, h) * 0.75);
    bg.addColorStop(0, '#20243A');
    bg.addColorStop(0.55, '#151827');
    bg.addColorStop(1, '#0C0E16');
    ctx.fillStyle = bg;
    ctx.fillRect(0, 0, w, h);

    // 2) 星云团：加色(lighter)混合叠加，随拖放平移（柔和大渐变移出边缘即融入深空）
    ctx.save();
    ctx.globalCompositeOperation = 'lighter';
    const clouds: NebulaCloud[] = [
      { x: 0.26, y: 0.34, r: 0.46, rgb: [120, 80, 200] }, // 紫
      { x: 0.74, y: 0.30, r: 0.40, rgb: [60, 110, 210] },  // 蓝
      { x: 0.60, y: 0.74, r: 0.44, rgb: [185, 80, 150] },  // 品红
      { x: 0.20, y: 0.76, r: 0.34, rgb: [50, 150, 150] }   // 青
    ];
    clouds.forEach((c: NebulaCloud): void => {
      const ccx: number = c.x * w;
      const ccy: number = c.y * h;
      const cr: number = c.r * Math.max(w, h);
      const g: CanvasGradient = ctx.createRadialGradient(ccx, ccy, 0, ccx, ccy, cr);
      const rr: number = c.rgb[0];
      const gg: number = c.rgb[1];
      const bb: number = c.rgb[2];
      g.addColorStop(0, `rgba(${rr},${gg},${bb},0.20)`);
      g.addColorStop(0.4, `rgba(${rr},${gg},${bb},0.10)`);
      g.addColorStop(1, `rgba(${rr},${gg},${bb},0)`);
      ctx.fillStyle = g;
      ctx.beginPath();
      ctx.arc(ccx, ccy, cr, 0, 2 * Math.PI);
      ctx.fill();
    });
    ctx.restore();

    // 3) 星点场：确定性散布（jitter 同 seed 同位置），营造深空层次（固定，不随手势移动）
    const starCount: number = 70;
    for (let i = 0; i < starCount; i++) {
      const sx: number = jitter(i * 1.7 + 3) * w;
      const sy: number = jitter(i * 2.3 + 11) * h;
      const sr: number = 0.4 + jitter(i * 3.1 + 5) * 1.1;
      const sa: number = 0.25 + jitter(i * 4.7 + 9) * 0.55;
      ctx.fillStyle = `rgba(255,255,255,${sa.toFixed(3)})`;
      ctx.beginPath();
      ctx.arc(sx, sy, sr, 0, 2 * Math.PI);
      ctx.fill();
    }
  }

  // 绘制 3D 浮雕水晶星（四角星，对齐用户参考样式）：4 外尖 z 凸起 + 4 内凹 z 凹下 + 中心 z=0 →
  // 透视投影(近大远小) → 逐三角面 3D 法线 Lambert 光照(flat shading) → 悬浮投影 + 棱线 + 镜面高光
  private drawNodeStar(ctx: CanvasRenderingContext2D, x: number, y: number, R: number, bright: number, baseColor: number[] = [150, 205, 255]): void {
    ctx.save();

    // —— 3D 几何参数 ——
    const INNER_RATIO: number = 0.34;    // 内凹/外尖比（参考图偏内凹较深，星芒更细长）
    const TIP_Z: number = R * 0.55;      // 外尖朝相机凸起高度
    const DIP_Z: number = R * 0.36;      // 内凹背向凹下深度
    const CAM_D: number = R * 4.0;       // 相机距离（越大透视越温和）
    const AMBIENT: number = 0.30;        // 环境光占比
    const L: number[] = this.vecNorm([-0.35, -0.45, 0.82]); // 光源：左上前方（画布 y 向下）

    // 1) 9 个 3D 顶点：0~7 边缘(偶数外尖 z=凸 / 奇数内凹 z=凹)、8 中心
    const vx: number[] = new Array(9);
    const vy: number[] = new Array(9);
    const vz: number[] = new Array(9);
    for (let i = 0; i < 8; i++) {
      const angle: number = -Math.PI / 2 + i * Math.PI / 4; // 首顶点朝上
      const rr: number = (i % 2 === 0) ? R : R * INNER_RATIO;
      vx[i] = rr * Math.cos(angle);
      vy[i] = rr * Math.sin(angle);
      vz[i] = (i % 2 === 0) ? TIP_Z : -DIP_Z;
    }
    vx[8] = 0; vy[8] = 0; vz[8] = 0;

    // 2) 透视投影到屏幕（f = D/(D-z)，z 大则放大外推=凸起感）
    const sx: number[] = new Array(9);
    const sy: number[] = new Array(9);
    for (let i = 0; i < 9; i++) {
      const f: number = CAM_D / (CAM_D - vz[i]);
      sx[i] = x + vx[i] * f;
      sy[i] = y + vy[i] * f;
    }

    // 3) 悬浮投影（星浮在星云之上：右下偏移的模糊暗椭圆阴影，先画被星盖住）
    ctx.save();
    ctx.translate(x + R * 0.22, y + R * 0.34);
    ctx.scale(1, 0.62);
    const shR: number = R * 1.2;
    const shG: CanvasGradient = ctx.createRadialGradient(0, 0, R * 0.1, 0, 0, shR);
    shG.addColorStop(0, `rgba(0,0,0,${(0.5 * bright).toFixed(3)})`);
    shG.addColorStop(1, 'rgba(0,0,0,0)');
    ctx.fillStyle = shG;
    ctx.beginPath();
    ctx.arc(0, 0, shR, 0, 2 * Math.PI);
    ctx.fill();
    ctx.restore();

    // 4) 逐三角面 flat shading（每外尖 2 三角：外尖→中心→内凹_before / 外尖→内凹_after→中心）
    const base: number[] = baseColor; // 水晶基色（目标星默认蓝；北极星传暖金以区分方向锚点）
    for (let i = 0; i < 4; i++) {
      const outer: number = i * 2;
      const before: number = (outer - 1 + 8) % 8;
      const after: number = (outer + 1) % 8;
      this.fillStarFace(ctx, vx, vy, vz, sx, sy, outer, 8, before, base, L, AMBIENT, R, bright);
      this.fillStarFace(ctx, vx, vy, vz, sx, sy, outer, after, 8, base, L, AMBIENT, R, bright);
    }

    // 5) 棱线（3D 投影后轮廓 + 外尖→中心内棱，白细线勾出立体切割）
    ctx.globalAlpha = Math.max(0.3, bright * 0.75);
    ctx.strokeStyle = 'rgba(255,255,255,1)';
    ctx.lineWidth = 0.9;
    ctx.lineJoin = 'miter';
    ctx.beginPath();
    ctx.moveTo(sx[0], sy[0]);
    for (let i = 1; i < 8; i++) {
      ctx.lineTo(sx[i], sy[i]);
    }
    ctx.closePath();
    ctx.stroke();
    for (let i = 0; i < 4; i++) {
      const o: number = i * 2;
      ctx.beginPath();
      ctx.moveTo(sx[o], sy[o]);
      ctx.lineTo(sx[8], sy[8]);
      ctx.stroke();
    }

    // 6) 外尖尖端小亮点 + 中心反光点（强化棱尖/中心的晶体闪光）
    ctx.globalAlpha = bright;
    ctx.fillStyle = 'rgba(255,255,255,1)';
    for (let i = 0; i < 4; i++) {
      const o: number = i * 2;
      ctx.beginPath();
      ctx.arc(sx[o], sy[o], Math.max(0.6, R * 0.08), 0, 2 * Math.PI);
      ctx.fill();
    }
    ctx.globalAlpha = Math.max(0.5, bright * 0.9);
    ctx.beginPath();
    ctx.arc(sx[8], sy[8], R * 0.13, 0, 2 * Math.PI);
    ctx.fill();

    ctx.restore();
  }

  // 目标星光点（替代原四角钻）：纯 2D 柔光晕 + 白热核心；进度越高越明亮、光晕越强、色相暗蓝→亮青白
  // 北极星仍用 drawNodeStar(暖金立体钻) 保留星星样式，本方法仅服务于环绕的目标光点。
  private drawNodePoint(ctx: CanvasRenderingContext2D, x: number, y: number, R: number, bright: number, p: number): void {
    ctx.save();
    // 基色随进度插值：低进度暗蓝 → 高进度亮青白（色相微移，不撞北极星金）
    const lowC: number[] = [80, 120, 190];
    const highC: number[] = [190, 245, 255];
    const cr: number = Math.round(lowC[0] + (highC[0] - lowC[0]) * p);
    const cg: number = Math.round(lowC[1] + (highC[1] - lowC[1]) * p);
    const cb: number = Math.round(lowC[2] + (highC[2] - lowC[2]) * p);
    const col: string = `${cr},${cg},${cb}`;

    // 1) 外层柔光晕：半径与浓度随进度增强（越明显），整体收紧避免与北极星光晕糊在一起
    const glowR: number = R * (1.4 + 1.0 * p);
    const glowA: number = (0.18 + 0.55 * p) * bright;
    const glow: CanvasGradient = ctx.createRadialGradient(x, y, R * 0.15, x, y, glowR);
    glow.addColorStop(0, `rgba(${col},${glowA.toFixed(3)})`);
    glow.addColorStop(0.4, `rgba(${col},${(glowA * 0.4).toFixed(3)})`);
    glow.addColorStop(1, `rgba(${col},0)`);
    ctx.fillStyle = glow;
    ctx.beginPath();
    ctx.arc(x, y, glowR, 0, 2 * Math.PI);
    ctx.fill();

    // 2) 核心光点：白热中心 + 基色外缘，半径随进度微增（整体收紧）
    const coreR: number = R * (0.36 + 0.20 * p);
    const core: CanvasGradient = ctx.createRadialGradient(x, y, 0, x, y, coreR);
    core.addColorStop(0, `rgba(255,255,255,${Math.min(1, bright * 1.15).toFixed(3)})`);
    core.addColorStop(0.55, `rgba(${col},${bright.toFixed(3)})`);
    core.addColorStop(1, `rgba(${col},${(bright * 0.45).toFixed(3)})`);
    ctx.fillStyle = core;
    ctx.beginPath();
    ctx.arc(x, y, coreR, 0, 2 * Math.PI);
    ctx.fill();

    ctx.restore();
  }

  // 北极星：罗盘式方向锚点（与目标星纯净蓝水晶明显区分）
  //   · 外圈罗盘刻度环（内/外双环 + 8 向刻度，金色细线）→ 营造"导航仪"语义
  //   · 顶部指北三角标记（指向"上=星轨焦点方向"）→ 明确北极星是方向来源
  //   · 中心暖金立体钻（drawNodeStar 传金色基色，与目标星蓝色水晶拉开色相）
  //   · 金色发光晕 + 标签「北极星 · 方向」
  private drawPolaris(ctx: CanvasRenderingContext2D, x: number, y: number, R: number): void {
    const GOLD: string = '232,212,158';

    // 1) 发光晕（比普通目标星更大更亮，强化"中心锚"地位）
    const glow: CanvasGradient = ctx.createRadialGradient(x, y, 2, x, y, R * 2.8);
    glow.addColorStop(0, `rgba(${GOLD},0.9)`);
    glow.addColorStop(0.5, `rgba(${GOLD},0.22)`);
    glow.addColorStop(1, `rgba(${GOLD},0)`);
    ctx.fillStyle = glow;
    ctx.beginPath();
    ctx.arc(x, y, R * 2.8, 0, 2 * Math.PI);
    ctx.fill();

    // 2) 罗盘刻度环（内/外双环 + 8 向刻度；四正位更亮，四隅位更暗）
    const innerR: number = R * 1.55;
    const outerR: number = R * 1.95;
    ctx.strokeStyle = `rgba(${GOLD},0.32)`;
    ctx.lineWidth = 0.8;
    ctx.beginPath();
    ctx.arc(x, y, innerR, 0, 2 * Math.PI);
    ctx.stroke();
    ctx.strokeStyle = `rgba(${GOLD},0.5)`;
    ctx.beginPath();
    ctx.arc(x, y, outerR, 0, 2 * Math.PI);
    ctx.stroke();
    for (let k = 0; k < 8; k++) {
      const a: number = -Math.PI / 2 + k * Math.PI / 4; // 首刻度朝上
      const c: number = Math.cos(a);
      const s: number = Math.sin(a);
      const isCardinal: boolean = (k % 2 === 0);
      ctx.strokeStyle = isCardinal ? `rgba(${GOLD},0.6)` : `rgba(${GOLD},0.28)`;
      ctx.lineWidth = isCardinal ? 1 : 0.7;
      ctx.beginPath();
      ctx.moveTo(x + c * innerR, y + s * innerR);
      ctx.lineTo(x + c * outerR, y + s * outerR);
      ctx.stroke();
    }

    // 3) 中心暖金立体钻（与目标星蓝水晶拉开色相；指北语义由上方罗盘刻度环的"四正位更亮"传达，
    //    不再单独画指北三角——焦点星恒定落星轨顶部，独立三角会被其水晶遮挡且显拥挤）
    this.drawNodeStar(ctx, x, y, R, 1, [232, 212, 158]);

    // 4) 标签「北极星」+ 方向副标（金色，明确"方向锚点"语义）
    ctx.fillStyle = '#E8D49E';
    ctx.font = '14px sans-serif';
    ctx.textAlign = 'center';
    ctx.fillText('北极星', x, y + R * 2.4);
    ctx.fillStyle = 'rgba(232,212,158,0.6)';
    ctx.font = '9px sans-serif';
    ctx.fillText('方向', x, y + R * 2.4 + 11);
  }

  // 画一个星体三角面：算 3D 法线 → Lambert 漫反射 → flat shading 填充；朝向光的面额外叠镜面高光
  private fillStarFace(
    ctx: CanvasRenderingContext2D,
    vx: number[], vy: number[], vz: number[],
    sx: number[], sy: number[],
    ia: number, ib: number, ic: number,
    base: number[], L: number[], ambient: number, R: number, bright: number
  ): void {
    const A: number[] = [vx[ia], vy[ia], vz[ia]];
    const B: number[] = [vx[ib], vy[ib], vz[ib]];
    const C: number[] = [vx[ic], vy[ic], vz[ic]];
    let n: number[] = this.vecNorm(this.vecCross(this.vecSub(B, A), this.vecSub(C, A)));
    if (n[2] < 0) {
      n = [-n[0], -n[1], -n[2]];
    }
    const diff: number = Math.max(0, this.vecDot(n, L));
    const intensity: number = ambient + (1 - ambient) * diff;
    const cr: number = Math.min(255, base[0] * intensity);
    const cg: number = Math.min(255, base[1] * intensity);
    const cb: number = Math.min(255, base[2] * intensity);
    ctx.fillStyle = `rgba(${cr.toFixed(0)},${cg.toFixed(0)},${cb.toFixed(0)},${bright.toFixed(3)})`;
    ctx.beginPath();
    ctx.moveTo(sx[ia], sy[ia]);
    ctx.lineTo(sx[ib], sy[ib]);
    ctx.lineTo(sx[ic], sy[ic]);
    ctx.closePath();
    ctx.fill();
    // 镜面高光：法线越朝向光，重心处越亮的小白光斑（晶体棱面反光）
    if (diff > 0.82) {
      const gx: number = (sx[ia] + sx[ib] + sx[ic]) / 3;
      const gy: number = (sy[ia] + sy[ib] + sy[ic]) / 3;
      const hr: number = R * 0.32;
      const hg: CanvasGradient = ctx.createRadialGradient(gx, gy, 0, gx, gy, hr);
      const ha: number = ((diff - 0.82) / 0.18) * bright;
      hg.addColorStop(0, `rgba(255,255,255,${ha.toFixed(3)})`);
      hg.addColorStop(1, 'rgba(255,255,255,0)');
      ctx.fillStyle = hg;
      ctx.beginPath();
      ctx.arc(gx, gy, hr, 0, 2 * Math.PI);
      ctx.fill();
    }
  }

  // —— 3D 向量小工具（返回 number[]，arkts 显式标注） ——
  private vecSub(a: number[], b: number[]): number[] {
    return [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
  }
  private vecCross(a: number[], b: number[]): number[] {
    return [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
  }
  private vecDot(a: number[], b: number[]): number {
    return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
  }
  private vecNorm(a: number[]): number[] {
    const l: number = Math.sqrt(this.vecDot(a, a));
    if (l < 1e-6) {
      return [0, 0, 0];
    }
    return [a[0] / l, a[1] / l, a[2] / l];
  }

  // ⑨ 快照变更时触发星体亮度渐进动画（首帧/数量变化直接对齐，进度更新时缓动过渡，消除生硬跳变）
  onSnapshotChange(): void {
    this.syncProgressAnimation();
  }

  // 同步动画目标并启动缓动：进度变化时显示进度平滑逼近真实进度
  private syncProgressAnimation(): void {
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
    const n: number = goals.length;
    if (n === 0) {
      this.displayProgress = [];
      this.animTargets = [];
      this.drawStarMap();
      return;
    }
    // 首次渲染或目标数量变化（增删）直接对齐，避免错位动画
    if (this.displayProgress.length !== n) {
      this.displayProgress = goals.map((g: Goal): number => g.progress);
      this.animTargets = goals.map((g: Goal): number => g.progress);
      this.rotation = 0;
      this.rotationTarget = 0;
      this.drawStarMap();
      return;
    }
    // 数量一致（进度/健康变化）：仅更新目标值，动画循环会自动向新目标收敛
    this.animTargets = goals.map((g: Goal): number => g.progress);
    this.startAnimLoop();
  }

  // 启动/续跑帧循环：用 setInterval 逐帧缓动（ArkTS 全局 timer，类型确定，规避 rAF 全局声明风险）
  private startAnimLoop(): void {
    if (this.animRunning) {
      return;
    }
    this.animRunning = true;
    // ~60fps：每帧把显示进度向目标收敛，done 时自动停表
    this.animTimer = setInterval((): void => {
      this.animStep();
    }, 16);
  }

  // 缓动帧：把显示进度向目标收敛，约 0.5s 内停表
  private animStep(): void {
    let done: boolean = true;
    // 进度缓动
    for (let i = 0; i < this.displayProgress.length; i++) {
      const target: number = (i < this.animTargets.length) ? this.animTargets[i] : this.displayProgress[i];
      const diff: number = target - this.displayProgress[i];
      if (Math.abs(diff) > 0.4) {
        this.displayProgress[i] = this.displayProgress[i] + diff * 0.15;
        done = false;
      } else {
        this.displayProgress[i] = target;
      }
    }
    // 星轨旋转吸附缓动（系数越小绕圈越慢；0.10 约 1.2s 走完一整圈）
    const rdiff: number = this.rotationTarget - this.rotation;
    if (Math.abs(rdiff) > 0.002) {
      this.rotation = this.rotation + rdiff * 0.06;
      done = false;
    } else {
      this.rotation = this.rotationTarget;
    }
    this.drawStarMap();
    if (done) {
      this.animRunning = false;
      clearInterval(this.animTimer);
    }
  }

  // 组件销毁时停掉进行中的动画定时器，避免访问已释放上下文或后台空转
  aboutToDisappear(): void {
    if (this.animRunning) {
      clearInterval(this.animTimer);
      this.animRunning = false;
    }
  }

  build() {
    // 根 Stack：底层宇宙画布铺满整张卡片，header/空状态浮于星云之上
    Stack({ alignContent: Alignment.TopStart }) {
      // 底层画布（始终铺满）
      CanvasChart({
        context: this.context,
        chartHeight: this.starH,
        chartWidth: $starW,
        onDraw: (): void => this.drawStarMap()
      })
        .width('100%')
        .height(this.starH)

      if (this.snapshot.goals.length === 0) {
        // 空状态浮层：小星形 + 提示文案 + CTA（背景仍有星云）
        Column() {
          Polygon()
            .width(15).height(15)
            .points([[7.5,0],[8.7,6.3],[15,7.5],[8.7,8.7],[7.5,15],[6.3,8.7],[0,7.5],[6.3,6.3]])
            .fill('#E8D49E').opacity(0.4)
          Text('还没有星轨。创建第一个长期目标后，这里会长出你的北极星和它的卫星')
            .fontSize(12).fontColor('#E8D49E').opacity(0.75)
            .constraintSize({ maxWidth: 220 }).lineHeight(19.2)
            .textAlign(TextAlign.Center)
          Button('创建第一个目标')
            .fontSize(12.5).fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).ctaText)
            .linearGradient({ angle: 180, colors: themeTokens(this.theme).ctaGrad })
            .borderRadius(uiTokens.pillRadius)
            .padding({ left: 20, right: 20, top: 9, bottom: 9 })
            .margin({ top: 4 })
            .onClick(() => { if (this.onCreate) { this.onCreate(); } })
        }
        .width('100%')
        .height(this.starH)
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      } else {
        // header 浮层（在星云之上）
        Row() {
          Text('我的星空')
            .fontSize(10)
            .fontColor('#E8D49E')
          Text(`${this.snapshot.longCount} 长期 · ${this.snapshot.shortCount} 冲刺`)
            .fontSize(8)
            .fontColor('#E8D49E')
        }
        .width('100%')
        .padding({ left: 16, top: 12, right: 16 })
        .justifyContent(FlexAlign.SpaceBetween)
      }
    }
    .width('100%')
    .height(this.starH)
    .backgroundColor('#1B1F2B')
    .borderRadius(24)
    .clip(true)
    .gesture(
      PanGesture({ direction: PanDirection.Horizontal })
        .onActionStart((): void => {
          this.rotationStart = this.rotation;
        })
        .onActionUpdate((e: GestureEvent): void => {
          // 跟手：左滑(offsetX<0) → rotation 增 → 星轨顺时针旋转（星星向左绕圈）；右滑则反向。
          this.rotation = this.rotationStart - e.offsetX * ROT_PER_PX;
          this.drawStarMap();
        })
        .onActionEnd((): void => {
          const cnt: number = this.snapshot.goals.length;
          if (cnt === 0) {
            return;
          }
      if (cnt === 1) {
        // 单星：拖动多少转多少，松手即停在当前角度（不再默认绕一整圈回中间）
        this.rotationTarget = this.rotation;
        this.startAnimLoop();
        return;
      }
          // 多星：松手吸附到最近一格（2π/n），缓动把相邻目标转到星轨顶部焦点位
          const step: number = 2 * Math.PI / cnt;
          const k: number = Math.round(this.rotation / step);
          this.rotationTarget = k * step;
          this.startAnimLoop();
        })
    )
    .onAreaChange((_area: SizeOptions, newArea: SizeOptions): void => {
      const nextH: number = newArea.height as number;
      if (nextH > 0 && Math.abs(nextH - this.starH) > 1) {
        this.starH = nextH;
      }
    })
  }
}
