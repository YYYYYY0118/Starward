// 入口 / 登录引导页（设计稿「入口」屏）：全屏覆盖层，居中展示品牌吉祥物 + 标题 + 副标题 + 登录入口。
// 配色全部走 themeTokens / uiTokens，跟随四主题切换，零硬编码。
// 三种登录方式分别回调：华为账号登录(onHuaweiLogin，标准登录) / 手机号验证码(onPhoneSendCode + onPhoneLogin) / 游客(onEnter)。
// 真实联调依赖后端 F11 账号体系：华为需 AGC 应用凭证，手机号需短信服务商（未配置走 dev mock）。
import { MascotStar } from '../components/MascotStar';
import { themeTokens, uiTokens } from '../theme';

@Component
export struct OnboardingPage {
  onEnter: () => void = () => {};
  onHuaweiLogin: () => Promise<void> = (): Promise<void> => Promise.resolve();
  onPhoneSendCode: (phone: string) => Promise<void> = (): Promise<void> => Promise.resolve();
  onPhoneLogin: (phone: string, code: string) => Promise<void> = (): Promise<void> => Promise.resolve();
  @Prop theme: string = 'warm';

  @State showPhoneForm: boolean = false;
  @State phone: string = '';
  @State code: string = '';
  @State sending: boolean = false;
  @State logging: boolean = false;
  @State formError: string = '';

  // 发送验证码：先做本地手机号格式校验，再交给上层（Index 调后端 /api/auth/phone-send-code）。
  private async sendCode(): Promise<void> {
    if (this.phone.length !== 11) {
      this.formError = '请输入正确的手机号';
      return;
    }
    this.sending = true;
    this.formError = '';
    try {
      await this.onPhoneSendCode(this.phone);
    } catch {
      this.formError = '验证码发送失败，请重试';
    }
    this.sending = false;
  }

  // 验证码登录：交给上层（Index 调后端 /api/auth/phone-login），成功后由 Index 隐藏入口页。
  private async doPhoneLogin(): Promise<void> {
    if (this.code.length < 4) {
      this.formError = '请输入验证码';
      return;
    }
    this.logging = true;
    this.formError = '';
    try {
      await this.onPhoneLogin(this.phone, this.code);
    } catch {
      this.formError = '验证码错误或已过期';
    }
    this.logging = false;
  }

