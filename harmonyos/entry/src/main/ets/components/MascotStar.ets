// 品牌吉祥物：金色星星（设计稿「入口」屏的 Mascot）。
// 配色固定为品牌金色，不随主题变化；整体浮动动画对应设计稿 gk-float(translateY -7px / 3.8s ease-in-out infinite)。
// Canvas 绘制写法参照 components/StarMap.ets（已验证的 ArkTS Canvas 类型安全用法）。
//
// v2：加 size / floatPx 参数，让该组件可在多种上下文复用：
//   - 登录入口页：默认 72 + 浮动 7px
//   - 日检视卡片：56 + 浮动 0（避免与卡片内上下元素挤撞）
// 几何仍以 viewBox=120 描述，draw 内部按 size 缩放，@Prop 改变时 Canvas 重建
@Component
export struct MascotStar {
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  @Prop starSize: number = 72;    // 渲染边长(vp)；按 viewBox=120 等比缩放
  @Prop floatPx: number = 7;  // 上下浮动幅度(vp)；0 = 关闭浮动（日检视卡片等紧贴上下文使用）
  @State floatY: number = 0;  // 浮动位移：animateTo 驱动，对应 gk-float 的 -7px

  build(): void {
    Column() {
      Canvas(this.ctx)
        .width(this.starSize)
        .height(this.starSize)
        .onReady(() => {
          this.draw();
        })
    }
    .translate({ y: this.floatY })
    .onAppear(() => {
      // floatPx=0 时关闭浮动（日检视卡等上下文需要稳定居中、避免与上下元素挤撞）
      if (this.floatPx === 0) {
        return;
      }
      // 缓慢上下浮动（translateY 0 → -floatPx，3s ease-in-out 无限往返）。
      // 必须放在 onAppear（组件已挂载到显示树）启动，aboutToAppear 时首帧未提交会导致动画不触发。
      animateTo({ duration: 3000, iterations: -1, curve: Curve.EaseInOut, playMode: PlayMode.Alternate }, () => {
        this.floatY = -this.floatPx;
      });
    })
  }

  private draw(): void {
    const c: CanvasRenderingContext2D = this.ctx;
    const s: number = this.starSize;
    c.clearRect(0, 0, s, s);
    c.save();
    c.scale(s / 120, s / 120); // viewBox 120 → size（按 size 等比缩放，几何描述保持不变）
    // 星星多边形（10 角，设计稿 polygon points）
    c.beginPath();
    c.moveTo(60, 12);
    c.lineTo(78.8, 34.1);
    c.lineTo(105.6, 45.2);
    c.lineTo(90.4, 69.9);
    c.lineTo(88.2, 98.8);
    c.lineTo(60, 92);
    c.lineTo(31.8, 98.8);
    c.lineTo(29.6, 69.9);
    c.lineTo(14.3, 45.2);
    c.lineTo(41.2, 34.1);
    c.closePath();
    const grad = c.createLinearGradient(18, 9.6, 102, 114); // 15%,8% → 85%,95% of 120
    grad.addColorStop(0, '#ffefc4');
    grad.addColorStop(0.5, '#ecbf50');
    grad.addColorStop(1, '#b57e14');
    c.fillStyle = grad;
    c.fill();
    c.lineWidth = 4.5;
    c.strokeStyle = '#4a340c';
    c.stroke();
    // 左上高光
    c.save();
    c.translate(46, 34);
    c.rotate(-25 * Math.PI / 180);
    c.beginPath();
    c.ellipse(0, 0, 14, 8, 0, 0, Math.PI * 2);
    c.fillStyle = 'rgba(255,255,255,0.55)';
    c.fill();
    c.restore();
    // 眼睛
    c.fillStyle = '#2a1d08';
    c.beginPath();
    c.arc(46, 61, 9.5, 0, Math.PI * 2);
    c.fill();
    c.beginPath();
    c.arc(74, 61, 9.5, 0, Math.PI * 2);
    c.fill();
    // 眼睛高光
    c.fillStyle = '#ffffff';
    c.beginPath();
    c.arc(43, 57, 3.8, 0, Math.PI * 2);
    c.fill();
    c.beginPath();
    c.arc(71, 57, 3.8, 0, Math.PI * 2);
    c.fill();
    // 腮红
    c.fillStyle = 'rgba(216,90,60,0.35)';
    c.beginPath();
    c.ellipse(35, 70, 5, 3, 0, 0, Math.PI * 2);
    c.fill();
    c.beginPath();
    c.ellipse(85, 70, 5, 3, 0, 0, Math.PI * 2);
    c.fill();
    // 嘴
    c.strokeStyle = '#2a1d08';
    c.lineWidth = 3.2;
    c.beginPath();
    c.moveTo(49, 77);
    c.quadraticCurveTo(60, 86, 71, 77);
    c.stroke();
    c.restore();
  }
}
