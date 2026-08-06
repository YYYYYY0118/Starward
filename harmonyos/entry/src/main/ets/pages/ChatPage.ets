// 对话页（F1 创建 / F2 打开即达 / F4 纠偏 / 周检视 的统一入口，对齐手机版 2a/2c/2d/2e）
import { ChatMessage, Clarification, DraftStep, Goal, GoalDraftCreate, Health, KRItem, ActionItem, KRMilestone, KRMilestoneStatus, TodayStatus, TodayTask, CheckinDayStatus, CheckinDayGoal } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { healthColor, capsuleHealthColor, goalStatusText, formatDueDays, SUCCESS_GREEN, milestoneColor, krProgress, computePlanProgress } from '../utils/goalLogic';
import { goalRepository, RepoSnapshot, EMPTY_REPO_SNAPSHOT, mondayOfThisWeekIso } from '../data/GoalRepository';
import { post } from '../data/http';
import { onSessionExpired } from '../data/auth';
import { ChatSession, ChatHistoryItem, ChatSessionCallbacks } from '../chat/ChatSession';
import { promptAction } from '@kit.ArkUI';
import { KeyboardAware } from '../components/KeyboardAware';
import { MascotStar } from '../components/MascotStar';
import { preferences } from '@kit.ArkData';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { audio } from '@kit.AudioKit';
import { speechRecognizer } from '@kit.CoreSpeechKit';

// 历史打卡月历单元格（Popover 用）
interface CalendarCell {
  dayNum: number; // 0 表示留白格（非本月）
  dateStr: string; // YYYY-MM-DD，留白格为 ''
  isFuture: boolean; // 是否未来日（灰显）
  isToday: boolean;
  hasGoal: boolean; // 当日是否存在活跃目标（区分「无目标」与「有目标未打卡」）
  status: CheckinDayStatus; // 聚合状态（留白格恒 'none'）
}

// 历史月历 popup 显隐状态变更事件（ArkTS 10605040 禁内联对象类型，须具名 interface）
interface PopupStateEvent {
  isVisible: boolean;
}


// 对话请求/响应历史条目类型见 ../chat/ChatSession（已从该模块导入 ChatHistoryItem）。

// P2.2：SSE 事件结构见 ets/utils/SseParser.ets（SseEvent，由手写解析器产出）

// A0：能力聚合端点响应（单次往返返回目标草稿 + 删除意图；null 表示无产出）
interface CapabilitiesResp {
  drafts: GoalDraftCreate[] | null;
  intents: DeleteIntentItem[] | null;
  clarifications?: Clarification[];  // 草稿缺失槽位澄清清单（驱动可编辑表单标红必填）
}

// A0：删除意图条目（goalTitle 对齐后端 DeleteIntentOut.goal_title 的 camelCase 序列化）
interface DeleteIntentItem {
  goalTitle: string;
}

// A0：能力聚合端点请求体（禁用 object 无类型字面量，否则触发 10605038）
interface CapabilitiesReq {
  content: string;
  history: ChatHistoryItem[];
  persona: string;
  trigger: string;
  last_assistant?: string;   // 上一条 AI 回复（流结束后）：供后端判断主 LLM 是否仍在追问
}

// 语音识别 extraParams：禁用 Record<string,Object> 字面量（触发 10605038），用显式 interface 承接字面量；
// ArkTS 不支持索引签名（10605017），故 interface 不能带 [key:string]:Object；且禁 any/unknown（10605008），故赋给 Record<string,Object> 字段时不能用 `as unknown as`，
// 改用 `as Object as Record<string,Object>`（接口→Object 为上转合法；Object→Record 下转与 JSON.parse 先例同构，无需 unknown）
interface AsrEngineExtraParams {
  locate: string;
  recognizerMode: string;
}

interface AsrListenExtraParams {
  vadEnd: number;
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

// ===== P1 性能优化：高频 UI 状态下沉为独立子组件（自带定时器，仅自身子树重渲，不触发 ChatPage 整页重渲） =====

// 流式文本缓冲：@Observed 对象，ChatPage 持有一个稳定实例（引用不变），
// 流式期间只改 .text 属性 → 仅持有 @ObjectLink 的 StreamingText 气泡局部重渲，不触发 ChatPage.build() 与 ForEach 全量重算。
@Observed
class StreamBuffer {
  text: string = '';
}

// 正在流式的 AI 气泡文本：@ObjectLink 订阅父级 StreamBuffer，逐字累积只重绘本气泡。
@Component
struct StreamingText {
  @ObjectLink buf: StreamBuffer;
  @StorageLink('theme') theme: string = 'liquid';

  build(): void {
    Text(this.buf.text)
      .fontSize(15)
      .fontColor(themeTokens(this.theme).textPrimary)
      .lineHeight(24)
      .width('100%')
      .copyOption(CopyOptions.InApp)
  }
}

// loading 三点：自带 genTimer(260ms) 驱动跳动，仅自身子树重渲；
// hidden(@Link 来自 ChatPage.pageHidden) 为真时暂停定时器，消除隐藏页空转（P2 语义）。
@Component
struct ThreeDotLoading {
  @Link @Watch('onHidden') hidden: boolean;
  @State gd0: number = 0;
  @State gd1: number = 0;
  @State gd2: number = 0;
  @State genPhase: number = 0;
  private genTimer: number = -1;
  @StorageLink('theme') theme: string = 'liquid';

  aboutToAppear(): void { this.startTimer(); }
  aboutToDisappear(): void { this.stopTimer(); }
  private onHidden(): void {
    if (this.hidden) { this.stopTimer(); } else { this.startTimer(); }
  }
  private startTimer(): void {
    if (this.genTimer !== -1) { return; }
    this.genPhase = 0;
    this.genTimer = setInterval((): void => {
      this.gd0 = (this.genPhase % 3 === 0) ? -5 : 0;
      this.gd1 = (this.genPhase % 3 === 1) ? -5 : 0;
      this.gd2 = (this.genPhase % 3 === 2) ? -5 : 0;
      this.genPhase = (this.genPhase + 1) % 3;
    }, 260);
  }
  private stopTimer(): void {
    if (this.genTimer !== -1) { clearInterval(this.genTimer); this.genTimer = -1; }
  }
  build(): void {
    Row({ space: 5 }) {
      Text('•').fontSize(13).fontColor(themeTokens(this.theme).textTertiary).translate({ y: this.gd0 }).animation({ duration: 240, curve: Curve.EaseInOut })
      Text('•').fontSize(13).fontColor(themeTokens(this.theme).textTertiary).translate({ y: this.gd1 }).animation({ duration: 240, curve: Curve.EaseInOut })
      Text('•').fontSize(13).fontColor(themeTokens(this.theme).textTertiary).translate({ y: this.gd2 }).animation({ duration: 240, curve: Curve.EaseInOut })
    }
  }
}

// 目标卡片骨架屏：自带 skeletonTimer(520ms) 驱动 shimmer，仅自身子树重渲；hidden 时暂停。
@Component
struct GoalSkeleton {
  @Link @Watch('onHidden') hidden: boolean;
  @State skeletonOn: boolean = false;
  private skeletonTimer: number = -1;
  @StorageLink('theme') theme: string = 'liquid';

  aboutToAppear(): void { this.startTimer(); }
  aboutToDisappear(): void { this.stopTimer(); }
  private onHidden(): void {
    if (this.hidden) { this.stopTimer(); } else { this.startTimer(); }
  }
  private startTimer(): void {
    if (this.skeletonTimer !== -1) { return; }
    this.skeletonOn = false;
    this.skeletonTimer = setInterval((): void => { this.skeletonOn = !this.skeletonOn; }, 520);
  }
  private stopTimer(): void {
    if (this.skeletonTimer !== -1) { clearInterval(this.skeletonTimer); this.skeletonTimer = -1; }
  }
  @Builder skelBar(w: number, h: number): void {
    Column()
      .width(`${w * 100}%`)
      .height(h)
      .borderRadius(6)
      .backgroundColor(themeTokens(this.theme).textTertiary)
      .opacity(this.skeletonOn ? 1 : 0.4)
      .animation({ duration: 520, curve: Curve.EaseInOut })
      .margin({ bottom: 10 })
  }
  @Builder skelKr(): void {
    Row({ space: 10 }) {
      Column().width(14).height(14).borderRadius(7).backgroundColor(themeTokens(this.theme).textTertiary)
        .opacity(this.skeletonOn ? 1 : 0.4).animation({ duration: 520, curve: Curve.EaseInOut })
      Column({ space: 6 }) {
        this.skelBar(0.78, 12)
        this.skelBar(0.58, 12)
      }
      .layoutWeight(1)
    }
    .width('100%')
    .padding({ top: 8, bottom: 8 })
  }
  @Builder skelBtn(): void {
    Column().width(84).height(34).borderRadius(10).backgroundColor(themeTokens(this.theme).textTertiary)
      .opacity(this.skeletonOn ? 1 : 0.4).animation({ duration: 520, curve: Curve.EaseInOut })
  }
  build(): void {
    Column() {
      Row() {
        Text('目标生成中…').fontSize(14).fontColor(themeTokens(this.theme).textSecondary)
        Blank()
        ThreeDotLoading({ hidden: this.hidden })
      }
      .width('100%')
      .padding({ bottom: 12 })
      Column() {
        this.skelBar(0.9, 18)
        this.skelBar(0.66, 13)
        this.skelKr()
        this.skelKr()
        this.skelKr()
        Row({ space: 12 }) {
          this.skelBtn()
          this.skelBtn()
        }
        .margin({ top: 16 })
      }
      .width('100%')
      .padding(16)
      .backgroundColor(themeTokens(this.theme).cardBg)
      .borderRadius(16)
      .border({ width: 1, color: themeTokens(this.theme).inputBorder })
    }
    .width('100%')
    .padding({ left: 12, right: 8 })
  }
}

// 顶部时间标签：自带 dateTimer(60s)，仅自身子树重渲；hidden 时暂停。
@Component
struct TimeLabel {
  @Link @Watch('onHidden') hidden: boolean;
  @State dateTimeStr: string = '';
  private dateTimer: number = -1;
  @StorageLink('theme') theme: string = 'liquid';

  aboutToAppear(): void { this.updateTime(); this.startTimer(); }
  aboutToDisappear(): void { this.stopTimer(); }
  private onHidden(): void {
    if (this.hidden) { this.stopTimer(); } else { this.startTimer(); }
  }
  private startTimer(): void {
    if (this.dateTimer !== -1) { return; }
    this.dateTimer = setInterval((): void => { this.updateTime(); }, 60000);
  }
  private stopTimer(): void {
    if (this.dateTimer !== -1) { clearInterval(this.dateTimer); this.dateTimer = -1; }
  }
  private updateTime(): void {
    const d = new Date();
    const mm = (d.getMonth() + 1).toString().padStart(2, '0');
    const dd = d.getDate().toString().padStart(2, '0');
    const w = ['周日', '周一', '周二', '周三', '周四', '周五', '周六'][d.getDay()];
    const hh = d.getHours().toString().padStart(2, '0');
    const min = d.getMinutes().toString().padStart(2, '0');
    this.dateTimeStr = `${mm}·${dd} ${w} · ${hh}:${min}`;
  }
  build(): void {
    Text(this.dateTimeStr)
      .fontSize(12)
      .fontColor(themeTokens(this.theme).textTertiary)
  }
}

// 顶部状态轮播卡：自带 statusTimer(3s) 轮播计划状态，仅自身子树重渲；hidden 时暂停。
@Component
struct StatusCarousel {
  @Link @Watch('onHidden') hidden: boolean;
  @State statusIndex: number = 0;
  private statusTimer: number = -1;
  @StorageLink('theme') theme: string = 'liquid';
  @StorageLink('repoSnapshot') snapshot: RepoSnapshot = EMPTY_REPO_SNAPSHOT;

  aboutToAppear(): void { this.startTimer(); }
  aboutToDisappear(): void { this.stopTimer(); }
  private onHidden(): void {
    if (this.hidden) { this.stopTimer(); } else { this.startTimer(); }
  }
  private startTimer(): void {
    if (this.statusTimer !== -1) { return; }
    this.statusTimer = setInterval((): void => { this.nextStatus(); }, 3000);
  }
  private stopTimer(): void {
    if (this.statusTimer !== -1) { clearInterval(this.statusTimer); this.statusTimer = -1; }
  }
  private nextStatus(): void {
    const len: number = this.snapshot.goals.length;
    if (len === 0) { return; }
    this.statusIndex = (this.statusIndex + 1) % len;
  }
  private statusGoal(): Goal | undefined {
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
    if (goals.length === 0) { return undefined; }
    return goals[this.statusIndex % goals.length];
  }
  private statusHealth(): Health {
    return this.statusGoal()?.health ?? 'green';
  }
  private statusText(): string {
    const g: Goal | undefined = this.statusGoal();
    return g ? goalStatusText(g) : '暂无计划';
  }
  build(): void {
    Row() {
      Row({ space: 10 }) {
        Circle().width(8).height(8).fill(capsuleHealthColor(this.statusHealth()))
        Text(this.statusText()).fontSize(14).fontColor(themeTokens(this.theme).textPrimary)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.MARQUEE })
        Text('›').fontSize(16).fontColor(themeTokens(this.theme).textTertiary)
      }
      .width('100%')
      .padding({ left: 14, right: 14, top: 12, bottom: 12 })
      .backgroundColor(themeTokens(this.theme).isDark ? themeTokens(this.theme).cardBg : themeTokens(this.theme).statusCardBg)
      .border({ width: themeTokens(this.theme).isDark ? 0 : 0.5, color: themeTokens(this.theme).statusCardBorder })
      .borderRadius(uiTokens.cardRadius)
      .alignItems(VerticalAlign.Center)
      .onClick(() => { this.nextStatus(); })
    }
    .width('100%')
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
  @State checkInIndex: number = 0; // 今日打卡卡片当前展示的计划索引（指向 checkInOrder 显示位次）
  // 日检视卡片显示顺序：未打卡目标自然索引在前、已打卡在后（方案 Y 纯打卡：优先展示未打卡）
  @State checkInOrder: number[] = [];
  // 日检视级联进度（Task#100）：去三按钮，改 KR→m 级联 + 滑块
  @State selectedKrIdx: number = 0;       // 当前选中的 KR 索引
  @State selectedMilestoneIdx: number = 0; // 当前选中的里程碑 m 索引；-1 表示 KR 级（该 KR 无 m）
  @State sliderValue: number = 0;          // 滑块当前值 0-100
  @State checkInInited: boolean = false;   // 日检视级联是否已首次初始化（bootstrap 异步，数据就绪后 reset 一次）
  // 级联选择下拉面板（合并 KR/m 为单入口，减小卡片占用）
  @State pickerOpen: boolean = false;      // 下拉面板显隐
  @State pickerStep: string = 'kr';        // 面板当前步：'kr' 选关键结果 | 'm' 选里程碑
  // 方案 Y（纯打卡）：当天所有目标都打卡后，日检视卡自动折叠为小结条；点按可重新展开
  @State checkInCollapsed: boolean = false;
  // 账户级连续绿日（后端反推）：经 @State 显式回流，避免「行内读非响应式 repository 方法」在异步回填后不重渲
  @State accountStreak: number = 0;
  // 历史打卡月历（方案 Y 历史视图）：点顶部圆点条弹出 Popover 月历
  @State calendarYear: number = new Date().getFullYear();
  @State calendarMonth: number = new Date().getMonth() + 1; // 1-12
  @State calendarMode: 'month' | 'year' = 'month';
  @State calendarSelectedDate: string = ''; // 点选某天看明细（YYYY-MM-DD）
  @State calendarPopupShow: boolean = false; // 历史月历浮层显隐（bindPopup 控制，mask 关闭）
  @State calendarCells: CalendarCell[] = []; // 月历单元格（显式 State，切月/历史回库时整体换新引用强制重渲）
  @State calendarVersion: number = 0; // 强制 Grid/ForEach 重建的版本计数器（popup 内嵌套 ForEach 键复用导致不刷新，见 ArkUI FAQ 场景3）
  // 选中日明细：点选时同步从仓库拷贝进 @State，明细纯 State 驱动；
  // 规避「popup 内裸 @Builder 紧跟 keyed Grid 兄弟」+ 外部仓库非响应式读取 → 内部 if 不重算 → 整段不显示。
  @State calendarDayTitle: string = '';
  @State calendarDayGoals: CheckinDayGoal[] = [];
  // ⑨ 应用级快照：仓库独占写，本页经 @StorageLink 单向读（I6）；todayStatusVersion 替代 checkInTick hack
  @StorageLink('repoSnapshot') @Watch('onSnapshotChange')
  snapshot: RepoSnapshot = EMPTY_REPO_SNAPSHOT;
  @State retryUserText: string = ''; // P2.3：流式中断时保存用户输入，供重试复用
  @State retryId: string = '';       // P2.3：中断消息的 id，非空时渲染重试提示条
  @State isVoiceRecording: boolean = false; // 语音听写进行中：控制输入框声波动画与录音态 UI
  @State voicePressed: boolean = false;     // 用户是否正按住麦克风（按压式录音意图）；与 isVoiceRecording 分离，因 ASR 引擎就绪有延迟
  private voiceAborted: boolean = false;     // 用户在引擎/权限就绪前松手，本次录音应放弃
  // 按钮/麦克风高亮态：录音中或正按住（引擎就绪有延迟，按住即应给红底反馈）
  get voiceActive(): boolean {
    return this.isVoiceRecording || this.voicePressed;
  }
  @State voiceInputBuffer: string = ''; // 语音识别实时结果缓冲：回调里逐步覆盖输入框文案
  @State isGoalGenerating: boolean = false; // 目标卡片生成中：顶部三点 loading + 禁言输入
  // 方案 1：主流式合并意图时，后端在流内直接下发的编排结果（drafts/intents 等）。
  // 非 @State：仅跨回调传递，不驱动 UI 重绘；finishStream 据此直接渲染、跳过旧第二轮 HTTP。
  pendingCapabilities: CapabilitiesResp | null = null;
  // P1：loading 三点(gd*/genTimer) 与骨架屏(skeletonOn/skeletonTimer) 已下沉到 ThreeDotLoading/GoalSkeleton 子组件
  @State showSkeleton: boolean = false;   // 是否渲染骨架屏：仅「确认要出卡」时为真（闲聊/澄清不出卡不渲染）
  private messageScroller: Scroller = new Scroller(); // 消息列表滚动控制器：发送消息 / AI 流式回复后滚到底部
  @State showJumpBtn: boolean = false;   // 上滑超过一屏时显示「回到底部」悬浮按钮
  @State scrollViewportH: number = 0;   // 消息区可视高度(vp)，用于判定「离底是否超过一屏」
  private maxScrollY: number = 0;       // 已观测到的最大滚动偏移（贴底位置），用于计算离底距离
  private firstScrollSettled: boolean = false; // 首次进入的自动滚底是否完成；完成前强制隐藏回底按钮，避免加载/滚底过程闪现箭头
  @State streamingId: string = '';        // 当前正在流式渲染的 AI 消息 id；气泡据此绑定 streamingText（简单 @State 在 dataReceive 回调里已验证可实时刷 UI，绕开“数组元素替换在异步回调不刷”的坑）
  @StorageLink('chatClearedSignal') @Watch('onChatCleared') chatClearedSignal: number = 0; // 跨页信号：SettingsPage 清空会话后同步重置本页内存 messages
  @State streamBuf: StreamBuffer = new StreamBuffer();   // P1 流式缓冲：@Observed 对象，引用稳定；.text 变更只触发 StreamingText 气泡局部重渲
  @State pageHidden: boolean = false;                    // P2 隐藏页标记：onPageHide/onPageShow 切换，经 @Link 传给各子组件暂停其内部定时器
  private inputController: TextInputController = new TextInputController(); // 输入框控制器：发送后 stopEditing 收起键盘
  @State statusBarH: number = 0;     // 顶部状态栏高度(vp)；全屏沉浸下用于把顶部 pill 下移到状态栏正下方（由 KeyboardAware @Link 回传）
  @State keyboardActive: boolean = false; // 键盘是否弹起（由 KeyboardAware 回传）：弹起时隐藏全屏居中空状态插画，避免与上移的输入区重叠遮挡
  @State @Watch('onKbHeightChange') keyboardH: number = 0; // 键盘抬升高度(vp，由 KeyboardAware 回传)：给消息列表加等量底部内边距，使焦点输入框不被键盘遮挡
  private chatPref: preferences.Preferences | undefined = undefined; // P2.1：消息持久化（preferences 落盘）
  private suppressCollapse: boolean = false; // 点击用户消息气泡时设 true，阻止冒泡到 Scroll 的 collapseKeyboard（ArkUI ClickEvent 无 stopPropagation）
  private asrEngine: speechRecognizer.SpeechRecognitionEngine | undefined = undefined;
  private audioCapturer: audio.AudioCapturer | undefined = undefined;
  private voiceSessionId: string = '';
  private asrEngineReady: boolean = false;
  private audioCapturerReady: boolean = false;
  private voiceRecognizerMode: string = 'short';
  private voiceBaseText: string = ''; // 开始听写前输入框已有文本：识别结果以此为基础拼接，避免覆盖用户已输入内容

