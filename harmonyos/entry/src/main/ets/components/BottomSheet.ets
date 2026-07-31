// 通用底部详情 Sheet：蒙层 + 显隐 + 淡入淡出过渡。
// 内容组件自身负责高度（如 70%）、顶部圆角与上滑（translate）过渡，本组件只管遮罩与开关。
// 用法：BottomSheet({ show: $showDetail }) { SomeSheet({ ..., show: $showDetail }) }
import { themeTokens } from '../theme';

@Component
export struct BottomSheet {
  @StorageLink('theme')
  theme: string = 'liquid';
  @Link show: boolean;
  @BuilderParam content: () => void;

  build() {
    if (this.show) {
      // 遮罩 + 内容分离：遮罩独立监听点击关闭；内容区放在 Stack 底部并设 hitTestBehavior(Block)
      // 隔离事件，确保 Sheet 内部的滚动/点击不再冒泡到遮罩触发关闭（否则点一下内容就关 Sheet）
      Stack() {
        // 遮罩层（点击关闭）
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor('rgba(0,0,0,0.4)')
          .onClick(() => {
            this.show = false;
          })
        // 内容区（底部对齐，70% 高）；不设 hitTestBehavior：否则会吞掉 Sheet 内部 Scroll/onClick
        Column() {
          this.content();
        }
        .width('100%')
        .height('70%')
      }
      .width('100%')
      .height('100%')
      .alignContent(Alignment.Bottom)
      .transition(TransitionEffect.opacity(0).animation({ duration: 300, curve: Curve.EaseOut }))
    }
  }
}
