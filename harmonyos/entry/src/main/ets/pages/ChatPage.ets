// 对话页（F1 创建 / F2 打开即达 / F4 纠偏 / 周检视 的统一入口，对齐手机版 2a/2c/2d/2e）
import { ChatMessage, DraftStep, Goal, GoalDraftCreate, Health, MilestoneInput, TodayStatus, TodayTask } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { healthColor, capsuleHealthColor, goalStatusText, formatDueDays, SUCCESS_GREEN } from '../utils/goalLogic';
import { goalRepository } from '../data/GoalRepository';
import { getApiBaseUrl, post } from '../data/http';
import { ensureAuthToken, refreshAuthToken } from '../data/auth';
import { http } from '@kit.NetworkKit';
import { SseParser, SseEvent } from '../utils/SseParser';
import { promptAction } from '@kit.ArkUI';
import { KeyboardAware } from '../components/KeyboardAware';
import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';


// 对话请求/响应（P2：接 /api/chat；P2.1：多轮上下文 + 人设）
interface ChatHistoryItem {
  role: string; // 'user' | 'ai'
  content: string;
}

// P2.2：SSE 事件结构见 ets/utils/SseParser.ets（SseEvent，由手写解析器产出）

// P2.4：抽取端点响应（goal 为 null 表示本轮未形成明确目标）
interface ExtractGoalResp {
  goal: GoalDraftCreate | null;
}

// P2.4：抽取端点请求体（禁用 object 无类型字面量，否则触发 10605038）
interface ExtractGoalReq {
  content: string;
  history: ChatHistoryItem[];
  persona: string;
}

// 删除意图抽取端点响应（goal_title 为 null 表示本轮无删除意图）
interface ExtractDeleteResp {
  goal_title: string | null;
}

// 主题材质中文映射（颜色圆点已收口到 themeTokens(theme).themeDot）
function themeLabel(t: string): string {
  switch (t) {
    case 'warm': return '暖调玻璃';
    case 'dark': return '暗黑';
    case 'paper': return '精致纸本';
    default: return '液态玻璃';
  }
}

@Component
export struct ChatPage {
  @State messages: ChatMessage[] = [];
  @State input: string = '';
  @StorageLink('theme')
  theme: string = 'liquid';
  @StorageLink('persona')
  persona: string = 'gentle'; // 'gentle' 温和陪伴 / 'strict' 严格教练
  @State dateTimeStr: string = '';
  @State statusIndex: number = 0;
  @State checkInIndex: number = 0; // 今日打卡卡片当前展示的计划索引
  @State checkInTick: number = 0; // C2：打卡状态迁入仓库后，用 tick 作为响应式刷新信号（源真相在 goalRepository）
  @State goals: ReadonlyArray<Goal> = goalRepository.getGoals(); // 仓库目标列表的响应式镜像：progressBar/statusCard/checkInCard 经此随仓库变更刷新（ArkUI 依赖追踪要求读取 @State，否则 @Builder 被 IU 跳过不重跑）
  @State retryUserText: string = ''; // P2.3：流式中断时保存用户输入，供重试复用
  @State retryId: string = '';       // P2.3：中断消息的 id，非空时渲染重试提示条
  private checkInUnsub: (() => void) | null = null; // C2：仓库订阅注销句柄
  private dateTimer: number = -1;
  private statusTimer: number = -1;
  private messageScroller: Scroller = new Scroller(); // 消息列表滚动控制器：发送消息 / AI 流式回复后滚到底部
  private aiReplyBuffer: string = '';     // P2.2 修复：流式增量累积到普通字段（dataReceive 子线程写），由主线程定时器刷到 @State，解决子线程改 @State 不刷 UI 导致"一次全出"
  private aiFlushTimer: number = -1;      // 主线程刷新定时器句柄（每 ~80ms 把 aiReplyBuffer 刷到消息气泡）
  // 诊断用（临时）：记录 dataReceive 触发次数/累计字节/首片延迟，用于在气泡里实时显示，定位"整块出"根因
  private recvCount: number = 0;
  private recvBytes: number = 0;
  private reqStartMs: number = 0;   // 发起 requestInStream 的时刻
  private firstRecvMs: number = 0;  // 首个 dataReceive 相对发起的延迟(ms)
  private inputController: TextInputController = new TextInputController(); // 输入框控制器：发送后 stopEditing 收起键盘
  @State statusBarH: number = 0;     // 顶部状态栏高度(vp)；全屏沉浸下用于把顶部 pill 下移到状态栏正下方（由 KeyboardAware @Link 回传）
  private chatPref: preferences.Preferences | undefined = undefined; // P2.1：消息持久化（preferences 落盘）

  aboutToAppear(): void {
    // 键盘避让已收口到 KeyboardAware 组件（包住底部输入区）；顶部状态栏高度由其 @Link 回传，
    // 本页不再直接监听窗口 / 键盘事件。
    this.updateTime();
    this.dateTimer = setInterval(() => this.updateTime(), 60000);
    this.statusTimer = setInterval(() => this.rotateStatus(), 3000);
    // C2：订阅仓库打卡变更，触发本页重渲染（仓库为单例源真相，切 Tab 不再丢失状态）
    this.checkInUnsub = goalRepository.subscribe(() => {
      this.checkInTick++; // 作为响应式信号；currentTodayStatus 读取时依赖此值
      this.goals = goalRepository.getGoals(); // 同步仓库目标镜像，驱动 progressBar/statusCard/checkInCard 刷新
    });
    // P2.1：加载持久化的聊天记录（切 Tab/重进不丢）
    const ctx: common.Context = getContext(this) as common.Context;
    preferences.getPreferences(ctx, 'goalkeeper')
      .then((pref: preferences.Preferences) => {
        this.chatPref = pref;
        const raw: string = pref.getSync('chat_messages', '[]') as string;
        if (raw.length > 2) {
          const parsed: ChatMessage[] = JSON.parse(raw) as ChatMessage[];
          if (parsed.length > 0) {
            this.messages = parsed;
          }
        }
      })
      .catch(() => {
        // 首次无数据或读取失败：忽略
      });
  }