  aboutToAppear(): void {
    // 键盘避让已收口到 KeyboardAware 组件（包住底部输入区）；顶部状态栏高度由其 @Link 回传，
    // 本页不再直接监听窗口 / 键盘事件。
    // P1：时间/状态轮播定时器已下沉到 TimeLabel/StatusCarousel 子组件（各自 aboutToAppear 启动）
    // ⑨ 数据经 @StorageLink('repoSnapshot') 响应式驱动（goals + todayStatusVersion），无需手动 subscribe
    // P2.1：加载持久化的聊天记录（切 Tab/重进不丢）
    const ctx: common.Context = getContext(this) as common.Context;
    preferences.getPreferences(ctx, 'starward')
      .then((pref: preferences.Preferences) => {
        this.chatPref = pref;
        const raw: string = pref.getSync('chat_messages', '[]') as string;
        if (raw.length > 2) {
        const parsed: ChatMessage[] = JSON.parse(raw) as ChatMessage[];
        const cleaned: ChatMessage[] = parsed;
        if (cleaned.length > 0) {
          this.messages = cleaned;
          // 首次加载历史消息后滚到底部（延迟一帧等 Scroll layout 完成）
          setTimeout(() => { this.scrollToBottom(); }, 50);
        }
        }
      })
      .catch(() => {
        // 首次无数据或读取失败：忽略
      });
      // 兜底：首次进入后延迟解除「加载期隐藏」锁。覆盖短列表已贴底（onScrollEdge 不触发）的场景；
      // maxScrollY 由 onScroll 的 Math.max 维护，不必在此读取，避免动画收尾帧竞争与过冲污染。
      // 窗口长度需 > 滚底动画时长，800ms 足够覆盖长列表。
      setTimeout((): void => {
        // 兜底：首次进入后延迟解除「加载期隐藏」锁。覆盖 scrollEdge 平滑动画收尾帧竞争，
        // 以及短列表已贴底（onScrollEdge 不触发）的场景；解除时同步真实底部偏移，避免阈值误判。
        // 窗口长度需 > 滚底动画时长，800ms 足够覆盖长列表。
        this.firstScrollSettled = true;
        this.maxScrollY = this.messageScroller.currentOffset().yOffset;
        this.showJumpBtn = false;
      }, 800);

    // 兜底初始化：仓库 init 的两帧快照在 EntryAbility.onCreate 已发布完，早于本页 @StorageLink 订阅，
    // @Watch 不回放初始值 → onSnapshotChange 可能从不触发（打开时不折叠、且每次点选项都被误当成「首次」重置索引）。
    // 这里在 aboutToAppear 手动跑一次，保证「打开时数据就绪即算首次折叠/排序」必定执行（与 @Watch 双保险，checkInInited 防重入）。
    this.onSnapshotChange();
  }

  // SettingsPage.clearAllData 清空本地偏好(chat_messages='[]')后，经 AppStorage 信号触发本回调，
  // 把内存 messages 同步置空。否则 Tab 常驻、aboutToAppear 不重跑，本页 messages 仍残留旧记录，
  // 下次发消息会把旧内容当 history 发给后端（与「清空」预期不符）。流式进行中不打断。
  onChatCleared(): void {
    if (this.streamingId !== '') {
      return;
    }
    this.messages = [];
  }

  aboutToDisappear(): void {
    // P1：dateTimer/statusTimer/genTimer/skeletonTimer 已下沉到 TimeLabel/StatusCarousel/ThreeDotLoading/GoalSkeleton
    // 子组件，各自 aboutToDisappear 自行清理；本页只负责语音资源释放。
    this.stopVoiceInput(false);
    this.releaseVoiceResources();
  }

  // P2：隐藏页标记。各高频子组件（TimeLabel/StatusCarousel/ThreeDotLoading/GoalSkeleton）经 @Link 接收，
  // hidden 变 true 即暂停其内部定时器，消除后台空转（与 P1 子组件化配合）。
  onPageHide(): void {
    this.pageHidden = true;
  }

  onPageShow(): void {
    this.pageHidden = false;
  }

  // 发送后收起键盘：KeyboardAware 已接管键盘避让（KeyboardAvoidMode.NONE），无系统自动收起；
  // 用输入框控制器 stopEditing 关闭编辑态并收起键盘；keyboardHeightChange 回调会把输入区平滑落回 12vp。
  private collapseKeyboard(): void {
    this.inputController.stopEditing();
  }

  // P1：rotateStatus / updateTime / statusGoal / statusHealth / statusText 已随状态轮播/时间标签
  // 下沉到 StatusCarousel / TimeLabel 子组件（各自持有 statusIndex/dateTimeStr），本页不再保留这些字段与方法。

  // 首次数据就绪时初始化级联选中与滑块（bootstrap 异步，aboutToAppear 时可能尚无数据）
  // 并显示顺序（未打卡优先）/ 默认折叠判定（方案 Y 纯打卡：当天全部已打卡则默认折叠）
  onSnapshotChange(): void {
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
    if (goals.length === 0) {
      return;
    }
    if (!this.checkInInited) {
      // 今日状态尚未加载（version<0）时暂缓，避免按空状态误判折叠/排序
      if (this.snapshot.todayStatusVersion < 0) {
        return;
      }
      this.checkInInited = true;
      this.rebuildCheckInOrder();
      this.checkInIndex = 0; // 显示顺序已未打卡优先，0 即首个未打卡目标
      // 首次打开：仅当所有目标都是「完成态」(done) 才直接收起；partial/skipped 视为未达成 → 展开
      this.checkInCollapsed = this.allCheckInDoneToday();
      this.resetCheckInSelection();
      // 拉取本周打卡历史（回填 _history + 后端反推的 accountStreak）；此前该方法是死代码，
      // 导致每周圆点与 top-right「连续天数」在打开时都拿不到数据。此处数据就绪时拉一次即可。
      this.refreshWeekCheckinHistory();
      return;
    }
    // 已初始化：仅当目标数量变化（增删）时重建显示顺序并夹断索引，避免滑动中乱序跳动
    if (this.checkInOrder.length !== goals.length) {
      this.rebuildCheckInOrder();
      if (this.checkInIndex >= goals.length) {
        this.checkInIndex = Math.max(0, goals.length - 1);
        this.resetCheckInSelection();
      }
    }
  }

  // 重建日检视卡片显示顺序：未打卡目标（todayStatus==='none'）排在前，已打卡排在后（自然序稳定）
  rebuildCheckInOrder(): void {
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
    const unchecked: number[] = [];
    const checked: number[] = [];
    for (let i: number = 0; i < goals.length; i++) {
      if (this.currentTodayStatus(goals[i].id) === 'none') {
        unchecked.push(i);
      } else {
        checked.push(i);
      }
    }
    this.checkInOrder = unchecked.concat(checked);
  }

  // 切换目标/首次就绪时重置级联选中并同步滑块到当前选中节点
  resetCheckInSelection(): void {
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
    if (goals.length === 0) {
      this.selectedKrIdx = 0;
      this.selectedMilestoneIdx = -1;
      this.sliderValue = 0;
      return;
    }
    this.selectedKrIdx = 0;
    const g: Goal = this.getCheckInGoal();
    const krs: KRItem[] = g.krs ?? [];
    const firstKr: KRItem | undefined = krs.length > 0 ? krs[0] : undefined;
    // 选中 KR 无 m → milestoneIdx=-1（KR 级）；有 m → 0（第一个 m）
    const hasM: boolean = !!(firstKr && firstKr.milestones && firstKr.milestones.length > 0);
    this.selectedMilestoneIdx = hasM ? 0 : -1;
    this.sliderValue = this.currentProgressBaseline();
  }

  // 当前级联选中节点的进度基线（驱动滑块初始值）
  currentProgressBaseline(): number {
    const g: Goal = this.getCheckInGoal();
    if (g.type === 'long' && g.krs && g.krs.length > 0) {
      const kr: KRItem = g.krs[this.selectedKrIdx] ?? g.krs[0];
      if (this.selectedMilestoneIdx >= 0 && kr.milestones && this.selectedMilestoneIdx < kr.milestones.length) {
        const m: KRMilestone = kr.milestones[this.selectedMilestoneIdx];
        if (typeof m.progress === 'number') {
          return m.progress;
        }
        const s: KRMilestoneStatus = m.status ?? 'todo';
        if (s === 'done') {
          return 100;
        }
        if (s === 'active') {
          return 50;
        }
        return 0;
      }
      return krProgress(kr); // KR 级（无 m 或量化型）
    }
    return computePlanProgress(g); // 短期目标
  }

  // 是否叶子 m 模式（滑块直接写 m.progress；否则 KR 级/短期目标仅本地+打卡）
  isLeafMilestoneMode(): boolean {
    const g: Goal = this.getCheckInGoal();
    if (g.type !== 'long' || !g.krs || g.krs.length === 0) {
      return false;
    }
    const kr: KRItem = g.krs[this.selectedKrIdx] ?? g.krs[0];
    return this.selectedMilestoneIdx >= 0 && !!kr.milestones && this.selectedMilestoneIdx < kr.milestones.length;
  }

  // 选 KR：重置 m 为第一个（或-1），同步滑块
  selectKr(idx: number): void {
    const g: Goal = this.getCheckInGoal();
    const krs: KRItem[] = g.krs ?? [];
    if (idx < 0 || idx >= krs.length) {
      return;
    }
    this.selectedKrIdx = idx;
    const kr: KRItem = krs[idx];
    const hasM: boolean = !!(kr.milestones && kr.milestones.length > 0);
    this.selectedMilestoneIdx = hasM ? 0 : -1;
    this.sliderValue = this.currentProgressBaseline();
  }

  // 选 m：同步滑块到该 m 进度
  selectMilestone(idx: number): void {
    const g: Goal = this.getCheckInGoal();
    const krs: KRItem[] = g.krs ?? [];
    const kr: KRItem | undefined = krs[this.selectedKrIdx];
    if (!kr || !kr.milestones || idx < 0 || idx >= kr.milestones.length) {
      return;
    }
    this.selectedMilestoneIdx = idx;
    this.sliderValue = this.currentProgressBaseline();
  }

  // 滑块 onChange 统一处理：写入选中节点 + 标今日打卡成功（桥接连续天数/周打卡点）
  // 用户决策：进度有增长即打卡成功 → >0 视为完成，连续天数/周打卡点联动
  onProgressSliderChange(value: number): void {
    const clamped: number = Math.max(0, Math.min(100, Math.round(value)));
    this.sliderValue = clamped;
    const gid: string = this.getCheckInGoal().id;
    if (this.isLeafMilestoneMode()) {
      goalRepository.setMilestoneProgress(gid, this.selectedKrIdx, this.selectedMilestoneIdx, clamped);
    }
    // KR 级 / 短期目标：Task#100 仅本地 sliderValue + 标打卡；Task#101 落 ProgressRecord
    if (clamped > 0) {
      this.setTodayStatus(gid, 'done');
    }
  }

  // 短期目标行动勾选：翻转 done + 标打卡
  onToggleAction(actionIdx: number): void {
    const gid: string = this.getCheckInGoal().id;
    goalRepository.toggleAction(gid, actionIdx);
    this.setTodayStatus(gid, 'done');
  }

  // ===== 级联选择下拉面板（合并 KR/m 单入口，Task#110）=====
  // 入口按钮显示的当前选中标签：「KR标题」或「KR标题 · m标题」
  currentSelectionLabel(): string {
    const krs: KRItem[] = this.getCheckInKrs();
    if (krs.length === 0) {
      return '目标进度';
    }
    const kr: KRItem = krs[this.selectedKrIdx] ?? krs[0];
    if (this.selectedMilestoneIdx >= 0 && kr.milestones && this.selectedMilestoneIdx < kr.milestones.length) {
      const m: KRMilestone = kr.milestones[this.selectedMilestoneIdx];
      return `${kr.title} · ${m.title}`;
    }
    return kr.title;
  }

  // 入口按钮点击：展开/收起下拉面板（展开时回到 KR 步）
  togglePicker(): void {
    if (this.pickerOpen) {
      this.pickerOpen = false;
    } else {
      this.pickerStep = 'kr';
      this.pickerOpen = true;
    }
  }

  // 面板内选 KR：复用 selectKr 同步选中与滑块；该 KR 有 m → 切到 m 步，无 m → 收起
  pickKr(idx: number): void {
    this.selectKr(idx);
    if (this.currentKrHasMilestones()) {
      this.pickerStep = 'm';
    } else {
      this.pickerOpen = false;
    }
  }

  // 面板内选 m：复用 selectMilestone 同步；选完收起
  pickMilestone(idx: number): void {
    this.selectMilestone(idx);
    this.pickerOpen = false;
  }

  // ===== checkInCard 级联 UI 辅助（@Builder 内禁 const/let，数据经方法外提）=====
  getCheckInKrs(): KRItem[] {
    return this.getCheckInGoal().krs ?? [];
  }

  getCheckInActions(): ActionItem[] {
    return this.getCheckInGoal().actions ?? [];
  }

  isLongGoalWithKrs(): boolean {
    const g: Goal = this.getCheckInGoal();
    return g.type === 'long' && !!g.krs && g.krs.length > 0;
  }

  currentKrHasMilestones(): boolean {
    if (!this.isLongGoalWithKrs()) {
      return false;
    }
    const krs: KRItem[] = this.getCheckInKrs();
    const kr: KRItem = krs[this.selectedKrIdx] ?? krs[0];
    return !!kr.milestones && kr.milestones.length > 0;
  }

  currentKrMilestones(): KRMilestone[] {
    const krs: KRItem[] = this.getCheckInKrs();
    if (krs.length === 0) {
      return [];
    }
    const kr: KRItem = krs[this.selectedKrIdx] ?? krs[0];
    return kr.milestones ?? [];
  }

