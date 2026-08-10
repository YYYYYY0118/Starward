import { BoardPage } from './BoardPage';
import { ChatPage } from './ChatPage';
import { SettingsPage } from './SettingsPage';
import { themeTokens, uiTokens } from '../theme';
import { applySystemBarProperties } from '../utils/systemBar';
import { goalRepository, mondayOfThisWeekIso } from '../data/GoalRepository';
import { shouldPopupWeeklyReport } from '../utils/weeklyReportLogic';
import { WeeklyReport } from '../models';
import { WeeklyReportSheet } from '../components/WeeklyReportSheet';
import { BottomSheet } from '../components/BottomSheet';
import { OnboardingPage } from './OnboardingPage';
import { ensureAuthToken, huaweiLogin, phoneSendCode, phoneLogin } from '../data/auth';
import { authentication } from '@kit.AccountKit';
import { util } from '@kit.ArkTS';
import { preferences } from '@kit.ArkData';
import { promptAction, window } from '@kit.ArkUI';

@Entry
@Component
struct Index {
  @State currentTab: number = 0;
  @State boardShowDetail: boolean = false;       // 星图页( BoardPage )长期目标详情 Sheet 开关
  @State boardShowShortDetail: boolean = false;  // 星图页( BoardPage )短期目标详情 Sheet 开关
  @State private ready: boolean = false;
  @State private loadError: string = '';
  @State private showWeeklySheet: boolean = false;
  @State private weeklyReport: WeeklyReport | null = null;
  // 测试钩子：Instrument UI 测试置 AppStorage.weeklyForceMonday=true 强制"周一"，
  // 使周报弹出判定在任意一天也可触发（@Watch 在值变化后重跑 maybeShowWeeklyReport）。生产默认 false，行为不变。
  @StorageLink('weeklyForceMonday') @Watch('onForceMonday')
  private forceMonday: boolean = false;
  // 退出登录（方案 B）触发：SettingsPage 调 auth.logout() 后 AppStorage 置 true，此处监听重弹引导页
  @StorageLink('needOnboarding') @Watch('onNeedOnboarding')
  private needOnboarding: boolean = false;
  @StorageLink('theme')
  @Watch('onThemeChange')
  theme: string = 'liquid';

  private mainWin: window.Window | null = null;
  @State private showOnboarding: boolean = false;

  aboutToAppear(): void {
    this.loadData();
    // 已看过引导（onboarding_seen=1）则不再弹入口页
    preferences.getPreferences(getContext(this), 'starward').then((pref: preferences.Preferences) => {
      // 默认不弹（false），仅当尚未看过引导（值非 '1'，含首次安装默认值 '0'）才显示，
      // 避免已看过用户冷启动先闪一下入口页。onEnter 写入 '1' 后下次不再弹。
      pref.get('onboarding_seen', '0').then((val: preferences.ValueType) => {
        if (val !== '1') {
          this.showOnboarding = true;
        }
      }).catch(() => {});
    }).catch(() => {});
    // 跟随主题同步状态栏/导航条：系统栏默认是系统色，与页面 pageBg 不融合；
    // 此处把背景设为当前主题兜底底色 pageBg、内容色取 textPrimary（暗色主题自动反白），
    // 使顶部消息栏与北极星背景一致、且时间/电量始终可读。
    window.getLastWindow(getContext(this)).then((win: window.Window) => {
      this.mainWin = win;
      applySystemBarProperties(win, this.theme);
    }).catch(() => {});
  }

  // 主题切换（@Watch）或窗口就绪时调用：把系统栏（顶部状态栏 + 底部导航条）配色同步为当前主题
  private onThemeChange(): void {
    applySystemBarProperties(this.mainWin, this.theme);
  }

  // 测试钩子回调：强制周一时重跑触发逻辑（见 forceMonday 字段注释）
  private onForceMonday(): void {
    this.maybeShowWeeklyReport();
  }

  // 退出登录 / 会话失效触发（auth.logout / onSessionExpired 内 AppStorage 'needOnboarding' 置 true）：重弹引导页。
  // ⚠️ 必须只在「变为 true」时显示——finishOnboarding 会把 needOnboarding 复位为 false（用于下次退出可再触发），
  // 若此处无条件 showOnboarding=true，复位写 AppStorage 会再次触发本 watch 把刚隐藏的引导页又弹出来
  //（表现为「登录要点两次才关掉」）。guard 后：false 分支不回弹，true 分支正常重弹。
  private onNeedOnboarding(): void {
    if (this.needOnboarding) {
      this.showOnboarding = true;
    }
  }

