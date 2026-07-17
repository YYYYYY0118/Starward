// 玻璃材质卡片封装（即 ADR ⑪ 的 GlassCard）：统一圆角 + 渐变玻璃底 + 主题适配边框，
// 消灭各页面十余处手写重复。
// ⚠️ DevEco Previewer 不渲染玻璃材质（渐变/模糊），必须在模拟器或真机 Run 验证视觉效果。
// 用法（尾随闭包）：AppCard() { Column() { ... } }
import { themeTokens, uiTokens } from '../theme';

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
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(this.radius)
    .border({
      width: this.theme === 'liquid' ? 1 : 0,
      color: this.theme === 'liquid' ? 'rgba(255,255,255,0.55)' : '#00000000'
    });
  }
}