  // 浮层级联选择器（局部 Stack + 绝对定位浮层，不占布局空间/不撑开卡片；先 KR → 选中切 m 带「‹ 返回」，选中即收起）
  // 不用 bindMenu：其 content 不支持 @State 动态切换，选 KR 后 pickerStep 变化会被 ArkUI 关掉 menu
  // @Builder 内禁 const/let，数据经 getCheckInKrs/currentKrMilestones 方法外提
  @Builder pickerDropdownBuilder() {
    Column({ space: 0 }) {
      // 标题行（m 步带返回 KR）
      Row({ space: 10 }) {
        if (this.pickerStep === 'm') {
          Text('‹ 返回')
            .fontSize(13)
            .fontColor(uiTokens.accentGold)
            .onClick(() => { this.pickerStep = 'kr'; })
        }
        Text(this.pickerStep === 'kr' ? '选择关键结果' : '选择里程碑')
          .fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)
          .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 14, right: 14, bottom: 8 })

      // 列表区（限高滚动，避免选项多撑太高）
      Scroll() {
        Column({ space: 4 }) {
          if (this.pickerStep === 'kr') {
            ForEach(this.getCheckInKrs(), (kr: KRItem, idx: number) => {
              Row({ space: 10 }) {
                Text(kr.title)
                  .fontSize(14)
                  .fontColor(this.selectedKrIdx === idx ? uiTokens.accentGold : themeTokens(this.theme).textInk)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.selectedKrIdx === idx) {
                  Text('✓')
                    .fontSize(14)
                    .fontColor(uiTokens.accentGold)
                }
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 10, bottom: 10 })
              .backgroundColor(this.selectedKrIdx === idx ? themeTokens(this.theme).optionBtnBg : 'rgba(0,0,0,0)')
              .borderRadius(10)
              .onClick(() => { this.pickKr(idx); })
            }, (kr: KRItem, idx: number) => 'kr' + idx.toString())
          } else {
            ForEach(this.currentKrMilestones(), (m: KRMilestone, idx: number) => {
              Row({ space: 10 }) {
                Text(m.title)
                  .fontSize(14)
                  .fontColor(this.selectedMilestoneIdx === idx ? uiTokens.accentGold : themeTokens(this.theme).textInk)
                  .layoutWeight(1)
                  .maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                if (this.selectedMilestoneIdx === idx) {
                  Text('✓')
                    .fontSize(14)
                    .fontColor(uiTokens.accentGold)
                }
              }
              .width('100%')
              .padding({ left: 14, right: 14, top: 10, bottom: 10 })
              .backgroundColor(this.selectedMilestoneIdx === idx ? themeTokens(this.theme).optionBtnBg : 'rgba(0,0,0,0)')
              .borderRadius(10)
              .onClick(() => { this.pickMilestone(idx); })
            }, (m: KRMilestone, idx: number) => 'm' + idx.toString())
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .constraintSize({ maxHeight: 220 })
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .backgroundColor(themeTokens(this.theme).cardBg)
    .borderRadius(uiTokens.pillRadius)
    .border({
      width: 0.5,
      color: themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight
    })
    // 绝对定位浮在入口正下方：position 脱离文档流→不撑高卡片；zIndex 置顶盖住下方滑块
    .position({ x: 0, y: '100%' })
    .zIndex(100)
    .shadow({ radius: 16, color: 'rgba(0,0,0,0.18)' })
  }