  // 收尾：隐藏入口页并持久化"已看过引导"，下次冷启动不再弹（三种登录方式共用）
  private finishOnboarding(): void {
    this.showOnboarding = false;
    // 退出后再次登录：强制回到「今日」Tab（索引 0），对齐「重新登录默认加载今日页面」
    this.currentTab = 0;
    // 复位退出标志，便于下次退出 again 触发重弹（避免 AppStorage 值不变导致 watch 不触发）
    AppStorage.setOrCreate('needOnboarding', false);
    preferences.getPreferences(getContext(this), 'starward').then((pref: preferences.Preferences) => {
      pref.put('onboarding_seen', '1');
      pref.flush();
    }).catch(() => {});
  }

  // 游客路径（先随便看看）：静默 device-login 拿 token，再收尾
  private async enterApp(): Promise<void> {
    try {
      await ensureAuthToken();
      this.finishOnboarding();
    } catch (e) {
      promptAction.showToast({ message: '登录失败，请检查网络后重试', duration: 2000 });
    }
  }

  // 华为账号登录（标准登录）：Account Kit 拿 authorizationCode → 后端换 unionId 建/绑账号 → 收尾。
  // 需 AGC 应用凭证（前端 client_id metadata + 后端 client_secret）；未配置/取消则停留在入口页。
  private async onHuaweiLogin(): Promise<void> {
    try {
      const request = new authentication.HuaweiIDProvider().createAuthorizationWithHuaweiIDRequest();
      // 标准登录：仅 openid+profile 拿 UnionID（个人开发者不支持一键登录的手机号权限）
      request.scopes = ['openid', 'profile'];
      request.permissions = ['serviceauthcode']; // 换取 authorizationCode 必须声明该 permission
      // 必须为 true：设为 false 时若用户尚未对应用授权，华为直接返回
      // 1001502002 The application is not authorized 且不拉起授权窗口。标准登录首次
      // 必须拉起授权面板让用户确认授权（授权后后续静默复用）。
      request.forceAuthorization = true;
      request.state = util.generateRandomUUID();
      // executeRequest 属于 AuthenticationController 实例（API 13），而非 request 对象
      const controller = new authentication.AuthenticationController(getContext(this));
      const authResponse: authentication.AuthorizationWithHuaweiIDResponse = await controller.executeRequest(request);
      // data 为可选（AuthorizationWithHuaweiIDCredential | undefined），authorizationCode 为 string | undefined
      const credential: authentication.AuthorizationWithHuaweiIDCredential | undefined = authResponse.data;
      const code: string | undefined = credential?.authorizationCode;
      const unionId: string | undefined = credential?.unionID;
      const nickname: string | undefined = credential?.nickName;
      const avatarUri: string | undefined = credential?.avatarUri;
      if (!code || code.length === 0 || !unionId || unionId.length === 0) {
        // 未返回授权码/unionId：用户取消授权，或系统未弹出授权面板（如设备未登录华为账号）
        console.error('[Starward] Huawei login: empty authorizationCode or unionId');
        return;
      }
      // 保存华为账号昵称/头像到本地偏好，供「我的」页覆盖默认「摘星人」信息展示
      if (nickname && nickname.length > 0) {
        preferences.getPreferences(getContext(this), 'starward').then((pref: preferences.Preferences) => {
          pref.put('hw_nickname', nickname);
          if (avatarUri && avatarUri.length > 0) {
            pref.put('hw_avatar', avatarUri);
          }
          pref.flush();
        }).catch(() => {});
      }
      await huaweiLogin(code, unionId);
      this.finishOnboarding();
    } catch (e) {
      // 执行异常：模拟器不支持 Account Kit / 签名与 AGC 应用不匹配 / 设备未登录华为账号 / 网络问题等
      // 打印错误码+信息便于在 DevEco Log(HiLog) 定位真实原因，并给用户可见提示（避免"点了没反应"）
      const be: BusinessError = e as BusinessError;
      console.error(`[Starward] Huawei login failed: code=${be.code}, message=${be.message}`);
      promptAction.showToast({ message: '华为登录失败，请稍后重试', duration: 2000 });
    }
  }

  // 手机号：发验证码（委托后端 /api/auth/phone-send-code，未配置短信商走 dev mock）
  private async onPhoneSendCode(phone: string): Promise<void> {
    try {
      await phoneSendCode(phone);
      promptAction.showToast({ message: '验证码已发送', duration: 1500 });
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      promptAction.showToast({ message: '发送失败：' + (be.message ?? ''), duration: 2000 });
    }
  }

