// 通用圆角卡片容器：统一 padding + 背景 + 圆角，消灭各页面十余处手写重复。
// 用法（尾随闭包）：AppCard() { Column() { ... } }
import { themeTokens, uiTokens } from '../models';

@Component
export struct AppCard {
  @StorageLink('theme')
  theme: string = 'liquid';
  @BuilderParam content: () => void;
  @Prop radius: number = uiTokens.cardRadius;
  @Prop pad: number = 16;

  build() {
    Column() {
      this.content();
    }
    .width('100%')
    .padding(this.pad)
    .backgroundColor(themeTokens(this.theme).cardBg)
    .borderRadius(this.radius);
  }
}