  // 读取某计划的今日打卡状态（源真相在仓库；todayStatusVersion 仅用于建立响应式依赖）
  currentTodayStatus(gid: string): TodayStatus {
    // ⑨ 依赖 snapshot.todayStatusVersion：仓库经 publishSnapshot 刷新后，本页重渲染并从此重读仓库
    if (this.snapshot.todayStatusVersion < 0) {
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
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
    if (goals.length === 0) {
      return goals[0];
    }
    const order: number[] = this.checkInOrder;
    // 显示顺序已就绪（长度与 goals 一致）则用排列取目标；否则回退自然序，避免空集/长度错配闪退
    if (order.length === goals.length) {
      const pos: number = order[this.checkInIndex % order.length] ?? (this.checkInIndex % goals.length);
      return goals[pos] ?? goals[0];
    }
    return goals[this.checkInIndex % goals.length] ?? goals[0];
  }

  // 日检视卡片 Swiper 的显示顺序（带回退）：今日状态未就绪、checkInOrder 尚未初始化时，
  // 退回自然序 0..n-1，避免 Swiper 渲染 0 页导致卡片空白（原单卡片版 getCheckInGoal 有同级保护）
  checkInDisplayOrder(): number[] {
    const n: number = this.snapshot.goals.length;
    if (this.checkInOrder.length === n) {
      return this.checkInOrder;
    }
    const fallback: number[] = [];
    for (let i: number = 0; i < n; i++) {
      fallback.push(i);
    }
    return fallback;
  }

  // 日检视 Swiper 每页取目标/今日任务（@Builder 内禁 const，经方法外提，避免在 ForEach 生成器里声明 const 触发 10905209）
  checkInGoalAt(goalPos: number): Goal {
    return this.snapshot.goals[goalPos];
  }

  checkInTaskAt(goalPos: number): TodayTask | undefined {
    return this.snapshot.goals[goalPos]?.todayTask;
  }

  // 是否存在目标（空数据兜底用：避免 getCheckInGoal() 在 Http 空数据时返回 undefined 触发崩溃）
  hasGoals(): boolean {
    return this.snapshot.goals.length > 0;
  }

  // 是否存在多个目标（日检视卡片需上下切换时才显示切换控件）
  hasMultiGoals(): boolean {
    return this.snapshot.goals.length > 1;
  }

  // 当前打卡计划的今日任务
  getCheckInTask(): TodayTask | undefined {
    return this.getCheckInGoal()?.todayTask;
  }

  // 方案 Y（纯打卡）：当天所有目标今日都已打卡（status != 'none'）则视为"今日已检视"
  allCheckInCountedToday(): boolean {
    const goals = this.snapshot.goals;
    if (goals.length === 0) {
      return false;
    }
    for (let i: number = 0; i < goals.length; i++) {
      if (this.currentTodayStatus(goals[i].id) === 'none') {
        return false;
      }
    }
    return true;
  }

  // 当天所有目标今日都"完成"（status == 'done'）则视为当天打卡完成 → 点亮本周圆圈
  allCheckInDoneToday(): boolean {
    const goals = this.snapshot.goals;
    if (goals.length === 0) {
      return false;
    }
    for (let i: number = 0; i < goals.length; i++) {
      if (this.currentTodayStatus(goals[i].id) !== 'done') {
        return false;
      }
    }
    return true;
  }

  // 日检视三按钮点击——纯打卡状态标记（不关联进度）。打卡后仅当当天所有目标都「完成」(done) 才自动折叠日检视卡；
  // partial/skipped 不算完成，保持展开（与首次打开口径一致：必须是全部完成才收起）
  onCheckInOptionTap(optIdx: number, gid: string): void {
    const status: TodayStatus = this.optionStatus(optIdx);
    this.setTodayStatus(gid, status);
    if (this.allCheckInDoneToday()) {
      this.checkInCollapsed = true;
    }
  }

  // 日检视快捷进度三选项：固定前端常量，不依赖后端 todayTask.options（后端常缺该字段导致按钮不显示）
  private readonly todayOptions: string[] = ['完成', '做了一部分', '没做'];

  // 选项索引映射为今日状态
  optionStatus(idx: number): TodayStatus {
    return idx === 0 ? 'done' : idx === 1 ? 'partial' : 'skipped';
  }

  // 今日打卡选项是否当前已选（三按钮高亮用）；按目标 id 判断（Swiper 每页独立）
  isTodayOptionActive(optIdx: number, gid: string): boolean {
    return this.currentTodayStatus(gid) === this.optionStatus(optIdx);
  }


  private setVoiceIdle(): void {
    this.isVoiceRecording = false;
    this.voiceSessionId = '';
    this.voiceInputBuffer = '';
  }

  private ensureMicPermission(): Promise<boolean> {
    const atManager: abilityAccessCtrl.AtManager = abilityAccessCtrl.createAtManager();
    const ctx: common.Context = getContext(this) as common.Context;
    return atManager.requestPermissionsFromUser(ctx, ['ohos.permission.MICROPHONE'])
      .then((res) => {
        const granted: boolean = res.authResults.length > 0 && res.authResults.every((item: number) => item === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED);
        if (!granted) {
          promptAction.showToast({ message: '需要麦克风权限后才能语音输入' });
        }
        return granted;
      })
      .catch((_err: BusinessError) => {
        promptAction.showToast({ message: '麦克风权限申请失败' });
        return false;
      });
  }

  private ensureVoiceEngine(): Promise<boolean> {
    if (this.asrEngineReady && this.asrEngine !== undefined) {
      return Promise.resolve(true);
    }
    const engineExtraParams: AsrEngineExtraParams = {
      locate: 'CN',
      recognizerMode: this.voiceRecognizerMode,
    };
    const params: speechRecognizer.CreateEngineParams = {
      language: 'zh-CN',
      online: 1,
      extraParams: engineExtraParams as Object as Record<string, Object>,
    };
    return new Promise((resolve: (value: boolean) => void) => {
      speechRecognizer.createEngine(params, (err: BusinessError, engine: speechRecognizer.SpeechRecognitionEngine) => {
        if (err) {
          this.asrEngineReady = false;
          promptAction.showToast({ message: '语音识别暂不可用' });
          resolve(false);
          return;
        }
        this.asrEngine = engine;
        this.asrEngineReady = true;
        this.bindVoiceListener();
        resolve(true);
      });
    });
  }

  private bindVoiceListener(): void {
    this.asrEngine?.setListener({
      onStart: (_sessionId: string, _eventMessage: string): void => {
      },
      onEvent: (_sessionId: string, _eventCode: number, _eventMessage: string): void => {
      },
      onResult: (_sessionId: string, result: speechRecognizer.SpeechRecognitionResult): void => {
        // 官方回调结构为 { result: string, isLast: boolean }，直接取 result 字段，勿 JSON.stringify 后正则提取（会把字段名拼进文本）
        const text: string = (result.result ?? '').trim();
        if (text.length === 0) {
          return;
        }
        this.voiceInputBuffer = text;
        // 在用户已输入文本基础上拼接，避免录音期间覆盖原内容
        this.input = this.voiceBaseText.length > 0 ? `${this.voiceBaseText} ${text}` : text;
      },
      onComplete: (): void => {
        this.stopVoiceInput(false);
      },
      onError: (_sessionId: string, _errorCode: number, _errorMessage: string): void => {
        this.stopVoiceInput(false);
        promptAction.showToast({ message: '语音识别已中断' });
      }
    });
  }

  private ensureAudioCapturer(): Promise<boolean> {
    if (this.audioCapturerReady && this.audioCapturer !== undefined) {
      return Promise.resolve(true);
    }
    const audioStreamInfo: audio.AudioStreamInfo = {
      samplingRate: audio.AudioSamplingRate.SAMPLE_RATE_16000,
      channels: audio.AudioChannel.CHANNEL_1,
      sampleFormat: audio.AudioSampleFormat.SAMPLE_FORMAT_S16LE,
      encodingType: audio.AudioEncodingType.ENCODING_TYPE_RAW
    };
    const audioCapturerInfo: audio.AudioCapturerInfo = {
      source: audio.SourceType.SOURCE_TYPE_MIC,
      capturerFlags: 0
    };
    const options: audio.AudioCapturerOptions = {
      streamInfo: audioStreamInfo,
      capturerInfo: audioCapturerInfo
    };
    return new Promise((resolve: (value: boolean) => void) => {
      audio.createAudioCapturer(options, (err: BusinessError, capturer: audio.AudioCapturer) => {
        if (err) {
          this.audioCapturerReady = false;
          promptAction.showToast({ message: '麦克风初始化失败' });
          resolve(false);
          return;
        }
        this.audioCapturer = capturer;
        this.audioCapturerReady = true;
        resolve(true);
      });
    });
  }

  private startVoiceReadLoop(sessionId: string): void {
    const pump = (): void => {
      if (!this.isVoiceRecording || this.audioCapturer === undefined || this.asrEngine === undefined) {
        return;
      }
      this.audioCapturer.read(1280, true)
        .then((buffer: ArrayBuffer) => {
          if (!this.isVoiceRecording || this.asrEngine === undefined) {
            return;
          }
          const chunk: Uint8Array = new Uint8Array(buffer);
          this.asrEngine.writeAudio(sessionId, chunk);
          pump();
        })
        .catch((_err: BusinessError) => {
          // 用户主动松手会触发 audioCapturer.stop()，在途的 read() 随之 reject；
          // 此时 isVoiceRecording 已被 setVoiceIdle 同步置 false，属预期停止而非采集失败，
          // 故仅当仍在录音(isVoiceRecording 仍为 true)时才视为真实采集异常。
          if (!this.isVoiceRecording) {
            return;
          }
          this.stopVoiceInput(false);
          promptAction.showToast({ message: '录音采集失败' });
        });
    };
    pump();
  }

  private startVoiceInput(): void {
    this.ensureMicPermission()
      .then((granted: boolean) => {
        if (!granted) {
          return;
        }
        return this.ensureVoiceEngine();
      })
      .then((engineReady: boolean | void) => {
        if (engineReady !== true) {
          return;
        }
        // 用户在引擎/权限就绪前已松手：放弃本次录音，避免引擎就绪后才开始却无人按住
        if (this.voiceAborted || !this.voicePressed) {
          return;
        }
        return this.ensureAudioCapturer();
      })
      .then((capturerReady: boolean | void) => {
        if (capturerReady !== true || this.asrEngine === undefined || this.audioCapturer === undefined) {
          return;
        }
        const sessionId: string = Date.now().toString();
        this.voiceSessionId = sessionId;
        this.voiceInputBuffer = '';
        this.voiceBaseText = this.input.trim();
        this.isVoiceRecording = true;
        // 「正在聆听，松手转写」改为顶部消息提示（输入框位置只留声波形条，见下方录音态 UI）
        promptAction.showToast({ message: '正在聆听，松手转写' });
        this.collapseKeyboard();
        const audioInfo: speechRecognizer.AudioInfo = {
          audioType: 'pcm',
          sampleRate: 16000,
          soundChannel: 1,
          sampleBit: 16
        };
        const listenExtraParams: AsrListenExtraParams = { vadEnd: 1200 };
        // 用上下文类型承接 startListening 的参数（避免引用不存在的 speechRecognizer.StartListeningParams 命名），extraParams 以显式 interface 承接后强转 Record<string,Object>
        this.asrEngine.startListening({
          sessionId: sessionId,
          audioInfo: audioInfo,
          extraParams: listenExtraParams as Object as Record<string, Object>,
        });
        this.audioCapturer.start()
          .then(() => {
            this.startVoiceReadLoop(sessionId);
          })
          .catch((_err: BusinessError) => {
            this.stopVoiceInput(false);
            promptAction.showToast({ message: '无法开始录音' });
          });
      })
      .catch((_err: BusinessError) => {
        this.setVoiceIdle();
      });
  }

  private stopVoiceInput(notifyComplete: boolean = true): void {
    const sessionId: string = this.voiceSessionId;
    if (this.audioCapturer !== undefined) {
      this.audioCapturer.stop().catch(() => {});
    }
    if (sessionId.length > 0 && this.asrEngine !== undefined) {
      if (notifyComplete) {
        this.asrEngine.finish(sessionId);
      } else {
        this.asrEngine.cancel(sessionId);
      }
    }
    this.setVoiceIdle();
  }

  private releaseVoiceResources(): void {
    if (this.asrEngine !== undefined) {
      this.asrEngine.shutdown();
      this.asrEngine = undefined;
    }
    if (this.audioCapturer !== undefined) {
      this.audioCapturer.release().catch(() => {});
      this.audioCapturer = undefined;
    }
    this.asrEngineReady = false;
    this.audioCapturerReady = false;
    this.setVoiceIdle();
  }

  // 日检视 Swiper 单页（每目标一页）：标题 + 三按钮。@Builder 内禁 const/let，目标与今日任务经
  // checkInGoalAt/checkInTaskAt 方法外提，避免在 ForEach 生成器内声明 const 触发 10905209。
  @Builder
  checkInGoalPage(goalPos: number) {
    Column({ space: 16 }) {
      // 目标名 · 连续 N 天
      Row({ space: 8 }) {
        Text(this.checkInGoalAt(goalPos).title)
          .fontSize(12)
          .fontColor(uiTokens.accentGold)
        Text(`连续 ${this.checkInTaskAt(goalPos)?.streakDays ?? 0} 天`)
          .fontSize(12)
          .fontColor(SUCCESS_GREEN)
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 标题 + 表情星
      Row({ space: 8 }) {
        Column({ space: 4 }) {
          Text(`${this.checkInTaskAt(goalPos)?.title ?? '今日任务'}。`)
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textInk)
            .lineHeight(30)
          Text(this.checkInTaskAt(goalPos)?.question ?? '完成了吗？')
            .fontSize(24)
            .fontWeight(FontWeight.Bold)
            .fontColor(themeTokens(this.theme).textInk)
            .lineHeight(30)
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        MascotStar({ starSize: 56, floatPx: 0 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      // 今日打卡三按钮（轻量）：完成 / 做了一部分 / 没做（按目标 id 标今日状态）
      Row({ space: 10 }) {
        ForEach(this.todayOptions, (opt: string, optIdx: number) => {
          Row() {
            Text(opt)
              .fontSize(14)
              .fontColor(this.isTodayOptionActive(optIdx, this.checkInGoalAt(goalPos).id) ? uiTokens.selectedBtnText : themeTokens(this.theme).textInk)
          }
          .height(42)
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .backgroundColor(this.isTodayOptionActive(optIdx, this.checkInGoalAt(goalPos).id) ? uiTokens.selectedBtnBg : themeTokens(this.theme).optionBtnBg)
          .borderRadius(uiTokens.pillRadius)
          .border({
            width: 0.5,
            color: this.isTodayOptionActive(optIdx, this.checkInGoalAt(goalPos).id)
              ? uiTokens.selectedBtnBg
              : (themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight)
          })
          .onClick(() => {
            this.onCheckInOptionTap(optIdx, this.checkInGoalAt(goalPos).id);
          })
        }, (opt: string, optIdx: number) => 'opt_' + optIdx.toString())
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20 })
    .justifyContent(FlexAlign.Center)
  }

  // 今日打卡卡片（日检视）：Swiper 纵向轮播多目标，每目标一页（自带上下滑手势 + 切换动画），点击按钮设置今日进度
  @Builder
  checkInCard() {
    // 仅在 hasGoals() 时调用（build() 已判空切到 emptyState），直接渲染完整卡片
    Column() {
      // Swiper 纵向：每个目标一页，自带上下滑动手势与页面切换动画（取代原 PanGesture 纯改文字，切换看得见）
      // 构造函数无参（参数只接受 SwiperController），方向/索引用链式属性；每页经 @Builder checkInGoalPage 渲染（避免 @Builder 内 const）
      // 去掉顶部标签行 + 底部留白：内容垂直居中，圆点指示器贴右（indicatorStyle.right 越小越靠右）
      Swiper() {
        ForEach(this.checkInDisplayOrder(), (goalPos: number) => {
          this.checkInGoalPage(goalPos)
        }, (goalPos: number) => 'ci_' + goalPos.toString())
      }
      .vertical(true)
      .index(this.checkInIndex)
      .height(200)
      .indicator(true)
      .indicatorStyle({ right: 4 })
      .onChange((idx: number) => {
        this.checkInIndex = idx;
        this.resetCheckInSelection();
      })
    }
    .width('100%')
    .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
    .borderRadius(20)
    .border({ width: 1, color: themeTokens(this.theme).isDark ? uiTokens.cardBorderDark : uiTokens.cardBorderLight })
  }

  // 今日周打卡情况 + 连续 + 星尘（设计稿今日页时间条下方一行）
  // 左：7 个圆点（打卡完成=绿，未打卡=黄，未来星期=灰）+ 下方"一 二 三 四 五 六 日"星期，今天那格显示"今"
  // 右：连续 N 天 · 星尘 N
  // 多目标轮播时跟随 getCheckInTask() 切换；缺 weekCheckIns 时回退为全灰占位（不报错）
  // ⚠️ @Builder 体内不允许 const/let，下面方法为 weeklyCheckInRow 内部调用而外提
  // 周一为起点：0=一 … 6=日；把"今"放到今天真正对应的星期位（而非固定周日）
  getTodayWeekIndex(): number {
    const d: number = new Date().getDay(); // 0=周日 … 6=周六
    return (d + 6) % 7; // 转成周一为 0
  }

  getWeekCheckIn(): boolean[] {
    const todayIdx: number = this.getTodayWeekIndex();
    // 顶部 7 圆点：历史天走服务端聚合（checkin-history），今天用本地实时状态。
    // 过去星期位 = 该天聚合 done → 点亮；未来星期恒 false（配色层灰显）。
    const base: boolean[] = [false, false, false, false, false, false, false];
    for (let p: number = 0; p < 7; p++) {
      const offset: number = todayIdx - p; // 该星期位距今天的天数（正=过去，负=未来）
      if (offset < 0) {
        base[p] = false; // 未来
        continue;
      }
      if (offset === 0) {
        base[p] = this.allCheckInDoneToday(); // 今天用本地实时状态
        continue;
      }
      const dateStr: string = this.dateDaysAgo(offset); // offset 天前的 YYYY-MM-DD
      base[p] = goalRepository.getCheckinDayStatus(dateStr) === 'done';
    }
    return base;
  }

  getWeekDotLabels(): string[] {
    const labels: string[] = ['一', '二', '三', '四', '五', '六', '日'];
    labels[this.getTodayWeekIndex()] = '今'; // 今天那格替换成"今"
    return labels;
  }

  // 该星期位是否在未来（今天之后）→ 灰显
  isFutureWeekday(idx: number): boolean {
    return this.getTodayWeekIndex() - idx < 0;
  }

  // 圆点配色：打卡完成=绿，未打卡(过去/今天)=黄，未来星期=灰
  getWeekDotColor(idx: number): ResourceColor {
    if (this.isFutureWeekday(idx)) {
      return themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight; // 未来=灰
    }
    return this.getWeekCheckIn()[idx] ? $r('app.color.health_green') : $r('app.color.health_yellow');
  }

  // —— 历史打卡月历（方案 Y 历史视图）——
  // 顶部 7 圆点条对应的本周历史拉取（服务端为真相，跨设备一致）
  refreshWeekCheckinHistory(): void {
    const mon: string = mondayOfThisWeekIso();
    const sun: string = this.dateAddDays(mon, 6);
    // 异步回填 _history + 后端反推的 accountStreak；完成后经 @State 回流到 top-right，避免不重渲
    goalRepository.fetchCheckinHistory(mon, sun)
      .then((): void => { this.accountStreak = goalRepository.getAccountStreak(); })
      .catch((): void => {});
  }

  // 当前月历所显月份的历史拉取
  fetchMonthHistory(): void {
    const start: string = this.dateOnly(new Date(this.calendarYear, this.calendarMonth - 1, 1));
    const end: string = this.dateOnly(new Date(this.calendarYear, this.calendarMonth, 0));
    goalRepository.fetchCheckinHistory(start, end)
      .then((): void => {
        this.applyCalendarMonth();
        this.accountStreak = goalRepository.getAccountStreak();
      })
      .catch((): void => {});
  }

  // —— 日期工具 ——
  dateOnly(d: Date): string {
    const y: number = d.getFullYear();
    const m: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const mm: string = (m < 10 ? '0' : '') + m;
    const dd: string = (day < 10 ? '0' : '') + day;
    return y + '-' + mm + '-' + dd;
  }

  dateAddDays(dateStr: string, n: number): string {
    const parts: string[] = dateStr.split('-');
    const d: Date = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
    d.setDate(d.getDate() + n);
    return this.dateOnly(d);
  }

  dateDaysAgo(n: number): string {
    const d: Date = new Date();
    d.setDate(d.getDate() - n);
    return this.dateOnly(d);
  }

  isFutureDate(d: Date): boolean {
    const today: Date = new Date();
    today.setHours(0, 0, 0, 0);
    const cmp: Date = new Date(d.getFullYear(), d.getMonth(), d.getDate());
    return cmp.getTime() > today.getTime();
  }

  // 由 YYYY-MM-DD 字符串判断是否为未来日（供「未来日隐藏明细」使用）
  isFutureDateStr(dateStr: string): boolean {
    const parts: string[] = dateStr.split('-');
    if (parts.length !== 3) {
      return false;
    }
    const d: Date = new Date(Number(parts[0]), Number(parts[1]) - 1, Number(parts[2]));
    return this.isFutureDate(d);
  }

  calendarTitle(): string {
    return this.calendarYear + ' 年 ' + this.calendarMonth + ' 月';
  }

  // 月历 6×7 单元格（行优先，留白格 dayNum=0）
  getMonthCells(): CalendarCell[] {
    const cells: CalendarCell[] = [];
    const year: number = this.calendarYear;
    const month: number = this.calendarMonth;
    const first: Date = new Date(year, month - 1, 1);
    const firstDow: number = (first.getDay() + 6) % 7; // 周一为 0
    const daysInMonth: number = new Date(year, month, 0).getDate();
    const todayStr: string = this.dateOnly(new Date());
    for (let i: number = 0; i < 42; i++) {
      const dayIndex: number = i - firstDow;
      if (dayIndex >= 1 && dayIndex <= daysInMonth) {
        const d: Date = new Date(year, month - 1, dayIndex);
        const ds: string = this.dateOnly(d);
        const st = goalRepository.getCheckinDayStatus(ds);
        const isFut: boolean = this.isFutureDate(d);
        cells.push({
          dayNum: dayIndex,
          dateStr: ds,
          isFuture: isFut,
          isToday: ds === todayStr,
          // 未来日尚未发生，不该有任何打卡标记：强制无目标、无状态（此前后端对区间内每天都生成 goals 列表，导致 hasGoal 误判 true 画了圆点）
          hasGoal: isFut ? false : (goalRepository.getCheckinDayGoals(ds).length > 0),
          status: isFut ? 'none' : (st ?? 'none')
        });
      } else {
        cells.push({ dayNum: 0, dateStr: '', isFuture: false, isToday: false, hasGoal: false, status: 'none' });
      }
    }
    return cells;
  }

  // 把当前年/月的单元格算好写进 @State calendarCells（新引用强制 Grid 重渲）。
  // 切月、选年、历史回库后都调它；不读 getMonthCells 的懒计算结果，避免 popup builder 不重渲。
  applyCalendarMonth(): void {
    this.calendarVersion++;
    this.calendarCells = this.getMonthCells();
  }

  getYearList(): number[] {
    const cur: number = new Date().getFullYear();
    const list: number[] = [];
    for (let y: number = cur - 5; y <= cur + 1; y++) {
      list.push(y);
    }
    return list;
  }

  changeMonth(delta: number): void {
    let m: number = this.calendarMonth + delta;
    let y: number = this.calendarYear;
    if (m < 1) {
      m = 12;
      y -= 1;
    } else if (m > 12) {
      m = 1;
      y += 1;
    }
    this.calendarYear = y;
    this.calendarMonth = m;
    this.calendarSelectedDate = '';
    this.calendarDayTitle = '';
    this.calendarDayGoals = [];
    this.applyCalendarMonth();
    this.fetchMonthHistory();
  }

  getCellColor(cell: CalendarCell): ResourceColor {
    if (cell.isFuture) {
      return themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight; // 未来=灰
    }
    if (!cell.hasGoal) {
      return themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight; // 过去且无目标=灰
    }
    return cell.status === 'done' ? $r('app.color.health_green') : $r('app.color.health_yellow');
  }

  statusLabel(s: TodayStatus): string {
    if (s === 'done') { return '已打卡'; }
    if (s === 'partial') { return '做了一部分'; }
    if (s === 'skipped') { return '没做'; }
    return '未打卡';
  }

  statusColor(s: TodayStatus): ResourceColor {
    if (s === 'done') { return $r('app.color.health_green'); }
    if (s === 'none') { return $r('app.color.health_yellow'); } // 未打卡=黄（与顶部圆点口径一致）
    return $r('app.color.health_yellow');
  }

  // 日历明细专用：只二态——已打卡（done）/ 未打卡（partial·skipped·none 均归未打卡），不显示"没做"
  calendarStatusLabel(s: TodayStatus): string {
    return s === 'done' ? '已打卡' : '未打卡';
  }

  calendarStatusColor(s: TodayStatus): ResourceColor {
    return s === 'done' ? $r('app.color.health_green') : $r('app.color.health_yellow');
  }

  // 历史月历 Popover（点顶部圆点条弹出）：月视图（‹ 标题 › 翻月，标题可点跳年）+ 日格明细
  @Builder
  calendarPopover() {
    Column() {
      if (this.calendarMode === 'month') {
        Row() {
          Text('‹')
            .fontSize(20)
            .fontColor(themeTokens(this.theme).textSecondary)
            .padding(6)
            .onClick(() => { this.changeMonth(-1); })
          Text(this.calendarTitle())
            .fontSize(15)
            .fontWeight(FontWeight.Medium)
            .fontColor(themeTokens(this.theme).textPrimary)
            .padding(6)
            .onClick(() => { this.calendarMode = 'year'; })
          Text('›')
            .fontSize(20)
            .fontColor(themeTokens(this.theme).textSecondary)
            .padding(6)
            .onClick(() => { this.changeMonth(1); })
        }
        .justifyContent(FlexAlign.SpaceBetween)
        .width('100%')

        Row() {
          ForEach(['一', '二', '三', '四', '五', '六', '日'], (w: string) => {
            Text(w)
              .fontSize(11)
              .fontColor(themeTokens(this.theme).textTertiary)
              .layoutWeight(1)
              .textAlign(TextAlign.Center)
          })
        }
        .width('100%')
        .margin({ top: 6 })

        Grid() {
          ForEach(this.calendarCells, (cell: CalendarCell) => {
            GridItem() {
              Column({ space: 3 }) {
                if (cell.dayNum > 0) {
                  Text(cell.dayNum.toString())
                    .fontSize(12)
                    .fontColor(
                      cell.isToday
                        ? uiTokens.accentGold
                        : (cell.isFuture ? themeTokens(this.theme).textTertiary : themeTokens(this.theme).textPrimary)
                    )
                  // 未来日不画打卡圆点：尚未发生，格内只留灰色日期数字，彻底无打卡标记
                  if (!cell.isFuture) {
                    Circle()
                      .width(6)
                      .height(6)
                      .fill(this.getCellColor(cell))
                  }
                }
              }
              .width('100%')
              .height('100%')
              .justifyContent(FlexAlign.Center)
              .alignItems(HorizontalAlign.Center)
              .borderRadius(8)
              .backgroundColor(
                cell.dayNum > 0 && cell.dateStr === this.calendarSelectedDate
                  ? (themeTokens(this.theme).isDark ? '#3A3A3C' : '#E8E8ED')
                  : Color.Transparent
              )
              .padding({ top: 4, bottom: 4 })
              .onClick(() => {
                if (cell.dayNum > 0) {
                  this.calendarSelectedDate = cell.dateStr;
                  // 同步把选中日明细拷贝进 @State（打开时已 fetchMonthHistory，此刻 _history 已就绪）；
                  // 明细纯 State 驱动，规避 popup 内裸 @Builder 读外部仓库不重算的坑。
                  this.calendarDayTitle = cell.dateStr;
                  this.calendarDayGoals = goalRepository.getCheckinDayGoals(cell.dateStr).slice();
                  this.calendarVersion++; // 选中日期也强制 popup 整体重渲（与切月同机制），根治已打卡/未打卡日之间切换时明细不刷新
                }
              })
            }
          }, (_cell: CalendarCell, idx: number) => 'cal-' + this.calendarVersion + '-' + idx)
        }
        .key('calGrid-' + this.calendarVersion) // 切月强制重建 Grid，根治 popup 内嵌套 ForEach 键复用不刷新
        .columnsTemplate('1fr 1fr 1fr 1fr 1fr 1fr 1fr')
        .rowsTemplate('1fr 1fr 1fr 1fr 1fr 1fr')
        .width('100%')
        .height(220)

        // 直接稳定调用 calendarDayDetail（无参、纯 @State 驱动）：明细数据已在日格点击时
        // 拷贝进 calendarDayTitle/calendarDayGoals，避免 popup 内裸 @Builder 读外部仓库不重算。
        this.calendarDayDetail()
      } else {
        Scroll() {
          Column() {
            ForEach(this.getYearList(), (y: number) => {
              Text(y + ' 年')
                .fontSize(16)
                .fontColor(themeTokens(this.theme).textPrimary)
                .width('100%')
                .textAlign(TextAlign.Center)
                .padding(10)
                .onClick(() => {
                  this.calendarYear = y;
                  this.calendarMode = 'month';
                  this.calendarSelectedDate = '';
                  this.calendarDayTitle = '';
                  this.calendarDayGoals = [];
                  this.applyCalendarMonth();
                  this.fetchMonthHistory();
                })
            })
          }
          .width('100%')
        }
        .height(280)
        .scrollBar(BarState.Auto)
      }
    }
    .padding(12)
  }

  // 某天各目标打卡明细（点日格展开）；纯 @State 驱动（calendarDayTitle/calendarDayGoals 在点击时拷贝），
  // 不读外部仓库，规避 popup 内裸 @Builder 内部 if 不重算导致整段不显示。
  @Builder
  calendarDayDetail() {
    Column() {
      // 守卫：未选日 / 未来日 / 无目标 直接渲染空（不显示状态区）
      if (this.calendarDayTitle.length > 0
          && !this.isFutureDateStr(this.calendarDayTitle)
          && this.calendarDayGoals.length > 0) {
        Text(this.calendarDayTitle)
          .fontSize(12)
          .fontColor(themeTokens(this.theme).textTertiary)
          .margin({ top: 8 })
        ForEach(this.calendarDayGoals, (g: CheckinDayGoal) => {
          Row() {
            Text(g.title)
              .fontSize(13)
              .fontColor(themeTokens(this.theme).textPrimary)
              .layoutWeight(1)
            Text(this.calendarStatusLabel(g.status))
              .fontSize(12)
              .fontColor(this.calendarStatusColor(g.status))
          }
          .width('100%')
          .margin({ top: 4 })
        }, (g: CheckinDayGoal, idx: number) => 'cg-' + this.calendarDayTitle + '-' + idx)
      }
    }
    .alignItems(HorizontalAlign.Start)
    .width('100%')
  }

  @Builder
  weeklyCheckInRow() {
    Row() {
      // 内层水平 Row：左圆点 + 右连续/星尘（保持原左右布局）
      Row() {
        // 左：7 圆点 + 星期（固定 20vp 槽宽 + 小 gap，避免均分撑太开）；点此弹出历史月历
        Row({ space: 6 }) {
        ForEach(this.getWeekCheckIn().slice(0, 7), (done: boolean, idx: number) => {
          Column({ space: 3 }) {
            Circle()
              .width(8)
              .height(8)
              .fill(this.getWeekDotColor(idx))
            Text(this.getWeekDotLabels()[idx] ?? '')
              .fontSize(10)
              .fontColor(themeTokens(this.theme).textTertiary)
          }
          .width(12)
          .alignItems(HorizontalAlign.Center)
        }, (_v: boolean, idx: number) => 'wkdot-' + idx)
      }
      .layoutWeight(1)
      .alignItems(VerticalAlign.Center)
        // 打开时复位到当前月/年（默认月视图、清空已选日）并拉当月历史；关闭交由 popup mask → onStateChange 回写 calendarPopupShow=false
        .onClick((): void => {
          if (!this.calendarPopupShow) {
            this.calendarYear = new Date().getFullYear();
            this.calendarMonth = new Date().getMonth() + 1;
            this.calendarMode = 'month';
            this.calendarSelectedDate = '';
            this.calendarDayTitle = '';
            this.calendarDayGoals = [];
            this.applyCalendarMonth();
            this.fetchMonthHistory();
          }
          this.calendarPopupShow = true;
        })
        .bindPopup(this.calendarPopupShow, {
          builder: this.calendarPopover,
          placement: Placement.Bottom,
          width: '90%',
          mask: true,
          onStateChange: (e: PopupStateEvent): void => {
            this.calendarPopupShow = e.isVisible;
          }
        })

      // 右：连续 + 星尘（字号整体调小：标签/单位 11、数字 11）
      // 连续天数=账户级连续绿日（后端从打卡历史反推：从今天往回数「当天全部目标都完成」的连续天数，今天未打卡不算中断）
      Row({ space: 5 }) {
        Row({ space: 4 }) {
          Text(`连续 ${this.accountStreak} 天`)
            .fontSize(10)
            .fontColor(themeTokens(this.theme).textTertiary)
        }
        .alignItems(VerticalAlign.Center)

        Row({ space: 4 }) {
          Text('·')
            .fontSize(10)
            .fontColor(themeTokens(this.theme).textTertiary)
          Text(`星尘 ${this.snapshot.totalStardust}`)
            .fontSize(10)
            .fontColor(themeTokens(this.theme).textTertiary)
        }
        .alignItems(VerticalAlign.Center)
      }
      .alignItems(VerticalAlign.Center)
    }

    // 历史月历浮层（已改回 bindPopup）：圆点条 .bindPopup 挂 calendarPopover，@State 完全响应 → 切月/选日/显隐刷新可靠（保留 calendarVersion 强制重渲机制）。
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 10 })
    .alignItems(VerticalAlign.Center)
    }

  // 所有计划进度条：横向滑动，每个计划一个胶囊
  @Builder
  progressBar() {
    List({ space: 8 }) {
      ForEach([...this.snapshot.goals], (g: Goal) => {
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

            Text(g.type === 'short' && g.dueDays != null ? formatDueDays(g.dueDays) : `${g.progress}%`)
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

  // P2.4：目标确认卡（AI 主动提议）。改为可编辑表单——预填抽取内容并供用户直接改，
  // 缺失槽位（来自后端 clarifications）标红必填。编辑后由 GoalDraftEditor 回调回写并落库。

  // 由编辑器回传的已编辑草稿落库（替换原只读确认卡的 saveGoalDraft 路径）
  private saveGoalDraftWithDraft(id: string, d: GoalDraftCreate): void {
    const idx: number = this.messages.findIndex((x: ChatMessage): boolean => x.id === id);
    if (idx < 0) return;
    this.messages[idx].draft = d;
    this.messages = [...this.messages];
    this.saveGoalDraft(this.messages[idx]);
  }

  private dismissGoalDraftById(id: string): void {
    const m: ChatMessage | undefined = this.messages.find((x: ChatMessage): boolean => x.id === id);
    if (m !== undefined) {
      this.dismissGoalDraft(m);
    }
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

      // 无目标空状态（对齐 iOS 设计稿「今日」emptyMode）：居中星形插画 + 标题 + 副标题 + 主行动按钮。
  // 点 CTA「说出你的第一个目标」→ 引导用户看向底部聊天输入框，用自然语言说出第一个目标（AI 自动拆解）；
  // 底部输入框在空状态下始终渲染，其 placeholder 会切换为引导文案，双保险引导。
  @Builder
  emptyState() {
    Column() {
      // 4 角星（sparkle）：精确还原设计稿 clip-path 八点多边形（52×52）
      Polygon()
        .width(52)
        .height(52)
        .points([
          [26, 0], [30.16, 21.84], [52, 26], [30.16, 30.16],
          [26, 52], [21.84, 30.16], [0, 26], [21.84, 21.84]
        ])
        .fill(themeTokens(this.theme).emptyStar)
        .opacity(0.7)
      Text('还没有目标要守护')
        .fontSize(17)
        .fontWeight(FontWeight.Bold)
        .fontColor(themeTokens(this.theme).textInk)
        .margin({ top: 14 })
      Text('说一句你想做成的事，AI 帮你拆成可执行的步骤——两周读完一本书，或者半年转行。')
        .fontSize(13)
        .fontColor(themeTokens(this.theme).textSecondary)
        .lineHeight(21)
        .constraintSize({ maxWidth: 230 })
        .textAlign(TextAlign.Center)
        .margin({ top: 14 })
      Button('说出你的第一个目标')
        .fontSize(14)
        .fontWeight(FontWeight.Bold)
        .fontColor(themeTokens(this.theme).ctaText)
        .linearGradient({ angle: 180, colors: themeTokens(this.theme).ctaGrad })
        .borderRadius(uiTokens.pillRadius)
        .padding({ left: 26, right: 26, top: 12, bottom: 12 })
        .margin({ top: 4 })
        .onClick(() => {
          // 本工程 @kit.ArkUI 未导出 focusControl，无法程序聚焦；改用轻提示引导用户至底部输入框。
          promptAction.showToast({ message: '在下方输入框说出你的第一个目标吧' });
        })
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .alignItems(HorizontalAlign.Center)
  }

  build() {
    Stack() {
      // 层1：pill + 状态卡 + 对话区，Column SpaceBetween 撑满全高（pill 贴顶、对话区贴底）
      Column() {
      // 日期时间 + 主题材质 pill
      Row() {
        TimeLabel({ hidden: this.pageHidden })

        Row({ space: 6 }) {
          Circle()
            .width(8)
            .height(8)
            .fill(themeTokens(this.theme).themeDot)
          Text(themeLabel(this.theme))
            .fontSize(12)
            .fontColor(themeTokens(this.theme).textTertiary)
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
      .justifyContent(FlexAlign.SpaceBetween)
      .padding({ left: 16, right: 16, top: this.statusBarH, bottom: 14 })

      if (this.hasGoals()) {
        // 今日周打卡情况 + 连续 + 星尘（设计稿今日页时间条下方一行）
        this.weeklyCheckInRow()

        // 顶部状态轮播卡：每个计划状态轮流展示（P1：已下沉为 StatusCarousel 子组件，自带 3s 定时器）
        StatusCarousel({ hidden: this.pageHidden })
          .width('100%')
          .padding({ left: 16, right: 16 })

        // 今日打卡卡片（日检视）：当天全部目标打卡后自动折叠为小结条（方案 Y 纯打卡）
        if (this.checkInCollapsed && this.allCheckInCountedToday()) {
          // 折叠小结条：结构与展开态完全一致（外层 16 外边距 + 内层卡片 20 内边距 + 同款圆角/描边），
          // 保证折叠与未折叠时卡片矩形与内容左右间距一致（ArkUI 的 padding 只缩内容不缩背景框，故须外层留 16）
          Row() {
            Row({ space: 6 }) {
              Text('✓')
                .fontSize(14)
                .fontColor($r('app.color.health_green'))
              Text('今日已检视')
                .fontSize(14)
                .fontColor(themeTokens(this.theme).textPrimary)
              Text('· 点按展开')
                .fontSize(12)
                .fontColor(themeTokens(this.theme).textTertiary)
            }
            .width('100%')
            .padding({ left: 20, right: 20, top: 14, bottom: 14 })
            .linearGradient({ angle: 180, colors: themeTokens(this.theme).cardGrad })
            .borderRadius(20)
            .border({ width: 1, color: themeTokens(this.theme).isDark ? uiTokens.cardBorderDark : uiTokens.cardBorderLight })
            .onClick(() => { this.checkInCollapsed = false; })
          }
          .width('100%')
          .margin({ top: 12 })
          .padding({ left: 16, right: 16 })
        } else {
          Row() {
            this.checkInCard()
          }
          .width('100%')
          .margin({ top: 12 })
          .padding({ left: 16, right: 16 })
        }


        // 所有计划进度条：横向滑动查看全部计划（滚动区铺满宽度，两侧无外间距，pill 可滑到贴边）
        Row() {
          this.progressBar()
        }
        .width('100%')
        .margin({ top: 12 })
      }

      // 消息区 + 底部输入区：包在同一 Stack，消息可滚到输入区下方，由输入区实色底自然遮挡（不做渐变遮罩）。
      Stack({ alignContent: Alignment.Bottom }) {
    Scroll(this.messageScroller) {
      Column({ space: 12 }) {
        ForEach(this.messages, (m: ChatMessage, idx: number) => {
              if (idx === this.lastAiIndex()) {
                // 三点 loading 置【气泡上方】：等待首响应 / 流式中 / 判断期全程同一套 genTimer
                // 动画不闪断；showSkeleton（确认出卡）时不再单独显示三点，由下方骨架屏承载。
                if (this.isGoalGenerating && !this.showSkeleton) {
                  Row() {
                    ThreeDotLoading({ hidden: this.pageHidden })
                  }
                  .alignSelf(ItemAlign.Start)
                  .padding({ left: 16, top: 2, bottom: 4 })
                }
                this.renderMsg(m)
                if (this.showSkeleton) {
                  // 确认要出卡：卡片预览骨架屏（内含三点）置回复下方——卡片本就插入对话末尾
                  GoalSkeleton({ hidden: this.pageHidden })
                }
              } else {
                this.renderMsg(m)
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
          .padding({ left: 16, right: 16, top: 16, bottom: uiTokens.chatScrollBottomPad + this.keyboardH })
        }
        .width('100%')
        .height('100%')
        .align(Alignment.TopStart)
        .edgeEffect(EdgeEffect.None)
        .onScroll((xOffset: number, yOffset: number): void => {
          // 首次进入的自动滚底完成前，强制隐藏回底按钮（避免加载/滚底动画过程中闪现箭头）
          if (!this.firstScrollSettled) {
            this.showJumpBtn = false;
            return;
          }
          // 视口高度未就绪（onSizeChange 尚未回调）或已贴底时一律隐藏：
          // 前者阈值会塌陷为 >0，后者根绝滚底收尾帧与 onScrollEdge 的回调竞争造成的闪烁
          if (this.scrollViewportH <= 0 || this.messageScroller.isAtEnd()) {
            this.showJumpBtn = false;
            return;
          }
          // 离底距离 = 真实底部偏移 - 当前偏移；超过一屏才显示回底按钮。
          // 注意：maxScrollY 只由 onScrollEdge(Bottom) / 兜底定时器经 currentOffset() 维护，
          // 此处不读 Math.max(yOffset)，避免平滑动画过冲帧把阈值高估而“早显 + 闪一下”。
          const curY: number = this.messageScroller.currentOffset().yOffset;
          this.showJumpBtn = (this.maxScrollY - curY) > this.scrollViewportH;
        })
        .onSizeChange((_oldValue: SizeOptions, newValue: SizeOptions): void => {
          this.scrollViewportH = newValue.height as number;
        })
        .onScrollEdge((side: Edge): void => {
          if (side === Edge.Bottom) {
            // 权威记录真实底部偏移：此刻 isAtEnd 为 true，currentOffset 无过冲，
            // 用其覆盖动画过程中可能因过冲被推高的 maxScrollY，并解除加载锁、隐藏按钮
            this.maxScrollY = this.messageScroller.currentOffset().yOffset;
            this.firstScrollSettled = true;
            this.showJumpBtn = false;
          } else if (side === Edge.Top) {
            this.showJumpBtn = true;
          }
        })
        .onClick(() => {
          if (this.suppressCollapse) {
            this.suppressCollapse = false;
            return;
          }
          this.collapseKeyboard();
        })

        // 上滑超过一屏时浮现的「回到底部」悬浮按钮（右下角，位于输入区上方）
        // Stack 子项定位由 alignContent 统一控制、单子项无法用 .align/.alignSelf 覆盖，
        // 故套一层撑满 Stack 的定位层，用 justifyContent+alignItems 把按钮推到右下角；
        // .hitTestBehavior(Transparent) 让空白区点击穿透到下层 Scroll，保留点空白收起键盘。
        if (this.showJumpBtn) {
          Column() {
            Button() {
              SymbolGlyph($r('sys.symbol.chevron_down'))
                .fontSize(16)
                .fontColor([themeTokens(this.theme).textPrimary])
            }
            .width(32)
            .height(32)
            .borderRadius(16)
            .backgroundColor(themeTokens(this.theme).bubbleAi)
            .border({ width: 1, color: themeTokens(this.theme).inputBorder })
            .onClick(() => {
              this.scrollToBottom();
            })
          }
          .width('100%')
          .height('100%')
          .justifyContent(FlexAlign.End)
          .alignItems(HorizontalAlign.End)
          .padding({ right: 24, bottom: 64 })
          .hitTestBehavior(HitTestMode.Transparent)
        }
        // 键盘避让由 KeyboardAware 封装；@Link statusBarH 回传顶部状态栏高度供上方 pill 避让。
        KeyboardAware({
          statusBarH: $statusBarH,
          onKeyboardActiveChange: (active: boolean): void => { this.keyboardActive = active; },
          onKeyboardHeightChange: (h: number): void => { this.keyboardH = h; },
        }) {
          Column() {
            Row({ space: 8 }) {
              Button() {
                SymbolGlyph($r('sys.symbol.mic'))
                  .fontSize(16)
                  .fontColor([this.voiceActive ? uiTokens.userBubbleText : themeTokens(this.theme).textSecondary])
              }
              .width(32)
              .height(32)
              .borderRadius(uiTokens.pillRadius)
              .backgroundColor(this.voiceActive ? uiTokens.dangerColor : themeTokens(this.theme).bubbleAi)
              .border({ width: 1, color: this.voiceActive ? uiTokens.dangerColor : themeTokens(this.theme).inputBorder })
              .onTouch((event: TouchEvent) => {
                if (event.type === TouchType.Down) {
                  // 防重复触发（长按期间可能多次收到 Down）
                  if (this.isVoiceRecording || this.voicePressed) {
                    return;
                  }
                  this.voicePressed = true;
                  this.voiceAborted = false;
                  this.startVoiceInput();
                } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
                  this.voicePressed = false;
                  if (this.isVoiceRecording) {
                    // 松手：结束录音并触发最终转写，结果回填输入框
                    this.stopVoiceInput(true);
                  } else {
                    // 引擎尚未就绪即松手：标记放弃，startVoiceInput 就绪前会跳过启动
                    this.voiceAborted = true;
                  }
                }
              })
              if (this.isVoiceRecording) {
                // 录音态：输入框位置只展示水平居中的声波形条（极光渐变）；
                // 「正在聆听，松手转写」已改为顶部消息提示（startVoiceInput 内的 showToast）。
                Row() {
                  VoiceWave()
                }
                .layoutWeight(1)
                .height(32)
                .alignItems(VerticalAlign.Center)
                .justifyContent(FlexAlign.Center)
              } else {
                TextInput({ placeholder: this.hasGoals() ? '说点什么，或丢个新想法进来…' : '说出你的第一个目标…', text: this.input, controller: this.inputController })
                  .id('chatInput')
                  .onChange((v: string) => {
                    this.input = v;
                  })
                  .layoutWeight(1)
                  .height(32)
                  .backgroundColor(uiTokens.transparent)
                  .borderRadius(uiTokens.pillRadius)
                  .padding({ left: 8, right: 8 })
                  .fontColor(themeTokens(this.theme).textPrimary)
                  .fontSize(13)
                  .placeholderColor(themeTokens(this.theme).inputPh)
              }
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
                    if (this.isVoiceRecording) {
                      this.stopVoiceInput(true);
                    }
                    this.dispatchUserText(text);
                  }
                })
                .enabled(!this.isGoalGenerating)
                .opacity(this.isGoalGenerating ? 0.45 : 1)
          }
          .padding({ left: 8, right: 8, top: 6, bottom: 6 })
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
      .justifyContent(FlexAlign.SpaceBetween)

      // 层2：空状态全屏居中（仅无目标、无对话、且键盘未弹起时），叠在层1之上，透明透传。
      // 键盘弹起时隐藏——否则底部输入区上移到屏幕中部会被居中的星形插画/CTA 遮挡。
      if (!this.hasGoals() && this.messages.length === 0 && !this.keyboardActive) {
        Column() {
          this.emptyState()
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .hitTestBehavior(HitTestMode.Transparent)
      }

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
  saveMessages(): void {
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
  scrollToBottom(): void {
    this.messageScroller.scrollEdge(Edge.Bottom);
    // 回底即隐藏悬浮按钮；maxScrollY 的真实底部由 onScrollEdge(Bottom) / 兜底定时器经
    // currentOffset() 权威维护，此处不读 currentOffset，避免读到滚底动画中途值
    this.showJumpBtn = false;
  }

  // 键盘抬升高度变化（由 KeyboardAware 回传）触发：消息区底部内边距已随 keyboardH 增大，
  // 把列表滚到底，使焦点输入框（目标确认卡）落在键盘上方而非被遮挡。
  private onKbHeightChange(): void {
    // 仅在确实弹起后重滚；收起时也滚底恢复常态阅读位置
    this.messageScroller.scrollEdge(Edge.Bottom);
  }

  // 统一发送入口：推送 user 消息 + 「正在思考…」占位 + 触发流式与能力聚合。
  // 澄清答案也复用此入口，使下一轮 /api/chat/capabilities 带着答案重抽。
  private dispatchUserText(rawText: string): void {
    const text: string = rawText.trim();
    if (!text) return;
    this.messages.push({ id: 'u' + Date.now().toString(), role: 'user', kind: 'text', text: text });
    this.input = '';
    this.collapseKeyboard();
    const aiId: string = 'a' + Date.now().toString();
    // 占位 AI 消息不写文字（文字会在首 token 到达后由 streamBuf.text 逐字填充）；
    // 等待期用独立的「三点跳动 loading」表示，不再叠加「正在思考…」文字。
    this.messages.push({ id: aiId, role: 'ai', kind: 'text', text: '' });
    // 流式绑定改由 ChatSession.onStart 回调统一设置（见 makeSessionCallbacks），
    // 此处不再手写 streamingId/streamBuf，避免与 doRetry/streamGoalSummary 三处各写一份造成漂移。
    this.scrollToBottom();
    this.saveMessages();
    // 发消息即进入「AI 工作中」三点 loading，覆盖等待首响应 + 流式 + 判断期，
    // 避免三点晚于流式文字出现；首 token 到达后由 appendToken 交棒给文字。
    this.startGoalLoading();
    this.sendToAI(text, aiId);
  }

  private sendToAI(userText: string, aiId: string): void {
    // A0 能力聚合（maybeRunCapabilities）不再在这里并行触发——并行时本轮 AI 回复尚未生成，
    // last_assistant 只能取到「上一条」回复，会把旧追问误判成「本轮仍在追问」压住该出的卡。
    // 改为在 finishStream（流式收尾、本周回复已固化进 messages）后串行触发，见该函数末尾。
    // 后端在 LLM 不可用时直接返回空结果，无需前端预判断成败。
    // A1：网络层已抽到 ChatSession，本方法仅作委托入口（token 获取失败兜底见 onStreamTokenFetchFailed）。
    new ChatSession(this.makeSessionCallbacks()).send(userText, aiId);
  }

  // A1：ChatSession 的回调装配。所有 UI 副作用（写 messages / loading / 重试 / 重登 / 能力聚合）
  // 都在这里落回 ChatPage，逻辑与原 streamOnce 各分支完全一致，仅位置迁移。
  private makeSessionCallbacks(): ChatSessionCallbacks {
    return new ChatPageSessionCallbacks(this);
  }

  // 目标总结流的「获取 token 失败」兜底（友好文案，不触发重登）
  private onSummaryTokenFailed(aiId: string): void {
    const idx: number = this.messages.findIndex((x: ChatMessage): boolean => x.id === aiId);
    if (idx >= 0) {
      this.messages.splice(idx, 1, {
        id: aiId + '_r', role: 'ai', kind: 'text', text: '已为你在星图种下这颗星，去迈出第一步吧～',
      });
      this.messages = [...this.messages];
    }
    this.stopGoalLoading();
    this.saveMessages();
  }

  // 流式结束收尾：把最终累积文本刷进气泡、清理定时器（已弃用，仅防御性清理）、规整占位 id、持久化并尝试抽取目标。
  // A1：累积文本由 ChatSession 经 onComplete 回传（accumulatedText），不再读 this.streamBuf.text。
  finishStream(aiId: string, accumulatedText: string, skipCaps: boolean = false): void {
    // 本轮未拿到任何有效 AI 内容（如 LLM 不可用走兜底）：显示友好文案，而非裸「(无内容)」。
    const finalText: string = accumulatedText.length > 0
      ? accumulatedText
      : '[AI 暂时无法回复] 服务暂时不可用，请稍后再试';
    const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx >= 0) {
      this.messages[idx] = { id: aiId, role: 'ai', kind: 'text', text: finalText };
      this.messages = [...this.messages];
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
    // 流式结束：解绑流式字段，气泡改回读取 m.text（已由上方固化为完整内容）
    this.streamingId = '';
    this.streamBuf.text = '';
    // A0 能力聚合：流式收尾后串行触发。此时本周 AI 回复已固化进 this.messages，
    // buildChatHistory 能取到「本周」回复作为 last_assistant，硬门据此判定是否追问才准确
    // （避免并行模式下取到上一条旧回复、误把旧追问当成本周仍在追问而压卡）。
    // skipCaps=true 的会话流（如目标总结流）已无需再判出卡，跳过能力聚合与硬门判断即可。
    if (skipCaps) {
      this.stopGoalLoading();
    } else if (this.pendingCapabilities !== null) {
      // 方案 1：流已带回 capabilities 块（含空块），直接渲染，无需再发旧 /capabilities 第二轮
      const pending: CapabilitiesResp = this.pendingCapabilities;
      this.pendingCapabilities = null;
      this.startGoalLoading();
      this.applyCapabilities(pending);
    } else {
      this.maybeRunCapabilities();
    }
  }

  // P2.3：流式中断后点击重试 → 移除半截回复 + 重试提示条，完整重新生成
  private doRetry(): void {
    const userText: string = this.retryUserText;
    const oldId: string = this.retryId;
    this.retryUserText = '';
    this.retryId = '';
    this.streamingId = '';
    this.streamBuf.text = '';

    // 移除半截回复
    const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === oldId);
    if (idx >= 0) {
      this.messages.splice(idx, 1);
    }

    // 重新发送
    const aiId: string = 'a' + Date.now().toString();
    this.messages.push({ id: aiId, role: 'ai', kind: 'text', text: '' });
    this.saveMessages();
    this.startGoalLoading();
    this.sendToAI(userText, aiId);
  }

  // P2.4：从当前对话构造抽取用的历史（仅文本消息，跳过卡片/错误/占位）
  private buildChatHistory(): ChatHistoryItem[] {
    const history: ChatHistoryItem[] = [];
    for (const m of this.messages) {
      if (m.kind !== 'text') continue;
      if (!m.text) continue;
      if (m.text.startsWith('[AI 暂时无法回复]')) continue;
      history.push({ role: m.role, content: m.text });
    }
    return history;
  }

  // 轻量门控：高置信闲聊直接跳过能力聚合，省一次 LLM 往返、且不让闲聊走进出卡/硬门判定。
  // 保守策略（宁可多调也不漏真目标）：仅「纯问候」或「短情绪抒发且无任何目标信号」才返回 true；
  // 目标澄清短答（"长期的吧"/"大概三个月"）、问句、长文本一律走聚合。
  private isClearlySmallTalk(text: string): boolean {
    const t: string = (text ?? '').trim();
    if (t.length === 0) {
      return true;
    }
    const lower: string = t.toLowerCase();
    // 1) 纯问候词（含带标点的常见变体）
    const greetings: string[] = ['你好', '您好', '在吗', '在吗？', '在不在', '嗨', '哈喽',
      'hi', 'hello', 'hey', '早上好', '晚上好', '下午好'];
    if (greetings.includes(lower)) {
      return true;
    }
    // 2) 仅「短文本(≤10字) + 含情绪词 + 无目标信号」才判闲聊，避免漏掉澄清短答
    if (t.length <= 10) {
      const emotionWords: string[] = ['好累', '好开心', '开心', '累', 'emo', '郁闷', '烦',
        '无聊', '焦虑', '难过', '爽', '困', '饿', '想睡'];
      let hasEmotion: boolean = false;
      for (const e of emotionWords) {
        if (lower.includes(e)) {
          hasEmotion = true;
          break;
        }
      }
      if (hasEmotion) {
        const intentSignals: string[] = ['目标', '计划', '打算', '想', '希望', '学', '练',
          '养', '减', '增', '存', '读', '写', '跑', '健身', '减肥', '考证', '备考',
          '副业', '习惯', '坚持', '打卡'];
        for (const s of intentSignals) {
          if (lower.includes(s)) {
            return false; // 含目标信号（如"累但要坚持练琴"）→ 走聚合
          }
        }
        return true;
      }
    }
    // 3) 其余（澄清短答 / 问句 / 长文本）→ 一律走聚合
    return false;
  }

  // A0：流结束后调用能力聚合端点，单次往返触发 STREAM_END 能力（目标抽取 + 删除意图识别）。
  // 命中目标草稿 → 追加确认卡；命中删除意图 → 本地模糊匹配后追加删除确认卡。
  // 方案 1：能力编排结果统一渲染入口（流内带回的新路径 与 旧 /api/chat/capabilities 路径共用）。
  // 命中草稿 → 骨架屏 + 延迟挂载确认卡；命中删除意图 → 本地模糊匹配追加删除卡；其余 → 直接停 loading。
  private applyCapabilities(resp: CapabilitiesResp): void {
    const drafts: GoalDraftCreate[] = resp.drafts ?? [];
    const clarifs: Clarification[] = resp.clarifications ?? [];
    if (drafts.length > 0) {
      // 信息充分、确认要出卡：此时才渲染骨架屏（避免每次 AI 回复都闪一下又消失）。
      // 三点 loading 仍在（isGoalGenerating 保持），骨架屏内嵌三点，挂载确认卡即停。
      this.confirmGoalSkeleton();
      const toAppend: GoalDraftCreate[] = drafts;
      setTimeout((): void => {
        for (const d of toAppend) {
          this.appendGoalDraft(d, clarifs);
        }
        this.stopGoalLoading();
      }, 400);
    } else {
      // 信息不充分（闲聊 / 仍需澄清）：判断完成即停 loading，放开输入继续对话
      this.stopGoalLoading();
    }
    const intents: DeleteIntentItem[] = resp.intents ?? [];
    for (const it of intents) {
      const title: string = it.goalTitle ?? '';
      if (title.length === 0) continue;
      const matched: Goal | undefined = this.snapshot.goals.find(
        (g: Goal): boolean => g.title.toLowerCase().includes(title.toLowerCase())
      );
      if (matched !== undefined) {
        this.appendDeleteIntent(matched.id, matched.title);
      }
    }
  }

  private maybeRunCapabilities(): void {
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
    // 轻量门控：高置信闲聊直接跳过能力聚合（不调 LLM、不亮三点、不进硬门判定）
    if (this.isClearlySmallTalk(content)) {
      // 闲聊不进判断期：停掉 dispatch 启动的连续 loading（此时尚无文字、也无卡，直接收尾）
      this.stopGoalLoading();
      return;
    }
    const prior: ChatHistoryItem[] = history.slice(0, lastUserIdx);
    // 取最后一条 AI 文本（流结束后、本轮回复），供后端判断主 LLM 是否仍在追问
    let lastAssistant: string = '';
    for (let i: number = history.length - 1; i >= 0; i--) {
      if (history[i].role === 'ai') {
        const t: string = (history[i].content ?? '').trim();
        if (t.length > 0) {
          lastAssistant = t;
        }
        break;
      }
    }
    const body: CapabilitiesReq = {
      content: content,
      history: prior,
      persona: this.persona,
      trigger: 'STREAM_END',
      last_assistant: lastAssistant
    };
    // 能力聚合是一次 LLM Function Calling 往返；DeepSeek 推理模型首响应偏慢
    // （实测 ~12s，偶发 >30s），必须显式放大 readTimeout，否则吃掉 http.ts 默认 10s 会
    // 在后端回包前触发 operation timeout 并把响应静默丢弃，导致草稿卡永不出现。
    // 后端 function_call httpx timeout 已调至 120s，前端必须 > 后端（150s）否则前端先断。
    // 发消息即进入「AI 判断要素充分性」loading：覆盖 LLM 推理模型首响慢（实测 ~12s，偶发 >30s）
    // 的整个等待期，全程三点跳动 + 输入区禁言。否则：① 长等待期无任何指示，用户以为卡死；
    // ② 禁言未生效时用户趁等待期重复发消息，会再次触发能力聚合，易叠出多张草稿卡。
    this.startGoalLoading();
    post<CapabilitiesResp>('/api/chat/capabilities', body, 150000)
      .then((resp: CapabilitiesResp): void => {
        this.applyCapabilities(resp);
      })
      .catch((): void => {
        // 能力聚合失败（provider 不可用 / 无目标）不影响正常对话
        this.stopGoalLoading();
      });
  }

  // 目标卡片生成 loading：覆盖「LLM 判断要素充分 + 后端抽取/重拆」的等待期；
  // 期间顶部三点跳动 + 输入区禁言；post 返回（出卡/不出卡/失败）即停止。
  private startGoalLoading(): void {
    // P1：三点跳动已由 ThreeDotLoading 子组件（isGoalGenerating 控制其渲染）自带 genTimer 驱动，本页只切开关。
    if (this.isGoalGenerating) {
      return;
    }
    this.isGoalGenerating = true;
  }

  // 确认要出卡时才调用：渲染骨架屏（仿确认卡结构 + shimmer），给用户「卡片即将出现」的预期。
  private confirmGoalSkeleton(): void {
    // P1：骨架屏 shimmer 由 GoalSkeleton 子组件（showSkeleton 控制其渲染）自带 skeletonTimer 驱动
    this.showSkeleton = true;
  }

  stopGoalLoading(): void {
    // P1：三点/genTimer/skeleton 已下沉到 ThreeDotLoading/GoalSkeleton 子组件，本页只切渲染开关。
    this.isGoalGenerating = false;
    this.showSkeleton = false;
  }

  // P1：loadingDots / goalSkeleton / skelBar / skelKr / skelBtn 已随 loading 三点与骨架屏
  // 下沉到 ThreeDotLoading / GoalSkeleton 子组件，本页不再保留这些 @Builder。

  // 消息体渲染（从 ForEach 抽出，便于在「最后一条 AI 回复」上方插入 loading 行）
  @Builder
  private renderMsg(m: ChatMessage): void {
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
          .copyOption(CopyOptions.InApp)
          .onClick(() => { this.suppressCollapse = true; })
      }
      .width('100%')
    } else if (m.kind === 'text') {
      // 占位期间 text 为空（等待期由三点 loading 表示），空文本不渲染气泡
      // P1：流式中的气泡改用 StreamingText 子组件，逐字累积只重绘该气泡（@ObjectLink 订阅 streamBuf），
      // 不再靠 ChatPage 顶层 @State 触发整页 build()。
      // ⚠️ 必须「只要 streamingId 命中就挂载」，不能加 `streamBuf.text.length>0` 守卫：
      // 改 streamBuf.text 是 @Observed 细粒度更新，不会重跑 ChatPage.build()/renderMsg，
      // 若首 token 到达前才挂载，StreamingText 实例根本不会被创建 → 文字永不出现。
      if (m.id === this.streamingId) {
        Column() {
          StreamingText({ buf: this.streamBuf })
        }
        .width('100%')
        .padding({ left: 10, right: 4 })
      } else if ((m.text ?? '').length > 0) {
        Column() {
          Text(m.text ?? '')
            .fontSize(15)
            .fontColor(themeTokens(this.theme).textPrimary)
            .lineHeight(24)
            .width('100%')
            .copyOption(CopyOptions.InApp)
        }
        .width('100%')
        .padding({ left: 10, right: 4 })
      }
    } else if (m.kind === 'draft') {
      this.draftCard(m)
    } else if (m.kind === 'goal_draft') {
      GoalDraftEditor({
        message: m,
        onSave: (id: string, d: GoalDraftCreate): void => { this.saveGoalDraftWithDraft(id, d); },
        onDismiss: (id: string): void => { this.dismissGoalDraftById(id); },
        onFocusIn: (): void => { this.messageScroller.scrollEdge(Edge.Bottom); },
      })
    } else if (m.kind === 'goal_delete') {
      this.goalDeleteCard(m)
    }
  }

  // 最后一条 AI 消息在 this.messages 中的索引（loading 行插入其上方）
  private lastAiIndex(): number {
    for (let i: number = this.messages.length - 1; i >= 0; i--) {
      if (this.messages[i].role === 'ai') {
        return i;
      }
    }
    return -1;
  }

  // P2.4：把抽取草稿渲染为确认卡消息（带澄清清单，供可编辑表单标红必填）
  // 防重：多轮补全场景下，出卡后未保存前继续聊天会再次触发能力聚合并抽到同一目标；
  // 对话流中已有同标题的未处理确认卡时不再追加（后端另有「已创建目标」清单防已保存的重复）。
  private appendGoalDraft(draft: GoalDraftCreate, clarifs: Clarification[]): void {
    for (const m of this.messages) {
      if (m.kind === 'goal_draft' && m.draftTitle === draft.title) {
        return;
      }
    }
    const card: ChatMessage = {
      id: 'gd' + Date.now().toString(),
      role: 'ai',
      kind: 'goal_draft',
      draftTitle: draft.title,
      goalType: draft.type,
      polaris: draft.polaris,
      dueDays: draft.dueDays,
      draft: draft,
      clarifications: clarifs,
    };
    this.messages.push(card);
    this.messages = [...this.messages];
    setTimeout(() => { this.scrollToBottom(); }, 50);
  }

  // P2.4：确认卡「存为目标」→ 落库 + 移除卡片
  private saveGoalDraft(m: ChatMessage): void {
    // 用编辑器回写的完整草稿（含 krs/actions/startDate/endDate）；无草稿则裁剪兜底。
    const draft: GoalDraftCreate = m.draft ?? {
      title: m.draftTitle ?? '',
      type: m.goalType ?? 'short',
      polaris: m.polaris,
      dueDays: m.dueDays,
    };
    goalRepository.createGoal(draft)
      .then((): void => {
        // 聚焦刚保存的目标：让日检视卡片即时反映新目标（左滑滚动条由快照 seam 自动刷新）
        // ⑨ .then 回调里 @StorageLink 可能尚未 flush，直接读仓库源取最新长度
        const len: number = goalRepository.getGoals().length;
        this.rebuildCheckInOrder();
        // 新建目标必为未打卡，重排后落到未打卡组；定位到首张（首个未打卡）以即时聚焦
        this.checkInIndex = 0;
        this.dismissGoalDraft(m);
        // A3：提交后让 AI 继续输出一段目标总结（流式），替代原 toast
        this.streamGoalSummary(draft);
      })
      .catch((): void => {
        promptAction.showToast({ message: '保存失败，请重试' });
      });
  }

  // A3：目标存为星图后，复用 /api/chat/stream 让 AI 真正「继续输出」一段温暖总结。
  // 不把合成 prompt 作为用户消息写入 this.messages（避免污染后续真实对话历史），
  // 仅借流式接口把回答渲染成一条 AI 文本气泡。
  private streamGoalSummary(draft: GoalDraftCreate): void {
    const summaryAiId: string = 'as' + Date.now().toString();
    // 用空文本占位 + 三点 loading 表示「总结中」，替代原静态文字「正在总结…」
    this.messages.push({ id: summaryAiId, role: 'ai', kind: 'text', text: '' });
    this.messages = [...this.messages];
    this.scrollToBottom();
    this.saveMessages();
    this.startGoalLoading();
    const planSteps: string[] = [];
    for (const kr of (draft.krs ?? [])) {
      planSteps.push(kr.title);
      for (const m of (kr.milestones ?? [])) {
        planSteps.push('  · ' + m.title);
      }
    }
    for (const a of (draft.actions ?? [])) {
      planSteps.push(a.title);
    }
    const horizon: string = draft.type === 'short'
      ? (draft.dueDays != null ? `预计 ${draft.dueDays} 天` : '短期冲刺')
      : (draft.endDate ?? '长期目标');
    const content: string =
      '用户刚刚创建了一个目标，请给一段温柔而有画面感的总结（2-3 句，像朋友一样，不要罗列字段名）：\n' +
      `标题：${draft.title}\n类型：${draft.type}\n北极星内核：${draft.polaris ?? '（未填写）'}\n` +
      `周期：${horizon}\n行动计划：${planSteps.join('、') || '（待补充）'}\n` +
      '请呼应它北极星内核里的那句话，点出这个目标对 ta 的意义，并轻轻鼓励 ta 从第一步开始。';
    const history: ChatHistoryItem[] = this.buildChatHistory();
    // A1：网络层已抽到 ChatSession；目标总结流用友好兜底文案（onSummaryTokenFailed），且不触发能力聚合（skipCaps）。
    new ChatSession(this.makeSessionCallbacks()).send(content, summaryAiId, {
      historyOverride: history,
      skipCaps: true,
      onTokenFetchFailed: (id: string): void => this.onSummaryTokenFailed(id),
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
    setTimeout(() => { this.scrollToBottom(); }, 50);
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
        // ⑨ 删除后日检视聚焦索引可能越界（@StorageLink 可能尚未 flush，直接读仓库源取最新长度），回退到末尾避免崩溃
        const goalsLen: number = goalRepository.getGoals().length;
        if (this.checkInIndex >= goalsLen) {
          this.checkInIndex = Math.max(0, goalsLen - 1);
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

// 语音录制中的声波动画：按压式录音态显示在输入框位置，替代 TextInput
@Component
struct VoiceWave {
  private static readonly BAR_COUNT: number = 7;        // 竖条数量
  private static readonly BAR_WIDTH: number = 4;        // 单根竖条宽度(vp)
  private static readonly BAR_BASE_H: number = 8;       // 竖条最小高度(vp)
  private static readonly BAR_AMP_H: number = 20;       // 竖条振幅(vp)，决定跳动幅度
  private static readonly BAR_GAP: number = 5;          // 竖条间距(vp)
  private static readonly BAR_RADIUS: number = 2;       // 竖条圆角(vp)
  private static readonly PHASE_OFFSET: number = 0.6;   // 相邻竖条相位差，形成波浪错落
  private static readonly PHASE_STEP: number = 0.45;    // 每帧相位步进
  private static readonly TICK_MS: number = 130;        // 律动刷新间隔(ms)，需与下方 .animation 时长一致
  private static readonly WAVE_OPACITY: number = 0.9;   // 波形色透明度
  private static readonly AURORA_TOP: number = 0x4BE1C0;  // 极光·青（波形顶）
  private static readonly AURORA_MID: number = 0x5B8DEF;  // 极光·蓝（波形中）
  private static readonly AURORA_BOT: number = 0xB15BE8;  // 极光·紫（波形底）

  @State phase: number = 0;       // 动画相位：setInterval 递增，驱动各竖条高度律动
  private timer: number = -1;     // 律动定时器句柄，aboutToDisappear 中清理避免泄漏

  build(): void {
    Row({ space: VoiceWave.BAR_GAP }) {
      // 高度依赖简单 @State phase 在 build 期计算，规避「@State 数组元素替换在异步回调不刷」的坑
      ForEach([0, 1, 2, 3, 4, 5, 6], (i: number) => {
        Column()
          .width(VoiceWave.BAR_WIDTH)
          .height(VoiceWave.BAR_BASE_H + VoiceWave.BAR_AMP_H * Math.abs(Math.sin(this.phase + i * VoiceWave.PHASE_OFFSET)))
          .borderRadius(VoiceWave.BAR_RADIUS)
          .linearGradient({
            angle: 270,
            colors: [
              [VoiceWave.AURORA_TOP, 0.0],
              [VoiceWave.AURORA_MID, 0.5],
              [VoiceWave.AURORA_BOT, 1.0],
            ]
          })
          .opacity(VoiceWave.WAVE_OPACITY)
          .animation({ duration: VoiceWave.TICK_MS, curve: Curve.EaseInOut })
      }, (i: number) => i.toString())
    }
    .alignItems(VerticalAlign.Center)
  }

  aboutToAppear(): void {
    this.timer = setInterval((): void => {
      this.phase += VoiceWave.PHASE_STEP;
    }, VoiceWave.TICK_MS);
  }

  aboutToDisappear(): void {
    if (this.timer !== -1) {
      clearInterval(this.timer);
      this.timer = -1;
    }
  }
}

// P2.4：目标草稿确认向导组件（Swiper 逐题询问）。
// 每题给「AI 建议默认值」与「自己填写」两个选项，选完自动左滑下一题，可右滑返回重选；
// 末页回传 assemble() 拼回的 GoalDraftCreate 由 ChatPage 落库。
type DraftInputKind = 'text' | 'textarea' | 'number';

// 目标确认向导的逐题模型：每题给「AI 建议默认值」+「自己填写」两个选项
interface DraftQuestion {
  id: string;
  label: string;          // 问题文案
  defaultText: string;    // AI 建议默认值（选项 A）
  inputType: DraftInputKind;
}

@Component
struct GoalDraftEditor {
  @StorageLink('theme') theme: string = 'liquid';        // 与 ChatPage 同源，保证主题色一致
  message: ChatMessage = { id: '', role: 'ai', kind: 'goal_draft' };  // 确认卡消息（含 draft + clarifications）
  onSave: (id: string, d: GoalDraftCreate) => void = () => {};
  onDismiss: (id: string) => void = () => {};

  @State questions: DraftQuestion[] = [];
  @State answers: string[] = [];          // 各问题当前取值（''=未作答，默认用 AI 建议）
  @State actionItems: ActionItem[] = [];  // 短期：行动清单（可编辑/增删/勾选完成）
  @State krItems: KRItem[] = [];          // 长期：KR 树（可编辑/增删，KR 含量化值与关键步骤）
  @State krTitleEditing: number = -1;     // 双击进入编辑的 KR 标题索引（-1=无）
  @State krExpanded: number = -1;         // 手风琴展开态的 KR 索引（-1=全收起）
  @State krMsEditing: string = '';        // 双击进入编辑的关键步骤标识 'krIdx_mIdx'（''=无）
  @State currentIndex: number = 0;        // Swiper 当前页索引（含结构步+末页），驱动步骤进度与「上一步」
  private isLong: boolean = false;        // 由草稿 type 决定结构编辑器类型
  onFocusIn?: () => void;                  // 输入框获焦：让父组件把消息滚到键盘上方
  private swiperController: SwiperController = new SwiperController();

  aboutToAppear(): void {
    const d: GoalDraftCreate | undefined = this.message.draft;
    if (!d) return;
    this.isLong = d.type === 'long';
    const timeDefault: string = d.type === 'short'
      ? (d.dueDays != null ? d.dueDays.toString() : '7')
      : (d.endDate ?? '');
    const timeLabel: string = d.type === 'short' ? '预计多久能完成？' : '预计什么时候达成？';
    this.questions = [
      { id: 'title', label: '这个目标叫什么？', defaultText: d.title ?? '', inputType: 'text' },
      { id: 'polaris', label: '它为什么重要？', defaultText: d.polaris ?? '', inputType: 'textarea' },
      { id: 'time', label: timeLabel, defaultText: timeDefault, inputType: d.type === 'short' ? 'number' : 'text' },
    ];
    // 初始化为空，由用户逐题选择（AI 建议值见 defaultText；选 A 即写入）
    this.answers = this.questions.map((q: DraftQuestion): string => '');
    // 结构编辑器：按类型预填 AI 建议草案（拷贝，避免改到草稿源）；为空则给一行占位，列表永不空白。
    if (this.isLong) {
      const init: KRItem[] = (d.krs ?? []).map((k: KRItem): KRItem => ({
        title: k.title,
        // ⚠️ 后端 KRValues 三个数值字段是 Optional，草稿 JSON 可能带 null（类型标 number 但运行时是 null），
        // 必须逐字段归一化，否则渲染层 .toString() 直接闪退（TypeError: Cannot read property toString of null）。
        kr: k.kr
          ? { startValue: this.numOr(k.kr.startValue, 0), currentValue: this.numOr(k.kr.currentValue, 0), targetValue: this.numOr(k.kr.targetValue, 1), unit: k.kr.unit ?? '' }
          : { startValue: 0, currentValue: 0, targetValue: 1, unit: '' },
        milestones: ((): KRMilestone[] => {
          const ms: KRMilestone[] = (k.milestones ?? []).map((m: KRMilestone): KRMilestone => ({
            title: m.title, status: m.status ?? 'todo', note: m.note, orderIndex: m.orderIndex
          }));
          // 防御：后端已保证 KR 带 M，但为避免任何空 M 的 KR 在创建卡里空白，至少留一行可编辑起点
          return ms.length > 0 ? ms : [{ title: '', status: 'todo' as KRMilestoneStatus }];
        })(),
      }));
      this.krItems = init.length > 0 ? init : [{
        title: '',
        kr: { startValue: 0, currentValue: 0, targetValue: 1, unit: '' },
        milestones: [{ title: '', status: 'todo' }],
      }];
    } else {
      const init: ActionItem[] = (d.actions ?? []).map((a: ActionItem): ActionItem => ({ title: a.title, done: a.done }));
      this.actionItems = init.length > 0 ? init : [{ title: '', done: false }];
    }
  }

  // 选完一项：记录答案并自动左滑到下一页（用户也可右滑返回重新选）
  private choose(idx: number, value: string): void {
    const a: string[] = [...this.answers];
    a[idx] = value;
    this.answers = a;
    this.swiperController.showNext();
  }

  // —— 行动清单编辑（短期）：改 / 勾选 / 删 / 加（整体重赋值触发 @State 刷新）——
  private editAction(i: number, v: string): void {
    const next: ActionItem[] = [...this.actionItems];
    const a: ActionItem = next[i];
    next[i] = { title: v, done: a.done };
    this.actionItems = next;
  }

  private toggleAction(i: number): void {
    const next: ActionItem[] = [...this.actionItems];
    const a: ActionItem = next[i];
    next[i] = { title: a.title, done: !a.done };
    this.actionItems = next;
  }

  private removeAction(i: number): void {
    if (this.actionItems.length <= 1) return; // 至少保留一项，避免列表空白
    this.actionItems = this.actionItems.filter((_a: ActionItem, idx: number): boolean => idx !== i);
  }

  private addAction(): void {
    this.actionItems = [...this.actionItems, { title: '', done: false }];
  }

  // 数值空值归一化：后端 KRValues 字段为 Optional，JSON 反序列化后可能是 null/undefined（类型标 number 但运行时不是），
  // 渲染前必须落到安全数字，避免 null.toString() 闪退。
  private numOr(v: number | null | undefined, fallback: number): number {
    return (v === null || v === undefined || isNaN(v)) ? fallback : v;
  }

  // —— KR 树编辑（长期）：KR 标题 / 关键步骤（量化值仅后端计算，前端不展示不编辑）——
  private editKrTitle(i: number, v: string): void {
    const next: KRItem[] = [...this.krItems];
    const kr: KRItem = next[i];
    next[i] = { title: v, kr: kr.kr, milestones: kr.milestones };
    this.krItems = next;
  }

  private editKrMilestoneTitle(krIdx: number, mIdx: number, v: string): void {
    const next: KRItem[] = [...this.krItems];
    const kr: KRItem = next[krIdx];
    const ms: KRMilestone[] = kr.milestones ?? [];
    const nm: KRMilestone[] = [...ms];
    const m: KRMilestone = nm[mIdx];
    nm[mIdx] = { title: v, status: m.status ?? 'todo', note: m.note, orderIndex: m.orderIndex };
    next[krIdx] = { title: kr.title, kr: kr.kr, milestones: nm };
    this.krItems = next;
  }

  private cycleKrMilestoneStatus(krIdx: number, mIdx: number): void {
    const next: KRItem[] = [...this.krItems];
    const kr: KRItem = next[krIdx];
    const ms: KRMilestone[] = kr.milestones ?? [];
    const nm: KRMilestone[] = [...ms];
    const m: KRMilestone = nm[mIdx];
    const cur: KRMilestoneStatus = m.status ?? 'todo';
    const nxt: KRMilestoneStatus = cur === 'todo' ? 'active' : (cur === 'active' ? 'done' : 'todo');
    nm[mIdx] = { title: m.title, status: nxt, note: m.note, orderIndex: m.orderIndex };
    next[krIdx] = { title: kr.title, kr: kr.kr, milestones: nm };
    this.krItems = next;
  }

  private addKrMilestone(krIdx: number): void {
    const next: KRItem[] = [...this.krItems];
    const kr: KRItem = next[krIdx];
    const ms: KRMilestone[] = kr.milestones ?? [];
    const nm: KRMilestone[] = [...ms, { title: '', status: 'todo' as KRMilestoneStatus }];
    next[krIdx] = { title: kr.title, kr: kr.kr, milestones: nm };
    this.krItems = next;
    this.krMsEditing = '';
  }

  private removeKrMilestone(krIdx: number, mIdx: number): void {
    const ms: KRMilestone[] = this.krItems[krIdx].milestones ?? [];
    if (ms.length <= 1) return; // 至少保留一项
    const next: KRItem[] = [...this.krItems];
    const kr: KRItem = next[krIdx];
    const nm: KRMilestone[] = (kr.milestones ?? []).filter((_m: KRMilestone, idx: number): boolean => idx !== mIdx);
    next[krIdx] = { title: kr.title, kr: kr.kr, milestones: nm };
    this.krItems = next;
    this.krMsEditing = '';
  }

  private addKr(): void {
    this.krItems = [...this.krItems, {
      title: '',
      kr: { startValue: 0, currentValue: 0, targetValue: 1, unit: '' },
      milestones: [{ title: '', status: 'todo' as KRMilestoneStatus }],
    }];
    this.krTitleEditing = -1;
    this.krExpanded = this.krItems.length - 1; // 自动展开新加的 KR 方便立即编辑
    this.krMsEditing = '';
  }

  private removeKr(i: number): void {
    if (this.krItems.length <= 1) return; // 至少保留一项
    this.krItems = this.krItems.filter((_k: KRItem, idx: number): boolean => idx !== i);
    this.krTitleEditing = -1;
    this.krExpanded = -1;
    this.krMsEditing = '';
  }

  // 由逐题答案 + 可编辑结构拼回后端 GoalCreate 结构（未改的题沿用 AI 默认）
  private assemble(): GoalDraftCreate {
    const src: GoalDraftCreate | undefined = this.message.draft;
    const out: GoalDraftCreate = {
      title: this.answers[0] ? this.answers[0] : (src?.title ?? ''),
      type: src?.type ?? 'short',
      polaris: this.answers[1] ? this.answers[1] : (src?.polaris ?? ''),
    };
    // 时间：短期 dueDays / 长期 endDate
    if (out.type === 'short') {
      const n: number = parseInt(this.answers[2], 10);
      out.dueDays = isNaN(n) ? src?.dueDays : n;
    } else {
      const ed: string = this.answers[2] ?? '';
      if (ed.length > 0) { out.endDate = ed; }
    }
    // 结构：按类型采用可编辑列表（已预填 AI 建议草案），过滤空项
    if (out.type === 'short') {
      const acts: ActionItem[] = this.actionItems
        .map((a: ActionItem): ActionItem => ({ title: a.title, done: a.done }))
        .filter((a: ActionItem): boolean => (a.title ?? '').trim().length > 0);
      out.actions = acts.length > 0 ? acts : (src?.actions ?? []);
      out.krs = [];
    } else {
      const krs: KRItem[] = this.krItems
        .map((k: KRItem): KRItem => ({ title: k.title, kr: k.kr, milestones: k.milestones }))
        .filter((k: KRItem): boolean => (k.title ?? '').trim().length > 0);
      out.krs = krs.length > 0 ? krs : (src?.krs ?? []);
      out.actions = [];
    }
    out.startDate = src?.startDate;
    return out;
  }

  build() {
    Column({ space: 8 }) {
      // 顶部：返回上一步 + 步骤进度（总页数 = 问题数 + 1 末页，build 内联计算避免 getter 在 struct 中取数失效）
      Row({ space: 8 }) {
        if (this.currentIndex > 0) {
          Text('‹ 上一步')
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
            .onClick((): void => { this.swiperController.showPrevious(); })
        }
        Text(`第 ${this.currentIndex + 1} / ${this.questions.length + 2} 步`)
          .fontSize(12)
          .fontColor(themeTokens(this.theme).textSecondary)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
      }
      .width('100%')
      .padding({ left: 4, right: 4 })

      Swiper(this.swiperController) {
        ForEach(this.questions, (q: DraftQuestion, idx: number): void => {
          Column({ space: 14 }) {
            Text(q.label)
              .fontSize(16)
              .fontWeight(FontWeight.Medium)
              .fontColor(themeTokens(this.theme).textPrimary)
              .alignSelf(ItemAlign.Start)

            // 选项 A：AI 建议的默认值
            this.optionCard('建议', q.defaultText, this.answers[idx] === q.defaultText, (): void => {
              this.choose(idx, q.defaultText);
            })

            // 选项 B：自己填写（空输入框）
            Column({ space: 6 }) {
              if (q.inputType === 'textarea') {
                TextArea({ text: this.answers[idx] })
                  .width('100%')
                  .height(72)
                  .backgroundColor($r('app.color.card_bg'))
                  .onFocus((): void => { this.onFocusIn?.(); })
                  .onChange((v: string): void => { this.setAnswer(idx, v); })
              } else {
                TextInput({ text: this.answers[idx], placeholder: '自己填写' })
                  .width('100%')
                  .type(q.inputType === 'number' ? InputType.Number : InputType.Normal)
                  .backgroundColor($r('app.color.card_bg'))
                  .onFocus((): void => { this.onFocusIn?.(); })
                  .onChange((v: string): void => { this.setAnswer(idx, v); })
              }
              Button('用这个', { type: ButtonType.Normal })
                .height(34).fontSize(13)
                .fontColor(uiTokens.userBubbleText)
                .backgroundColor($r('app.color.accent_blue'))
                .borderRadius(17)
                .onClick((): void => {
                  if ((this.answers[idx] ?? '').length > 0) { this.choose(idx, this.answers[idx]); }
                })
            }
            .alignSelf(ItemAlign.Start)
            .width('100%')
          }
          .padding(16)
          .width('100%')
          .justifyContent(FlexAlign.Start)
        }, (q: DraftQuestion): string => q.id)

        // 结构步：按类型渲染 KR 树 / 行动清单（可编辑增删改）
        if (this.isLong) {
          this.krStep()
        } else {
          this.actionStep()
        }

        // 末页：核对并保存
        Column({ space: 16 }) {
          Text('都准备好了')
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor(themeTokens(this.theme).textPrimary)
          Text('核对一下，没问题就把它存为星图目标。')
            .fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
          Button('存为星图目标', { type: ButtonType.Normal })
            .width('100%').height(40).fontSize(14)
            .fontColor(uiTokens.userBubbleText)
            .backgroundColor($r('app.color.accent_blue'))
            .borderRadius(20)
            .onClick((): void => { this.onSave(this.message.id, this.assemble()); })
          Button('忽略', { type: ButtonType.Normal })
            .width('100%').height(36).fontSize(13)
            .fontColor(themeTokens(this.theme).textSecondary)
            .backgroundColor(themeTokens(this.theme).bubbleAi)
            .borderRadius(18)
            .onClick((): void => { this.onDismiss(this.message.id); })
        }
        .padding(20)
        .width('100%')
        .justifyContent(FlexAlign.Center)
      }
      .width('100%')
      .constraintSize({ minHeight: 220 })   // 自适应内容高度；minHeight 兜底防测量失败塌成 0
      .indicator(false)
      .loop(false)
      .onChange((idx: number): void => { this.currentIndex = idx; })
    }
    .padding(12)
    .backgroundColor(themeTokens(this.theme).bubbleAi)
    .borderRadius(16)
  }

  // 行动清单步（短期）：每项 = 完成勾选 + 可编辑输入框 + 删除（多于 1 项时）；底部「添加一步」。
  @Builder
  actionStep() {
    Column({ space: 14 }) {
      Text('打算怎么推进？（列出行动清单）')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(themeTokens(this.theme).textPrimary)
        .alignSelf(ItemAlign.Start)

      ForEach(this.actionItems, (a: ActionItem, i: number): void => {
        Row({ space: 8 }) {
          Text(a.done ? '✓' : '○')
            .fontSize(16)
            .fontColor(a.done ? SUCCESS_GREEN : themeTokens(this.theme).textTertiary)
            .onClick((): void => { this.toggleAction(i); })
          TextInput({ text: a.title, placeholder: '这一步要做什么' })
            .layoutWeight(1)
            .backgroundColor($r('app.color.card_bg'))
            .onFocus((): void => { this.onFocusIn?.(); })
            .onChange((v: string): void => { this.editAction(i, v); })
          if (this.actionItems.length > 1) {
            Text('×')
              .fontSize(20)
              .fontColor(themeTokens(this.theme).textTertiary)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .onClick((): void => { this.removeAction(i); })
          }
        }
        .width('100%')
      }, (a: ActionItem, i: number): string => 'act_' + i.toString())

      Button('＋ 添加一步', { type: ButtonType.Normal })
        .width('100%').height(36).fontSize(13)
        .fontColor(uiTokens.accentGold)
        .backgroundColor(themeTokens(this.theme).bubbleAi)
        .borderRadius(18)
        .onClick((): void => { this.addAction(); })
    }
    .padding(16)
    .width('100%')
    .justifyContent(FlexAlign.Start)
  }

  // KR 树步（长期）：默认只读文本（紧凑），双击文字进入编辑态。
  // 行为型 KR（如「1项」占位）无意义量化行直接隐藏；有效量化（如「3 首」）以紧凑文本展示、双击展开编辑。
  @Builder
  krStep() {
    Column({ space: 14 }) {
      Text('关键结果怎么拆？（KR + 关键步骤）')
        .fontSize(16)
        .fontWeight(FontWeight.Medium)
        .fontColor(themeTokens(this.theme).textPrimary)
        .alignSelf(ItemAlign.Start)
      ForEach(this.krItems, (kr: KRItem, i: number): void => {
        Column({ space: 8 }) {
          // KR 头部：展开箭头 + 标题（双击编辑）+ 删除
          Row({ space: 8 }) {
            Text(this.krExpanded === i ? '▾' : '▸')
              .fontSize(14)
              .fontColor(themeTokens(this.theme).textTertiary)
              .onClick((): void => { this.krExpanded = this.krExpanded === i ? -1 : i; })
            if (this.krTitleEditing === i) {
              TextInput({ text: kr.title, placeholder: '关键结果，如「总分 7.0」' })
                .layoutWeight(1)
                .backgroundColor($r('app.color.card_bg'))
                .onFocus((): void => { this.onFocusIn?.(); })
                .onChange((v: string): void => { this.editKrTitle(i, v); })
                .onBlur((): void => { this.krTitleEditing = -1; })
                .focusOnTouch(true)
            } else {
              Text(kr.title ? kr.title : '（未命名关键结果）')
                .fontSize(15)
                .fontColor(themeTokens(this.theme).textPrimary)
                .layoutWeight(1)
                .gesture(TapGesture({ count: 2 }).onAction((): void => { this.krTitleEditing = i; }))
            }
            if (this.krItems.length > 1) {
              Text('×')
                .fontSize(20)
                .fontColor(themeTokens(this.theme).textTertiary)
                .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                .onClick((): void => { this.removeKr(i); })
            }
          }
          .width('100%')
          // 展开态：关键步骤编辑列表；收起态：轻提示（KR 量化值仅后端计算，草稿卡不展示）
          if (this.krExpanded === i) {
            Column({ space: 4 }) {
              ForEach(kr.milestones ?? [], (m: KRMilestone, mi: number): void => {
                Row({ space: 6 }) {
                  Text(m.status === 'done' ? '✓' : (m.status === 'active' ? '●' : '○'))
                    .fontSize(14)
                    .fontColor(milestoneColor(m.status ?? 'todo'))
                    .onClick((): void => { this.cycleKrMilestoneStatus(i, mi); })
                  if (this.krMsEditing === `${i}_${mi}`) {
                    TextInput({ text: m.title, placeholder: '关键步骤' })
                      .layoutWeight(1)
                      .backgroundColor($r('app.color.card_bg'))
                      .onFocus((): void => { this.onFocusIn?.(); })
                      .onChange((v: string): void => { this.editKrMilestoneTitle(i, mi, v); })
                      .onBlur((): void => { this.krMsEditing = ''; })
                      .focusOnTouch(true)
                  } else {
                    Text(m.title ? m.title : '（未命名步骤）')
                      .fontSize(13)
                      .fontColor(m.status === 'todo' ? themeTokens(this.theme).textTertiary : themeTokens(this.theme).textPrimary)
                      .layoutWeight(1)
                      .gesture(TapGesture({ count: 2 }).onAction((): void => { this.krMsEditing = `${i}_${mi}`; }))
                  }
                  if ((kr.milestones ?? []).length > 1) {
                    Text('×')
                      .fontSize(18)
                      .fontColor(themeTokens(this.theme).textTertiary)
                      .onClick((): void => { this.removeKrMilestone(i, mi); })
                  }
                }
                .width('100%')
              }, (m: KRMilestone, mi: number): string => 'krm_' + i.toString() + '_' + mi.toString())
              Button('＋ 添加关键步骤', { type: ButtonType.Normal })
                .width('100%').height(30).fontSize(12)
                .fontColor(uiTokens.accentGold)
                .backgroundColor(themeTokens(this.theme).bubbleAi)
                .borderRadius(15)
                .onClick((): void => { this.addKrMilestone(i); })
            }
            .width('100%')
          } else {
            Text(`${kr.milestones?.length ?? 0} 个关键步骤`)
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textTertiary)
              .alignSelf(ItemAlign.Start)
              .onClick((): void => { this.krExpanded = i; })
          }
        }
        .width('100%')
        .padding(10)
        .backgroundColor(themeTokens(this.theme).bubbleAi)
        .borderRadius(12)
      }, (kr: KRItem, i: number): string => 'kr_' + i.toString())
      Button('＋ 添加关键结果', { type: ButtonType.Normal })
        .width('100%').height(36).fontSize(13)
        .fontColor(uiTokens.accentGold)
        .backgroundColor(themeTokens(this.theme).bubbleAi)
        .borderRadius(18)
        .onClick((): void => { this.addKr(); })
    }
    .padding(16)
    .width('100%')
    .justifyContent(FlexAlign.Start)
  }

  @Builder
  optionCard(tag: string, text: string, selected: boolean, onClick: () => void) {
    Row({ space: 8 }) {
      Text(tag)
        .fontSize(11)
        .fontColor(uiTokens.accentGold)
        .border({ width: 0.5, color: uiTokens.accentGoldSoft })
        .borderRadius(8)
        .padding({ left: 6, right: 6, top: 2, bottom: 2 })
      Text(text)
        .fontSize(14)
        .fontColor(themeTokens(this.theme).textPrimary)
        .flexShrink(1)
        .maxLines(3)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding(12)
    .border({ width: selected ? 1 : 0.5, color: selected ? uiTokens.accentGold : themeTokens(this.theme).textTertiary })
    .borderRadius(12)
    .backgroundColor(selected ? uiTokens.accentGoldSoft : $r('app.color.card_bg'))
    .onClick(onClick)
  }

  private setAnswer(idx: number, v: string): void {
    const a: string[] = [...this.answers];
    a[idx] = v;
    this.answers = a;
  }
}

// A1：ChatSession 的回调用 class 实现，而非对象字面量——彻底规避 arkts-no-untyped-obj-literals
// (10605038)。实测该 ArkTS 版本不把 interface 对象字面量（即便 `as X` 或变量注解 `const x: X`）当作
// 合法类型上下文，唯独 class 实例被认可。class 持有 ChatPage 引用，把原 streamOnce 各分支逻辑搬到
// 方法体内（逻辑零变化），经 this.page 访问 ChatPage 的公开字段与处理方法。
class ChatPageSessionCallbacks implements ChatSessionCallbacks {
  private page: ChatPage;

  constructor(page: ChatPage) {
    this.page = page;
  }

  onStart(aiId: string): void {
    // 流式绑定（唯一数据源）：把占位气泡挂到 streamBuf 并重置缓冲。
    // 旧 streamOnce 在开头直接写这两个字段；抽出 ChatSession 后，由 onStart 在 requestInStream
    // 发起前回调此处，dispatchUserText / doRetry / streamGoalSummary 三处调用方共用，不再各自手写。
    this.page.streamingId = aiId;
    this.page.streamBuf.text = '';
  }

  onToken(rawText: string): void {
    // 直接累积到 @Observed 对象 streamBuf.text，@ObjectLink 订阅的 StreamingText 气泡局部重绘逐字刷新，
    // 不触发 ChatPage 整页 build()（P1：绕开“数组元素替换在异步回调不刷”的坑）。
    this.page.streamBuf.text += rawText;
    this.page.scrollToBottom();
  }

  onComplete(aiId: string, accumulated: string, skipCaps: boolean): void {
    this.page.finishStream(aiId, accumulated, skipCaps);
  }

  onCapabilities(payload: Record<string, Object>): void {
    // 方案 1：流内编排带回的能力块（与 /api/chat/capabilities 响应同构），透传给 ChatPage 暂存，
    // 由 finishStream 直接渲染，省去旧路径的第二轮 HTTP + 第二轮 LLM。
    // payload 来自 JSON.parse，静态类型为 Record<string, Object>；逐字段从 Object 下转型后显式
    // 构造 CapabilitiesResp，避免对 interface 直接 as（属性不重叠触发 10505001）或 as unknown（触发 10605008）。
    const drafts: GoalDraftCreate[] | null = (payload['drafts'] as GoalDraftCreate[]) ?? null;
    const intents: DeleteIntentItem[] | null = (payload['intents'] as DeleteIntentItem[]) ?? null;
    const clarifications: Clarification[] = (payload['clarifications'] as Clarification[]) ?? [];
    this.page.pendingCapabilities = { drafts: drafts, intents: intents, clarifications: clarifications };
  }

  onInterrupted(aiId: string, partialText: string, userText: string): void {
    // 流式中断（已收到部分内容）：把半截内容固化进 messages，再显示重试提示
    const idx: number = this.page.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx >= 0) {
      this.page.messages[idx] = { id: aiId, role: 'ai', kind: 'text', text: partialText };
      this.page.messages = [...this.page.messages];
    }
    this.page.streamingId = '';
    this.page.streamBuf.text = '';
    this.page.retryUserText = userText;
    this.page.retryId = aiId;
    // 连续 loading 下必须显式收尾，否则 isGoalGenerating 卡 true→三点+禁言不消失
    this.page.stopGoalLoading();
  }

  buildHistory(aiId: string): ChatHistoryItem[] {
    // 组装多轮上下文（同 P2.1 非流式逻辑）；遇到本回填报位置即止，跳过错误/占位
    const history: ChatHistoryItem[] = [];
    for (const m of this.page.messages) {
      if (m.id === aiId) break;
      if (m.kind !== 'text') continue;
      if (!m.text) continue;
      if (m.text.startsWith('[AI 暂时无法回复]')) continue;
      if (m.text === '正在思考…') continue;
      history.push({ role: m.role, content: m.text });
    }
    return history;
  }

  getPersona(): string {
    return this.page.persona;
  }

  onTokenFetchFailed(aiId: string): void {
    // 获取 token 失败：占位直接转错误
    const idx: number = this.page.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx >= 0) {
      this.page.messages.splice(idx, 1, {
        id: aiId + '_r',
        role: 'ai',
        kind: 'text',
        text: '[AI 暂时无法回复] 登录失效，请重启应用',
      });
    }
    this.page.streamingId = '';
    this.page.streamBuf.text = '';
    this.page.stopGoalLoading();
    this.page.saveMessages();
  }

  onSessionExpired(aiId: string): void {
    // 未收到任何数据 → 会话过期，触发重登流程（清 token + 回入口页），不再静默游客降级
    onSessionExpired();
    const idx: number = this.page.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx >= 0) {
      this.page.messages.splice(idx, 1, {
        id: aiId + '_r', role: 'ai', kind: 'text',
        text: '[AI 暂时无法回复] 登录已失效，请重新登录',
      });
      this.page.messages = [...this.page.messages];
      this.page.saveMessages();
    }
  }

  onFatal(aiId: string, message: string): void {
    // 已重试过仍然失败 → 显示错误
    const idx: number = this.page.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
    if (idx >= 0) {
      this.page.messages.splice(idx, 1, {
        id: aiId + '_r', role: 'ai', kind: 'text',
        text: '[AI 暂时无法回复] ' + message,
      });
      this.page.messages = [...this.page.messages];
      this.page.saveMessages();
    }
    this.page.streamingId = '';
    this.page.streamBuf.text = '';
    // 终态错误（已重试仍失败）：连续 loading 下显式收尾，避免三点+禁言卡死
    this.page.stopGoalLoading();
  }
}