  // 手机号：验证码登录（委托后端 /api/auth/phone-login），成功后收尾
  private async onPhoneLogin(phone: string, code: string): Promise<void> {
    try {
      await phoneLogin(phone, code);
      this.finishOnboarding();
    } catch (e) {
      const be: BusinessError = e as BusinessError;
      promptAction.showToast({ message: '登录失败：' + (be.message ?? '请重试'), duration: 2000 });
    }
  }

  // 启动门控：先登录拿 token，再拉真实看板；完成后才放行三 Tab 页面的首次渲染
  // （三页面在 build 时同步读 goalRepository，必须先有数据再挂载，否则首屏空白）。
  private async loadData(): Promise<void> {
    try {
      await goalRepository.bootstrap();
      this.ready = true;
      this.maybeShowWeeklyReport();
    } catch (e) {
      this.loadError = (e instanceof Error) ? e.message : String(e);
    }
  }

  // 周报 F9：每周一首次进入 → 取最新周报，本周已有则不弹；否则周一当天 POST 生成并弹卡片。
  // 前端两层短路（方案 A）：①非周一直接 return 不发请求；②本周已弹过（本地 preferences 标志
  // weeklyReportWeekKey=本周一ISO）也短路。后端同周 upsert 仍兜底跨设备/重装去重。
  // 判定逻辑抽到 weeklyReportLogic.shouldPopupWeeklyReport（纯函数，便于单测），本方法只保留副作用。
  private async maybeShowWeeklyReport(): Promise<void> {
    if (this.showWeeklySheet) {
      return; // 已弹出则不重复生成
    }
    const pref: preferences.Preferences = await preferences.getPreferences(getContext(this), 'starward');
    // 测试钩子（forceMonday）保持原行为：不短路，由 shouldPopupWeeklyReport 的 forceShow 控制
    if (!this.forceMonday) {
      // 第一层：非周一直接短路，不发任何网络请求
      if (new Date().getDay() !== 1) {
        return;
      }
      // 第二层：本周已弹过（本地标志）短路，避免重复 GET
      if ((pref.getSync('weeklyReportWeekKey', '') as string) === mondayOfThisWeekIso()) {
        return;
      }
    }
    try {
      const existing: WeeklyReport | null = await goalRepository.fetchWeeklyReport();
      const shouldShow: boolean = shouldPopupWeeklyReport({
        dayOfWeek: this.forceMonday ? 1 : new Date().getDay(),
        thisMonday: mondayOfThisWeekIso(),
        existingWeekStart: existing !== null ? existing.weekStart : null,
        goalCount: goalRepository.getGoals().length,
        forceShow: this.forceMonday
      });
      if (!shouldShow) {
        return;
      }
      const wr: WeeklyReport | null = await goalRepository.generateWeeklyReport();
      if (wr !== null) {
        this.weeklyReport = wr;
        this.showWeeklySheet = true;
        // 写本地标志：本周已弹过（仅生产模式；forceMonday 测试钩子不写，避免污染真实周一判定）
        if (!this.forceMonday) {
          pref.putSync('weeklyReportWeekKey', mondayOfThisWeekIso());
          pref.flushSync();
        }
      }
    } catch (_e) {
      // 周报为增强信息，失败不影响主流程
    }
  }