  aboutToDisappear(): void {
    if (this.dateTimer !== -1) {
      clearInterval(this.dateTimer);
      this.dateTimer = -1;
    }
    if (this.statusTimer !== -1) {
      clearInterval(this.statusTimer);
      this.statusTimer = -1;
    }
    if (this.checkInUnsub) {
      this.checkInUnsub();
      this.checkInUnsub = null;
    }
    if (this.aiFlushTimer !== -1) {
      clearInterval(this.aiFlushTimer);
      this.aiFlushTimer = -1;
    }
  }

  // 发送后收起键盘：KeyboardAware 已接管键盘避让（KeyboardAvoidMode.NONE），无系统自动收起；
  // 用输入框控制器 stopEditing 关闭编辑态并收起键盘；keyboardHeightChange 回调会把输入区平滑落回 12vp。
  private collapseKeyboard(): void {
    this.inputController.stopEditing();
  }

  rotateStatus(): void {
    const len: number = this.goals.length;
    if (len === 0) {
      return; // 空数据时不轮播，避免 NaN 索引
    }
    this.statusIndex = (this.statusIndex + 1) % len;
  }

  // 当前轮播计划（安全访问：goals 为空或索引越界时返回 undefined，避免首屏读 .health 崩溃）
  statusGoal(): Goal | undefined {
    const goals: ReadonlyArray<Goal> = this.goals;
    if (goals.length === 0) {
      return undefined;
    }
    return goals[this.statusIndex % goals.length];
  }

  // 轮播状态点颜色（goals 为空时回落到安全默认，供 @Builder 内无 const / 无 ! 场景使用）
  statusHealth(): Health {
    return this.statusGoal()?.health ?? 'green';
  }

  // 轮播状态文案（goals 为空时返回占位）
  statusText(): string {
    const g: Goal | undefined = this.statusGoal();
    return g ? goalStatusText(g) : '暂无计划';
  }

  // 上下滑动切换今日打卡卡片
  swipeCheckIn(dir: number): void {
    const next: number = this.checkInIndex + dir;
    if (next >= 0 && next < this.goals.length) {
      this.checkInIndex = next;
    }
  }

  // 读取某计划的今日打卡状态（源真相在仓库；checkInTick 仅用于建立响应式依赖）
  currentTodayStatus(gid: string): TodayStatus {
    // 依赖 checkInTick：仓库经 subscribe 刷新 tick 后，本页重渲染并从此重读仓库
    if (this.checkInTick < 0) {
      return 'none';
    }
    return goalRepository.getTodayStatus(gid);
  }

  // 设置今日打卡状态：写入仓库（仓库负责持久化 + 经 subscribe 通知本页刷新）
  setTodayStatus(gid: string, status: TodayStatus): void {
    goalRepository.setTodayStatus(gid, status);
  }

  // 当前打卡计划（注意用方法而非 getter——ArkUI @Builder 内访问自定义 getter 首帧会返回 undefined 导致闪退）
  // 调用方应先经 hasGoals() 判空；goals 为空时返回 undefined（类型上以 Goal 兼容，运行时由 hasGoals 拦截）
  getCheckInGoal(): Goal {
    const goals: ReadonlyArray<Goal> = this.goals;
    const idx: number = goals.length === 0 ? 0 : this.checkInIndex % goals.length;
    return goals[idx] ?? goals[0];
  }

  // 是否存在目标（空数据兜底用：避免 getCheckInGoal() 在 Http 空数据时返回 undefined 触发崩溃）
  hasGoals(): boolean {
    return this.goals.length > 0;
  }

  // 是否存在多个目标（日检视卡片需上下切换时才显示切换控件）
  hasMultiGoals(): boolean {
    return this.goals.length > 1;
  }

  // 当前打卡计划的今日任务
  getCheckInTask(): TodayTask | undefined {
    return this.getCheckInGoal()?.todayTask;
  }

  // 选项索引映射为今日状态
  optionStatus(idx: number): TodayStatus {
    return idx === 0 ? 'done' : idx === 1 ? 'partial' : 'skipped';
  }

  updateTime(): void {
    const d = new Date();
    const mm = (d.getMonth() + 1).toString().padStart(2, '0');
    const dd = d.getDate().toString().padStart(2, '0');
    const w = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'][d.getDay()];
    const hh = d.getHours().toString().padStart(2, '0');
    const min = d.getMinutes().toString().padStart(2, '0');
    this.dateTimeStr = `${mm}·${dd} ${w} · ${hh}:${min}`;
  }

