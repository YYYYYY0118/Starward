// 通用底部详情 Sheet：蒙层 + 显隐 + 淡入淡出过渡。
// 内容组件自身负责高度（如 70%）、顶部圆角与上滑（translate）过渡，本组件只管遮罩与开关。
// 用法：BottomSheet({ show: $showDetail }) { SomeSheet({ ..., show: $showDetail }) }
import { themeTokens } from '../models';

@Component
export struct BottomSheet {
  @StorageLink('theme')
  theme: string = 'liquid';
  @Link show: boolean;
  @BuilderParam content: () => void;

  build() {
    if (this.show) {
      Column() {
        this.content();
      }
      .width('100%')
      .height('100%')
      .backgroundColor('rgba(0,0,0,0.4)')
      .alignItems(HorizontalAlign.Center)
      .justifyContent(FlexAlign.End)
      .onClick(() => {
        this.show = false;
      })
      .transition(TransitionEffect.opacity(0).animation({ duration: 300, curve: Curve.EaseOut }))
    }
  }
}
