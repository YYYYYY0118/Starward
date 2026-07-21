// 通用列表入口行：标题 + 可选副标题(下方) + 可选右侧文本 + 可选箭头，统一三页面"标题 + ›"手写重复。
// 用法：EntryRow({ title: '关于北极星', onClickRow: () => {...} })
//       EntryRow({ title: '星徽册', rightText: '3 枚', onClickRow: () => {...} })
import { themeTokens } from '../theme';

@Component
export struct EntryRow {
  @StorageLink('theme')
  theme: string = 'liquid';
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop rightText: string = '';
  @Prop showArrow: boolean = true;
  @Prop titleColor: string = '';
  onClickRow?: () => void;

  build() {
    Row({ space: 8 }) {
      Column({ space: 2 }) {
        Text(this.title)
          .fontSize(15)
          .fontColor(this.titleColor !== '' ? this.titleColor : themeTokens(this.theme).textPrimary)
        if (this.subtitle !== '') {
          Text(this.subtitle)
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.rightText !== '') {
        Text(this.rightText)
          .fontSize(14)
          .fontColor(themeTokens(this.theme).textTertiary)
      }
      if (this.showArrow) {
        Text('›')
          .fontSize(16)
          .fontColor(themeTokens(this.theme).textTertiary)
      }
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 12, bottom: 12 })
    .onClick(() => {
      this.onClickRow?.();
    })
  }
}