  // 今日打卡卡片（日检视）：上下滑动切换计划，点击按钮设置今日进度
  @Builder
  checkInCard() {
    // 空数据兜底：无目标时不渲染卡片内容，避免 getCheckInGoal().title/.id 崩溃
    if (!this.hasGoals()) {
      Column() {
        Text('星图还是空的，先去「星图」添加目标吧')
          .fontSize(14)
          .fontColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).textSecondary : uiTokens.accentGold)
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 18, bottom: 18 })
      .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
      .borderRadius(20)
      .border({ width: 1, color: themeTokens(this.theme).isDark ? uiTokens.cardBorderDark : uiTokens.cardBorderLight })
    } else {
      Column({ space: 16 }) {
      // 顶部标签行：日检视 · 目标名 · 连续 N 天（多目标时右侧显示上下切换控件）
      Row({ space: 8 }) {
        Row({ space: 8 }) {
          Text('日检视')
            .fontSize(12)
            .fontColor(uiTokens.accentGold)
          Text('·')
            .fontSize(12)
            .fontColor(uiTokens.accentGoldSoft)
          Text(this.getCheckInGoal().title)
            .fontSize(12)
            .fontColor(uiTokens.accentGold)
          Text('·')
            .fontSize(12)
            .fontColor(uiTokens.accentGoldSoft)
          Text(`连续 ${this.getCheckInTask()?.streakDays ?? 0} 天`)
            .fontSize(12)
            .fontColor(SUCCESS_GREEN)
        }
        .layoutWeight(1)
        .alignItems(VerticalAlign.Center)

        // 多目标时显示位置指示（1/N）；切换由卡片上下滑手势完成，不再用点击箭头
        if (this.hasMultiGoals()) {
          Text(`${this.checkInIndex + 1}/${this.goals.length}`)
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textSecondary)
            .alignSelf(ItemAlign.Center)
        }
      }
      .width('100%')

      // 标题 + 表情星
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(`${this.getCheckInTask()?.title ?? '今日任务'}。`)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textInk)
            .lineHeight(30)
          Text(this.getCheckInTask()?.question ?? '完成了吗？')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textInk)
            .lineHeight(30)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Image($r('app.media.star_face'))
          .width(56)
          .height(56)
          .objectFit(ImageFit.Contain)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 快捷选项按钮
      Row({ space: 10 }) {
        ForEach(this.getCheckInTask()?.options ?? ['完成', '做了一部分', '没做...'], (opt: string, idx: number) => {
          Button() {
            Text(opt)
              .fontSize(14)
              .fontWeight(FontWeight.Medium)
              .fontColor(
                this.currentTodayStatus(this.getCheckInGoal().id) === this.optionStatus(idx)
                  ? uiTokens.selectedBtnText
                  : themeTokens(this.theme).textInk
              )
          }
            .backgroundColor(
              this.currentTodayStatus(this.getCheckInGoal().id) === this.optionStatus(idx)
                ? uiTokens.selectedBtnBg
                : themeTokens(this.theme).optionBtnBg
            )
            .borderRadius(uiTokens.pillRadius)
            .padding({ left: 18, right: 18, top: 10, bottom: 10 })
            .border({
              width: this.currentTodayStatus(this.getCheckInGoal().id) === this.optionStatus(idx) ? 0 : 0.5,
              color: themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight
            })
            .onClick(() => {
              this.setTodayStatus(this.getCheckInGoal().id, this.optionStatus(idx));
            })
        }, (opt: string, idx: number) => opt + idx)
      }
      .width('100%')
    }
    .width('100%')
    .padding({ left: 20, right: 20, top: 18, bottom: 18 })
      .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
      .borderRadius(20)
    .border({ width: 1, color: themeTokens(this.theme).isDark ? uiTokens.cardBorderDark : uiTokens.cardBorderLight })
    .gesture(
      PanGesture({ direction: PanDirection.Vertical })
        .onActionEnd((event: GestureEvent) => {
          if (Math.abs(event.offsetY) < 40) {
            return; // 忽略小幅度滑动，避免误触
          }
          if (event.offsetY > 0) {
            this.swipeCheckIn(-1); // 下滑：上一个
          } else {
            this.swipeCheckIn(1); // 上滑：下一个
          }
        })
    )
    }
  }

  // 所有计划进度条：横向滑动，每个计划一个胶囊
  @Builder
  progressBar() {
    List({ space: 8 }) {
      ForEach([...this.goals], (g: Goal) => {
        ListItem() {
          Row({ space: 6 }) {
            Circle()
              .width(6)
              .height(6)
              .fill(healthColor(g.health))

            Text(g.title)
              .fontSize(13)
              .fontColor(themeTokens(this.theme).textPrimary)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })

            Text(g.type === 'short' && g.dueDays !== undefined ? formatDueDays(g.dueDays) : `${g.progress}%`)
              .fontSize(13)
              .fontColor(themeTokens(this.theme).textTertiary)
          }
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
          .borderRadius(uiTokens.pillRadius)
          .border({
            width: 0.5,
            color: themeTokens(this.theme).isDark ? uiTokens.cardBorderDark : uiTokens.cardBorderLightSoft
          })
        }
      }, (g: Goal) => g.id)
    }
    .width('100%')
    .height(40)
    .listDirection(Axis.Horizontal)
    .scrollBar(BarState.Off)
    .contentStartOffset(16) // 首项距左边缘 16 视觉缩进（滚动时可滑到贴边，非外间距）
    .contentEndOffset(16)   // 末项距右边缘 16 视觉缩进
  }

  @Builder
  draftCard(m: ChatMessage) {
    Column({ space: 8 }) {
      Text(m.draftTitle ?? '')
        .fontSize(14)
        .fontWeight(FontWeight.Medium)
        .fontColor(themeTokens(this.theme).textPrimary)
        .alignSelf(ItemAlign.Start)
      ForEach(m.steps ?? [], (s: DraftStep) => {
        Row({ space: 8 }) {
          Text(s.done ? '✓' : '○')
            .fontColor(s.done ? $r('app.color.health_green') : themeTokens(this.theme).textTertiary)
          Text(s.text)
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
            .layoutWeight(1)
        }
        .width('100%')
      }, (s: DraftStep) => s.text)
    }
    .width('100%')
    .padding(14)
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(uiTokens.cardRadius)
    .margin({ left: 16, right: 16 })
    .alignItems(HorizontalAlign.Start)
  }

  // 预警纠偏三出口（2d）
  @Builder
  branchesCard(m: ChatMessage) {
    Row({ space: 8 }) {
      ForEach(m.branches ?? [], (b: string) => {
        Button(b)
          .height(36)
          .fontSize(13)
          .fontColor($r('app.color.accent_blue'))
          .backgroundColor(themeTokens(this.theme).bubbleAi)
          .borderRadius(18)
          .onClick(() => {
            this.messages.push({ id: 'u' + Date.now().toString(), role: 'user', kind: 'text', text: b });
          })
      }, (b: string) => b)
    }
    .width('100%')
    .padding({ left: 16, right: 16 })
    .alignItems(VerticalAlign.Center)
  }

  // P2.4：目标确认卡（AI 主动提议）。展示抽取到的目标草稿，用户确认后落库。
  @Builder
  goalDraftCard(m: ChatMessage) {
    Column({ space: 10 }) {
      Text('我注意到你想做这件事，要存成星图目标吗？')
        .fontSize(13)
        .fontColor(themeTokens(this.theme).textSecondary)
        .alignSelf(ItemAlign.Start)

      // 标题 + 长/短徽章
      Row({ space: 8 }) {
        Text(m.draftTitle ?? '')
          .fontSize(15)
          .fontWeight(FontWeight.Medium)
          .fontColor(themeTokens(this.theme).textPrimary)
          .layoutWeight(1)
        Text(m.goalType === 'long' ? '长期' : '短期')
          .fontSize(12)
          .fontColor($r('app.color.accent_blue'))
          .padding({ left: 10, right: 10, top: 4, bottom: 4 })
          .backgroundColor(themeTokens(this.theme).bubbleAi)
          .borderRadius(12)
      }
      .width('100%')

      // 北极星内核
      if (m.polaris !== undefined && m.polaris.length > 0) {
        Text('★ ' + m.polaris)
          .fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)
          .alignSelf(ItemAlign.Start)
      }

      // 里程碑
      ForEach(m.steps ?? [], (s: DraftStep) => {
        Row({ space: 8 }) {
          Text('○')
            .fontColor(themeTokens(this.theme).textTertiary)
          Text(s.text)
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
            .layoutWeight(1)
        }
        .width('100%')
      }, (s: DraftStep) => s.text)

      // short 目标预计天数
      if (m.goalType === 'short' && m.dueDays !== undefined) {
        Text(`预计 ${m.dueDays} 天内完成`)
          .fontSize(12)
          .fontColor(themeTokens(this.theme).textTertiary)
          .alignSelf(ItemAlign.Start)
      }

      // 操作按钮
      Row({ space: 10 }) {
        Button('存为目标', { type: ButtonType.Normal })
          .height(36)
          .fontSize(13)
          .fontColor(uiTokens.userBubbleText)
          .backgroundColor($r('app.color.accent_blue'))
          .borderRadius(18)
          .onClick(() => { this.saveGoalDraft(m); })
        Button('忽略', { type: ButtonType.Normal })
          .height(36)
          .fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)
          .backgroundColor(themeTokens(this.theme).bubbleAi)
          .borderRadius(18)
          .onClick(() => { this.dismissGoalDraft(m); })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .padding(14)
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(uiTokens.cardRadius)
    .margin({ left: 16, right: 16 })
    .alignItems(HorizontalAlign.Start)
  }

  // 删除意图二次确认卡（AI 识别删除意图后展示，破坏性操作需用户确认）
  @Builder
  goalDeleteCard(m: ChatMessage) {
    Column({ space: 10 }) {
      Text('确定删除这个目标吗？')
        .fontSize(15)
        .fontWeight(FontWeight.Medium)
        .fontColor(uiTokens.dangerColor)
        .alignSelf(ItemAlign.Start)
      Text('「' + (m.deleteTitle ?? '') + '」')
        .fontSize(14)
        .fontColor(themeTokens(this.theme).textPrimary)
        .alignSelf(ItemAlign.Start)
      Text('删除后不可恢复，星图与今日守护都会移除它。')
        .fontSize(12)
        .fontColor(themeTokens(this.theme).textTertiary)
        .alignSelf(ItemAlign.Start)

      // 操作按钮：删除（警示红）/ 再想想（灰）
      Row({ space: 10 }) {
        Button('删除', { type: ButtonType.Normal })
          .height(36)
          .fontSize(13)
          .fontColor(uiTokens.userBubbleText)
          .backgroundColor(uiTokens.dangerColor)
          .borderRadius(18)
          .onClick(() => { this.confirmDeleteGoal(m); })
        Button('再想想', { type: ButtonType.Normal })
          .height(36)
          .fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)
          .backgroundColor(themeTokens(this.theme).bubbleAi)
          .borderRadius(18)
          .onClick(() => { this.dismissDeleteCard(m); })
      }
      .width('100%')
      .justifyContent(FlexAlign.End)
    }
    .width('100%')
    .padding(14)
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(uiTokens.cardRadius)
    .margin({ left: 16, right: 16 })
    .alignItems(HorizontalAlign.Start)
  }

  build() {
    Column() {
      // 日期时间 + 主题材质 pill
      Row() {
        Text(this.dateTimeStr)
          .fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)

        Row({ space: 6 }) {
          Circle()
            .width(8)
            .height(8)
            .fill(themeTokens(this.theme).themeDot)
          Text(themeLabel(this.theme))
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
        }
        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
        .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
        .borderRadius(14)
        .onClick(() => {
          const themes: string[] = ['liquid', 'warm', 'dark', 'paper'];
          const idx: number = themes.indexOf(this.theme);
          this.theme = themes[(idx + 1) % themes.length];
        })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: this.statusBarH, bottom: 14 })
      .justifyContent(FlexAlign.SpaceBetween)
      .alignItems(VerticalAlign.Center)

      // 顶部状态轮播卡：每个计划状态轮流展示（goals 为空时降级为提示，避免首屏取 [0].health 崩溃）
      Row() {
        if (this.statusGoal() !== undefined) {
          Row({ space: 10 }) {
            // 轮播状态点：按 UI 图，红色（停滞）用橙琥珀，黄/绿保持原健康色
            Circle()
              .width(8)
              .height(8)
              .fill(capsuleHealthColor(this.statusHealth()))

            Text(this.statusText())
              .fontSize(14)
              .fontColor(themeTokens(this.theme).textPrimary)
              .layoutWeight(1)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.MARQUEE })

            Text('›')
              .fontSize(16)
              .fontColor(themeTokens(this.theme).textTertiary)
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 12, bottom: 12 })
          // 暖黄奶油色卡片（非暗黑主题下，比原 #F5F2ED 更黄更深一档），细黄边框；暗黑主题仍用 theme cardBg 且不描黄边
          .backgroundColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).cardBg : themeTokens(this.theme).statusCardBg)
          .border({ width: themeTokens(this.theme).isDark ? 0 : 0.5, color: themeTokens(this.theme).statusCardBorder })
          .borderRadius(uiTokens.cardRadius)
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.rotateStatus();
          })
        } else {
          Text('星图还是空的，去「星图」添加第一个目标吧')
            .fontSize(14)
            .fontColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).textSecondary : uiTokens.accentGold)
            .width('100%')
            .padding({ left: 14, right: 14, top: 12, bottom: 12 })
            .backgroundColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).cardBg : themeTokens(this.theme).statusCardBg)
            .border({ width: themeTokens(this.theme).isDark ? 0 : 0.5, color: themeTokens(this.theme).statusCardBorder })
            .borderRadius(uiTokens.cardRadius)
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16 })

      // 今日打卡卡片（日检视）：上下滑动切换计划
      Row() {
        this.checkInCard()
      }
      .width('100%')
      .margin({ top: 12 })
      .padding({ left: 16, right: 16 })

      // 所有计划进度条：横向滑动查看全部计划（滚动区铺满宽度，两侧无外间距，pill 可滑到贴边）
      Row() {
        this.progressBar()
      }
      .width('100%')
      .margin({ top: 12 })

      // 消息区 + 底部输入区：包在同一 Stack，消息可滚到输入区下方，由输入区实色底自然遮挡（不做渐变遮罩）。
      Stack({ alignContent: Alignment.Bottom }) {
        Scroll(this.messageScroller) {
          Column({ space: 12 }) {
            ForEach(this.messages, (m: ChatMessage) => {
              if (m.role === 'user') {
                Row() {
                  Blank()
                  Text(m.text ?? '')
                    .fontSize(15)
                    .fontColor(themeTokens(this.theme).textPrimary)
                    .padding(12)
                    .backgroundColor(themeTokens(this.theme).userBubbleBg)
                    .borderRadius(12)
                    .constraintSize({ maxWidth: '78%' })
                }
                .width('100%')
              } else if (m.kind === 'text') {
                Column() {
                  Text(m.text ?? '')
                    .fontSize(15)
                    .fontColor(themeTokens(this.theme).textPrimary)
                    .lineHeight(24)
                    .width('100%')
                }
                .width('100%')
                .padding({ left: 10, right: 4 })
              } else if (m.kind === 'draft') {
                this.draftCard(m)
              } else if (m.kind === 'goal_draft') {
                this.goalDraftCard(m)
              } else if (m.kind === 'goal_delete') {
                this.goalDeleteCard(m)
              } else {
                this.branchesCard(m)
              }
            }, (m: ChatMessage) => m.id)

            // P2.3：流式中断重试提示条（非空时显示在最后一条消息下方）
            if (this.retryId.length > 0) {
              Row() {
                Text('回复中断，点击重试')
                  .fontSize(13)
                  .fontColor(themeTokens(this.theme).textSecondary)
                  .padding({ left: 12, right: 12, top: 6, bottom: 6 })
                  .borderRadius(uiTokens.pillRadius)
                  .border({ width: 1, color: themeTokens(this.theme).cardBorder })
                  .onClick(() => { this.doRetry(); })
              }
              .width('100%')
              .padding({ left: 0 })
            }
          }
          .padding({ left: 16, right: 16, top: 16, bottom: uiTokens.chatScrollBottomPad })
        }
        .width('100%')
        .height('100%')

        // 底部输入区：圆角 pill（inputAreaBg 实色底 + 圆角边），消息滚到其下方自然被遮挡，不做渐变遮罩。
        // 键盘避让由 KeyboardAware 封装；@Link statusBarH 回传顶部状态栏高度供上方 pill 避让。
        KeyboardAware({ statusBarH: $statusBarH }) {
          Column() {
            Row({ space: 8 }) {
            TextInput({ placeholder: '说点什么，或丢个新想法进来…', text: this.input, controller: this.inputController })
              .onChange((v: string) => {
                this.input = v;
              })
              .layoutWeight(1)
              .height(32)
              .backgroundColor(uiTokens.transparent)
              .borderRadius(uiTokens.pillRadius)
              .padding({ left: 8, right: 8 })
              .fontColor(themeTokens(this.theme).textPrimary)
              .fontSize(14)
              .placeholderColor(themeTokens(this.theme).inputPh)
            Button() {
              Text('↑')
                .fontSize(15)
                .fontColor(themeTokens(this.theme).sendText)
            }
              .width(32)
              .height(32)
              .borderRadius(uiTokens.pillRadius)
              .linearGradient({
                angle: 180,
                colors: themeTokens(this.theme).sendGrad
              })
              .onClick(() => {
                const text: string = this.input.trim();
                if (text) {
                  const userText: string = text;
                  this.messages.push({ id: 'u' + Date.now().toString(), role: 'user', kind: 'text', text: userText });
                  this.input = '';
                  this.collapseKeyboard();
                  const aiId: string = 'a' + Date.now().toString();
                  this.messages.push({ id: aiId, role: 'ai', kind: 'text', text: '正在思考…' });
                  this.scrollToBottom();
                  this.saveMessages();
                  this.sendToAI(userText, aiId);
                }
              })
          }
          .padding({ left: 16, right: 16, top: 12, bottom: 12 })
          .margin({ left: 16, right: 16 })
          .backgroundColor(themeTokens(this.theme).inputAreaBg)
          .borderRadius(uiTokens.pillRadius)
          .border({ width: 1, color: themeTokens(this.theme).inputBorder })
        }
        .width('100%')
        }
      }
      .layoutWeight(1)
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .radialGradient({
      center: ['38%', '26%'],
      radius: '90%',
      colors: themeTokens(this.theme).bgColors
    })
    .backgroundImage(this.theme === 'liquid' ? $r('app.media.glass_bg') : $r('app.media.transparent'))
    .backgroundImageSize(ImageSize.Cover)
    .expandSafeArea()
  }

  // P2.1：把消息数组持久化到 preferences（切 Tab/重进不丢）
  private saveMessages(): void {
    if (this.chatPref !== undefined) {
      const payload: string = JSON.stringify(this.messages);
      this.chatPref.put('chat_messages', payload)
        .then(() => {
          this.chatPref?.flush();
        })
        .catch(() => {});
    }
  }

  // P2.2：手写 SSE 流式 sendToAI —— 直接用 @kit.NetworkKit 的 requestInStream，
  // 每次 dataReceive 分片立即用 SseParser 解析、逐 token 追加到气泡（真流式）。
  // 占位「正在思考…」保留到首个 token 到达（即 loading 态），之后逐字拼接。
  // P2.3：新增 token 过期自动刷新 + 流式中断重试（保留半截回复 + 点击重试）。
  // 消息更新后立即把列表滚到最底部（发送消息、AI 流式回复每帧均调用）
  private scrollToBottom(): void {
    this.messageScroller.scrollEdge(Edge.Bottom);
  }

  private sendToAI(userText: string, aiId: string): void {
    ensureAuthToken().then((token: string): void => {
      this.streamOnce(userText, aiId, token, 0);
    }).catch((_e: Object): void => {
      // 获取 token 失败：占位直接转错误
      const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
      if (idx >= 0) {
        this.messages.splice(idx, 1, {
          id: aiId + '_r',
          role: 'ai',
          kind: 'text',
          text: '[AI 暂时无法回复] 登录失效，请重启应用',
        });
      }
      this.saveMessages();
    });
  }

  // P2.3：核心流式请求，支持 token 刷新重试。
  // attempt=0 首次，attempt=1 token 刷新后的一次重试。
  private streamOnce(userText: string, aiId: string, token: string, attempt: number): void {
    // P2.2 修复：重置流式累积缓冲 + 清理可能残留的刷新定时器（重试场景）
    this.aiReplyBuffer = '';
    this.recvCount = 0;
    this.recvBytes = 0;
    this.reqStartMs = 0;
    this.firstRecvMs = 0;
    if (this.aiFlushTimer !== -1) {
      clearInterval(this.aiFlushTimer);
      this.aiFlushTimer = -1;
    }
    // 组装多轮上下文（同 P2.1 非流式逻辑）
    const history: ChatHistoryItem[] = [];
    for (let i = 0; i < this.messages.length; i++) {
      const m: ChatMessage = this.messages[i];
      if (m.id === aiId) break;
      if (m.kind !== 'text') continue;
      if (!m.text) continue;
      const text: string = m.text;
      if (text.startsWith('[AI 暂时无法回复]')) continue;
      if (text === '正在思考…') continue;
      history.push({ role: m.role, content: text });
    }

    const url: string = getApiBaseUrl() + '/api/chat/stream';
    const httpRequest: http.HttpRequest = http.createHttp();
    const parser: SseParser = new SseParser();

    const appendToken = (rawData: string): void => {
      if (rawData === '[DONE]') return;
      try {
        const chunk: Record<string, Object> = JSON.parse(rawData) as Record<string, Object>;
        const choices: Array<Record<string, Object>> = chunk.choices as Array<Record<string, Object>>;
        if (!choices || choices.length === 0) return;
        const delta: Record<string, Object> = choices[0].delta as Record<string, Object>;
        const text: string = (delta.content as string) ?? '';
        if (text.length === 0) return;
        // 仅累积到普通字段（子线程 dataReceive 写，安全）；UI 刷新交给主线程定时器 flushAiReply
        this.aiReplyBuffer += text;
      } catch (_e) {
        // JSON 解析异常：跳过当前 chunk
      }
    };

    httpRequest.on('dataReceive', (data: ArrayBuffer): void => {
      this.recvCount += 1;
      this.recvBytes += data.byteLength;
      if (this.firstRecvMs === 0) {
        this.firstRecvMs = Date.now() - this.reqStartMs;
      }
      const events: SseEvent[] = parser.feed(data);
      for (const evt of events) {
        appendToken(evt.data);
      }
      // 关键：每个分块都立刻抛到主线程刷新 UI，避免等定时器才出字
      this.getUIContext().runScopedTask((): void => {
        this.flushAiReply(aiId);
      });
    });

    httpRequest.on('dataEnd', (): void => {
      const tail: SseEvent[] = parser.flush();
      for (const evt of tail) {
        appendToken(evt.data);
      }
      // 收尾（最终刷文本 + 清理定时器 + 规整 id + 抽取）必须在主线程执行，确保 @State 更新与数据一致
      this.getUIContext().runScopedTask((): void => {
        this.finishStream(aiId);
      });
      httpRequest.destroy();
    });

    // P2.2 修复：兜底定时器每 ~30ms 再刷一次，防止极端情况下 runScopedTask 未触发
    this.aiFlushTimer = setInterval((): void => {
      this.flushAiReply(aiId);
    }, 30);

    this.reqStartMs = Date.now();
    httpRequest.requestInStream(url, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ' + token,
        'Accept': 'text/event-stream',
      },
      extraData: JSON.stringify({ content: userText, history: history, persona: this.persona }),
      readTimeout: 120000,
    } as http.HttpRequestOptions).catch((err: BusinessError): void => {
      httpRequest.destroy();
      // P2.2 修复：流中断时清理主线程刷新定时器
      if (this.aiFlushTimer !== -1) {
        clearInterval(this.aiFlushTimer);
        this.aiFlushTimer = -1;
      }
      const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
      const hasContent: boolean = idx >= 0 && this.messages[idx].text !== '正在思考…';

      if (hasContent) {
        // 流式中断（已收到部分内容）：保留半截回复 + 显示重试提示
        this.retryUserText = userText;
        this.retryId = aiId;
      } else if (attempt === 0) {
        // 未收到任何数据 → 尝试 token 刷新后重试一次
        refreshAuthToken().then((newToken: string): void => {
          if (idx >= 0) {
            this.messages[idx] = { id: aiId, role: 'ai', kind: 'text', text: '正在思考…' };
            this.messages = [...this.messages];
          }
          this.streamOnce(userText, aiId, newToken, 1);
        }).catch((): void => {
          if (idx >= 0) {
            this.messages.splice(idx, 1, {
              id: aiId + '_r', role: 'ai', kind: 'text',
              text: '[AI 暂时无法回复] 登录失效，请重启应用',
            });
            this.messages = [...this.messages];
            this.saveMessages();
          }
        });
      } else {
        // 已重试过仍然失败 → 显示错误
        if (idx >= 0) {
          this.messages.splice(idx, 1, {
            id: aiId + '_r', role: 'ai', kind: 'text',
            text: '[AI 暂时无法回复] ' + (err.message ?? '网络异常，请稍后再试'),
          });
          this.messages = [...this.messages];
          this.saveMessages();
        }
      }
    });
  }

  // P2.2 修复：主线程把累积的流式文本刷到 AI 气泡（setInterval 回调在主线程，确保 @State 更新触发 UI 重渲染）
  private flushAiReply(aiId: string): void {
    // 临时诊断：始终把 recv 次数/字节/首片延迟 + 已收文本刷到气泡；
    // 真机肉眼判断：recv 递增=真分块；recv 停在 1 后突然全出=整块。
    const diagLine: string = `⟳ recv:${this.recvCount} bytes:${this.recvBytes} first:${this.firstRecvMs}ms`;
    const diagText: string = this.aiReplyBuffer.length > 0
      ? diagLine + '\n' + this.aiReplyBuffer
      : diagLine;
    const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx < 0) return;
    const cur: ChatMessage = this.messages[idx];
    if (cur.text === diagText) return; // 无变化，避免无谓重建
    this.messages[idx] = { id: aiId, role: 'ai', kind: 'text', text: diagText };
    this.messages = [...this.messages];
    this.scrollToBottom();
  }

  // P2.2 修复：流式结束收尾（由 dataEnd 的 UI 上下文闭包调用，确保主线程）。
  // 把最终累积文本刷进气泡、清理主线程刷新定时器、把流式占位 id 规整为最终 id、持久化并尝试抽取目标。
  private finishStream(aiId: string): void {
    // 临时诊断：收尾时把最终统计拼到回复末尾，方便肉眼读总数（确认根因后删除此后缀）
    const diagTail: string = `\n\n—— 诊断 recv:${this.recvCount} bytes:${this.recvBytes} first:${this.firstRecvMs}ms`;
    const finalText: string = (this.aiReplyBuffer.length > 0 ? this.aiReplyBuffer : '(无内容)') + diagTail;
    {
      const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
      if (idx >= 0) {
        this.messages[idx] = { id: aiId, role: 'ai', kind: 'text', text: finalText };
        this.messages = [...this.messages];
      }
    }
    if (this.aiFlushTimer !== -1) {
      clearInterval(this.aiFlushTimer);
      this.aiFlushTimer = -1;
    }
    const idx2: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx2 >= 0) {
      this.messages.splice(idx2, 1, {
        id: aiId + '_r',
        role: 'ai', kind: 'text',
        text: this.messages[idx2].text ?? '',
      });
    }
    this.saveMessages();
    this.maybeExtractGoal();
    this.maybeExtractDelete();
  }

  // P2.3：流式中断后点击重试 → 移除半截回复 + 重试提示条，完整重新生成
  private doRetry(): void {
    const userText: string = this.retryUserText;
    const oldId: string = this.retryId;
    this.retryUserText = '';
    this.retryId = '';

    // 移除半截回复
    const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === oldId);
    if (idx >= 0) {
      this.messages.splice(idx, 1);
    }

    // 重新发送
    const aiId: string = 'a' + Date.now().toString();
    this.messages.push({ id: aiId, role: 'ai', kind: 'text', text: '正在思考…' });
    this.saveMessages();
    this.sendToAI(userText, aiId);
  }

  // P2.4：从当前对话构造抽取用的历史（仅文本消息，跳过卡片/错误/占位）
  private buildChatHistory(): ChatHistoryItem[] {
    const history: ChatHistoryItem[] = [];
    for (const m of this.messages) {
      if (m.kind !== 'text') continue;
      if (!m.text) continue;
      if (m.text.startsWith('[AI 暂时无法回复]')) continue;
      if (m.text === '正在思考…') continue;
      history.push({ role: m.role, content: m.text });
    }
    return history;
  }

  // P2.4：流结束后调用抽取端点，命中目标则追加确认卡（无目标静默）
  private maybeExtractGoal(): void {
    const history: ChatHistoryItem[] = this.buildChatHistory();
    let lastUserIdx: number = -1;
    for (let i: number = history.length - 1; i >= 0; i--) {
      if (history[i].role === 'user') {
        lastUserIdx = i;
        break;
      }
    }
    if (lastUserIdx < 0) return;
    const content: string = history[lastUserIdx].content;
    const prior: ChatHistoryItem[] = history.slice(0, lastUserIdx);
    const body: ExtractGoalReq = { content: content, history: prior, persona: this.persona };
    post<ExtractGoalResp>('/api/chat/extract-goal', body)
      .then((resp: ExtractGoalResp): void => {
        if (resp.goal) {
          this.appendGoalDraft(resp.goal);
        }
      })
      .catch((): void => {
        // 抽取失败（provider 不可用 / 无目标）不影响正常对话
      });
  }

  // P2.4：把抽取草稿渲染为确认卡消息
  private appendGoalDraft(draft: GoalDraftCreate): void {
    const steps: DraftStep[] = (draft.milestones ?? []).map(
      (mm: MilestoneInput): DraftStep => ({ text: mm.title, done: false })
    );
    const card: ChatMessage = {
      id: 'gd' + Date.now().toString(),
      role: 'ai',
      kind: 'goal_draft',
      draftTitle: draft.title,
      goalType: draft.type,
      polaris: draft.polaris,
      dueDays: draft.dueDays,
      steps: steps,
    };
    this.messages.push(card);
    this.messages = [...this.messages];
  }

  // P2.4：确认卡「存为目标」→ 落库 + 移除卡片
  private saveGoalDraft(m: ChatMessage): void {
    const draft: GoalDraftCreate = {
      title: m.draftTitle ?? '',
      type: m.goalType ?? 'short',
      polaris: m.polaris,
      milestones: (m.steps ?? []).map((s: DraftStep): MilestoneInput => ({ title: s.text })),
      dueDays: m.dueDays,
    };
    goalRepository.createGoal(draft)
      .then((): void => {
        // 聚焦刚保存的目标：让日检视卡片即时反映新目标（左滑滚动条由仓库订阅 seam 自动刷新）
        const len: number = this.goals.length;
        if (len > 0) {
          this.checkInIndex = len - 1;
        }
        this.dismissGoalDraft(m);
        promptAction.showToast({ message: '已存为星图目标' });
      })
      .catch((): void => {
        promptAction.showToast({ message: '保存失败，请重试' });
      });
  }

  // P2.4：确认卡「忽略」→ 仅移除卡片
  private dismissGoalDraft(m: ChatMessage): void {
    const idx: number = this.messages.findIndex((x: ChatMessage): boolean => x.id === m.id);
    if (idx >= 0) {
      this.messages.splice(idx, 1);
      this.messages = [...this.messages];
    }
  }

  // 删除意图识别：流结束后调用抽取端点，命中则返回目标标题；前端在本地目标中模糊匹配，
  // 命中唯一目标才弹二次确认卡（避免误删；未命中则静默，由 AI 文本回复兜底）。
  private maybeExtractDelete(): void {
    const history: ChatHistoryItem[] = this.buildChatHistory();
    let lastUserIdx: number = -1;
    for (let i: number = history.length - 1; i >= 0; i--) {
      if (history[i].role === 'user') {
        lastUserIdx = i;
        break;
      }
    }
    if (lastUserIdx < 0) return;
    const content: string = history[lastUserIdx].content;
    const prior: ChatHistoryItem[] = history.slice(0, lastUserIdx);
    const body: ExtractGoalReq = { content: content, history: prior, persona: this.persona };
    post<ExtractDeleteResp>('/api/chat/extract-delete', body)
      .then((resp: ExtractDeleteResp): void => {
        const title: string = resp.goal_title ?? '';
        if (title.length === 0) return;
        const matched: Goal | undefined = this.goals.find(
          (g: Goal): boolean => g.title.toLowerCase().includes(title.toLowerCase())
        );
        if (matched !== undefined) {
          this.appendDeleteIntent(matched.id, matched.title);
        }
      })
      .catch((): void => {
        // 删除意图识别失败不影响正常对话
      });
  }

  // 把匹配到的目标渲染为删除确认卡消息
  private appendDeleteIntent(id: string, title: string): void {
    const card: ChatMessage = {
      id: 'del' + Date.now().toString(),
      role: 'ai',
      kind: 'goal_delete',
      deleteGoalId: id,
      deleteTitle: title,
    };
    this.messages.push(card);
    this.messages = [...this.messages];
  }

  // 删除确认卡「删除」→ 调仓库硬删 + 移除卡片
  private confirmDeleteGoal(m: ChatMessage): void {
    const id: string = String(m.deleteGoalId ?? '');
    if (id.length === 0) {
      this.dismissDeleteCard(m);
      return;
    }
    goalRepository.deleteGoal(id)
      .then((): void => {
        // 删除后日检视聚焦索引可能越界（notify 已同步更新 this.goals），回退到末尾避免崩溃
        if (this.checkInIndex >= this.goals.length) {
          this.checkInIndex = Math.max(0, this.goals.length - 1);
        }
        this.dismissDeleteCard(m);
        promptAction.showToast({ message: '已删除目标' });
      })
      .catch((): void => {
        promptAction.showToast({ message: '删除失败，请重试' });
      });
  }

  // 删除确认卡「再想想」→ 仅移除卡片
  private dismissDeleteCard(m: ChatMessage): void {
    const idx: number = this.messages.findIndex((x: ChatMessage): boolean => x.id === m.id);
    if (idx >= 0) {
      this.messages.splice(idx, 1);
      this.messages = [...this.messages];
    }
  }
}
