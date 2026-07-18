// Canvas 图表宿主封装（ADR ⑩）：统一 onReady / onAreaChange / onVisibleAreaChange 三类重绘触发，
// 子组件只关心 draw() 纯绘制逻辑，避免每个图表都重复写 canvas 生命周期 plumbing。
// 用法：CanvasChart({ context:this.context, chartHeight:this.chartH, chartWidth:$w, onDraw:()=>this.drawChart() })
// ⚠️ ArkUI Canvas 不会随 build 自动重绘；数据变化后仍需外部显式调用 requestRedraw 或 onDraw。
// ⚠️ 成员变量不可命名为 height/width——与 CustomComponent 内置通用属性方法签名冲突（10505001）。

@Component
export struct CanvasChart {
  context: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));
  @Prop chartHeight: number = 140;
  @Link chartWidth: number;
  onDraw: () => void = (): void => {};

  private ready: boolean = false;

  requestRedraw(): void {
    if (this.ready) {
      this.onDraw();
    }
  }

  build() {
    Canvas(this.context)
      .width('100%')
      .height(this.chartHeight)
      .backgroundColor('transparent')
      .onReady((): void => {
        this.ready = true;
        this.requestRedraw();
      })
      .onAreaChange((_: SizeOptions, newArea: SizeOptions): void => {
        const nextW = newArea.width as number;
        if (nextW > 0) {
          this.chartWidth = nextW;
          this.requestRedraw();
        }
      })
      .onVisibleAreaChange([0, 1], (isVisible: boolean, _ratio: number): void => {
        if (isVisible) {
          this.requestRedraw();
        }
      })
  }
}