  @Builder
  tabBar(title: string, icon: Resource, iconActive: Resource, index: number, useSunIcon: boolean) {
    Column({ space: 1 }) {
      if (useSunIcon) {
        // 太阳图标（中心圆 + 4 射线；选中圆 fill 实色，未选中仅描边）。
        // 放大思路（用户自改）：不把几何塞进 24×24 viewPort，而是把路径坐标直接写到 24 之外
        // （中心≈(36,36)、最大到 64），让太阳物理绘制远超 Shape 的 24vp 框 → 真正放大。
        // 关键认知：ArkUI Shape.viewPort 是子组件逻辑坐标系、非裁剪框，子 Path 坐标超出 viewPort
        // 仍可绘制（Shape 不 clip 时），按 缩放系数(=Shape尺寸/viewPort尺寸) 映射到显示区。
        // 圆盘 `A14,14` 配 M36,22…36,50（两点距 28 = 2r，半径声明正确、渲染器不再隐式放大）；
        // 4 条射线为上下左右 cardinal（M=tip、L=inner，tip 到 8/64、inner 到 14/58）；strokeWidth 1.5。
        Shape() {
          Path()
            .width(24)
            .height(24)
            .commands('M36,22 A14,14 0 1,1 36,50 A14,14 0 1,1 36,22 Z')
            .fill(this.currentTab === index ? themeTokens(this.theme).tabActive : 'rgba(0,0,0,0)')
            .stroke(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
            .strokeWidth(1.5)
          Path()
            .width(24)
            .height(24)
            .commands('M36,8 L36,14 M36,58 L36,64 M8,36 L14,36 M58,36 L64,36')
            .fill('rgba(0,0,0,0)')
            .stroke(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
            .strokeWidth(1.5)
            .strokeLineCap(LineCapStyle.Round)
        }
        .viewPort({ x: 0, y: 0, width: 24, height: 24 })
        .width(24)
        .height(24)
      } else {
        SymbolGlyph(this.currentTab === index ? iconActive : icon)
          .fontSize(20)
          .fontColor([this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary])
      }
      Text(title)
        .fontSize(10)
        .fontColor(this.currentTab === index ? themeTokens(this.theme).tabActive : themeTokens(this.theme).textTertiary)
    }
    .height(50)
    .width('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(themeTokens(this.theme).pageBg)
    .expandSafeArea()
  }

  // 门控页：加载中 / 加载失败（带重试）
  @Builder
  private gateView(): void {
    Column() {
      if (this.loadError.length > 0) {
        Text('星图加载失败')
          .fontSize(17)
          .fontWeight(FontWeight.Bold)
          .fontColor(themeTokens(this.theme).textPrimary)
        Text(this.loadError)
          .fontSize(13)
          .fontColor('#D97706')
          .margin({ top: 8, bottom: 16 })
          .constraintSize({ maxWidth: '80%' })
        Button('重试').onClick(() => {
          this.loadError = '';
          this.loadData();
        })
      } else {
        LoadingProgress()
          .width(36)
          .height(36)
          .color(themeTokens(this.theme).textSecondary)
        Text('正在唤醒你的星图…')
          .fontSize(14)
          .fontColor(themeTokens(this.theme).textSecondary)
          .margin({ top: 12 })
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
    .backgroundColor(themeTokens(this.theme).pageBg)
  }

  build() {
    if (!this.ready) {
      this.gateView();
    } else {
      // 打开即达：默认进入今日 Tab（对齐 v2 设计：今日/星图/我的）
      // index 作为构造函数参数与 currentTab 双向绑定：finishOnboarding 置 0 即回到今日页
      Tabs({ index: this.currentTab, barPosition: BarPosition.End }) {
        TabContent() {
          ChatPage()
        }.tabBar(this.tabBar('今日', $r('sys.symbol.checkmark_circle'), $r('sys.symbol.checkmark_circle_fill'), 0, true))

        TabContent() {
          BoardPage({ showDetail: $boardShowDetail, showShortDetail: $boardShowShortDetail })
        }.tabBar(this.tabBar('星图', $r('sys.symbol.star'), $r('sys.symbol.star_fill'), 1, false))

        TabContent() {
          SettingsPage()
        }.tabBar(this.tabBar('我的', $r('sys.symbol.person'), $r('sys.symbol.person_fill'), 2, false))
      }
      .divider({ strokeWidth: 0 })
      .onChange((index: number) => {
        this.currentTab = index;
        // 切换 tab 时关闭星图页( BoardPage )的目标详情 Sheet，避免跨 tab 残留覆盖
        this.boardShowDetail = false;
        this.boardShowShortDetail = false;
      })
      .backgroundColor(themeTokens(this.theme).pageBg)
      .expandSafeArea()
      .padding({ bottom: uiTokens.tabBarLift })
      .width('100%')
      .height('100%')

      // 周报 F9：每周一首开弹出的半屏交互卡片（BottomSheet 内置遮罩 + 开关）
      BottomSheet({ show: $showWeeklySheet }) {
        WeeklyReportSheet({
          report: this.weeklyReport,
          show: $showWeeklySheet,
          onViewStarMap: () => {
            this.showWeeklySheet = false;
            this.currentTab = 1;
          }
        })
      }

      // 入口 / 登录引导页：全屏覆盖层（置于最上层），三种登录方式分别回调
      if (this.ready && this.showOnboarding) {
        OnboardingPage({
          onEnter: (): void => { this.enterApp(); },
          onHuaweiLogin: (): Promise<void> => this.onHuaweiLogin(),
          onPhoneSendCode: (phone: string): Promise<void> => this.onPhoneSendCode(phone),
          onPhoneLogin: (phone: string, code: string): Promise<void> => this.onPhoneLogin(phone, code),
          theme: this.theme
        })
      }
    }
  }
}