  build(): void {
    Column() {
      MascotStar()
        .margin({ top: 4 })

      Text('北极星')
        .fontSize(24)
        .fontWeight(FontWeight.Bold)
        .fontColor(themeTokens(this.theme).textPrimary)
        .letterSpacing(0.5)
        .margin({ top: 20 })

      Text('AI 原生的目标守护者——陪你拆解、盯偏、纠偏，直到抵达。')
        .fontSize(13.5)
        .fontColor(themeTokens(this.theme).textSecondary)
        .lineHeight(13.5 * 1.7)
        .constraintSize({ maxWidth: 260 })
        .textAlign(TextAlign.Center)
        .margin({ top: 8 })

      if (this.showPhoneForm) {
        // 手机号验证码登录表单：输入手机号 → 发码 → 输入验证码 → 登录
        Column({ space: 12 }) {
          TextInput({ placeholder: '请输入手机号', text: this.phone })
            .width('100%')
            .height(46)
            .backgroundColor(themeTokens(this.theme).inputAreaBg)
            .border({ width: uiTokens.optionBorderWidth, color: themeTokens(this.theme).inputBorder })
            .borderRadius(uiTokens.pillRadius)
            .padding({ left: 16, right: 16 })
            .onChange((value: string) => {
              this.phone = value;
              this.formError = '';
            })

          Row() {
            Text(this.sending ? '发送中…' : '发送验证码')
              .fontSize(13.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
          }
          .width('100%')
          .height(46)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(themeTokens(this.theme).optionBtnBg)
          .border({ width: uiTokens.optionBorderWidth, color: themeTokens(this.theme).inputBorder })
          .borderRadius(uiTokens.pillRadius)
          .enabled(!this.sending)
          .onClick(() => {
            this.sendCode();
          })

          TextInput({ placeholder: '请输入验证码', text: this.code })
            .width('100%')
            .height(46)
            .backgroundColor(themeTokens(this.theme).inputAreaBg)
            .border({ width: uiTokens.optionBorderWidth, color: themeTokens(this.theme).inputBorder })
            .borderRadius(uiTokens.pillRadius)
            .padding({ left: 16, right: 16 })
            .onChange((value: string) => {
              this.code = value;
              this.formError = '';
            })

          Row() {
            Text(this.logging ? '登录中…' : '登录')
              .fontSize(14.5)
              .fontWeight(FontWeight.Bold)
              .fontColor(themeTokens(this.theme).sendText)
          }
          .width('100%')
          .height(46)
          .justifyContent(FlexAlign.Center)
          .linearGradient({ direction: GradientDirection.Bottom, colors: themeTokens(this.theme).sendGrad })
          .borderRadius(uiTokens.pillRadius)
          .enabled(!this.logging)
          .onClick(() => {
            this.doPhoneLogin();
          })

          if (this.formError.length > 0) {
            Text(this.formError)
              .fontSize(12)
              .fontColor(uiTokens.dangerColor)
          }

          Text('返回')
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
            .padding(4)
            .onClick(() => {
              this.showPhoneForm = false;
              this.formError = '';
            })
        }
        .width('100%')
        .constraintSize({ maxWidth: 280 })
        .margin({ top: 30 })
      } else {
        // 三种登录入口
        Column({ space: 10 }) {
          // 华为账号登录（标准登录 / 个人开发者走此路径，仅拿 UnionID 无手机号；复用主题化主操作渐变 sendGrad / sendText）
          Row({ space: 8 }) {
            Text('华为账号登录')
              .fontSize(14.5)
              .fontWeight(FontWeight.Bold)
              .fontColor(themeTokens(this.theme).sendText)
            if (this.logging) {
              LoadingProgress()
                .width(18)
                .height(18)
                .color(themeTokens(this.theme).sendText)
            }
          }
          .width('100%')
          .height(46)
          .justifyContent(FlexAlign.Center)
          .linearGradient({ direction: GradientDirection.Bottom, colors: themeTokens(this.theme).sendGrad })
          .borderRadius(uiTokens.pillRadius)
          .onClick(() => {
            if (this.logging) {
              return;
            }
            this.logging = true;
            this.onHuaweiLogin().finally(() => {
              this.logging = false;
            });
          })

          // 手机号继续（次按钮：白底描边，点开验证码表单）
          Row() {
            Text('使用手机号继续')
              .fontSize(13.5)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
          }
          .width('100%')
          .height(46)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(themeTokens(this.theme).optionBtnBg)
          .border({ width: uiTokens.optionBorderWidth, color: themeTokens(this.theme).inputBorder })
          .borderRadius(uiTokens.pillRadius)
          .onClick(() => {
            this.showPhoneForm = true;
          })

          // 先随便看看（文字链接，游客路径）
          Text('先随便看看')
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
            .padding(4)
            .onClick(() => {
              this.onEnter();
            })
        }
        .width('100%')
        .constraintSize({ maxWidth: 280 })
        .margin({ top: 30 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .padding({ left: 30, right: 30 })
    // 与 App 内主背景（ChatPage/Index）完全一致：径向晕染 bgColors + liquid 主题叠玻璃底图，
    // 而非纯色 pageBg，保证从入口页进入主界面时背景无缝衔接、不跳变。
    // pageBg 作兜底底色：本页是覆盖层，paper 主题 bgColors 全透明时用它挡住底层 Tabs（ChatPage 靠窗口底色，此处需自兜底）。
    .backgroundColor(themeTokens(this.theme).pageBg)
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)
  }
}
