// 对话页（F1 创建 / F2 打开即达 / F4 纠偏 / 周检视 的统一入口，对齐手机版 2a/2c/2d/2e）
import { ChatMessage, Clarification, DraftStep, Goal, GoalDraftCreate, GoalType, Health, MilestoneInput, PlanItem, TodayStatus, TodayTask, Deviation, DeviationType, DeviationSeverity } from '../models';
import { themeTokens, uiTokens } from '../theme';
import { healthColor, capsuleHealthColor, goalStatusText, formatDueDays, SUCCESS_GREEN } from '../utils/goalLogic';
import { goalRepository, RepoSnapshot, EMPTY_REPO_SNAPSHOT } from '../data/GoalRepository';
import { getApiBaseUrl, post } from '../data/http';
import { ensureAuthToken, onSessionExpired } from '../data/auth';
import { http } from '@kit.NetworkKit';
import { SseParser, SseEvent } from '../utils/SseParser';
import { promptAction } from '@kit.ArkUI';
import { KeyboardAware } from '../components/KeyboardAware';
import { MascotStar } from '../components/MascotStar';
import { preferences } from '@kit.ArkData';
import { abilityAccessCtrl, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { audio } from '@kit.AudioKit';
import { speechRecognizer } from '@kit.CoreSpeechKit';


// 对话请求/响应（P2：接 /api/chat；P2.1：多轮上下文 + 人设）
interface ChatHistoryItem {
  role: string; // 'user' | 'ai'
  content: string;
}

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
  // ⑨ 应用级快照：仓库独占写，本页经 @StorageLink 单向读（I6）；todayStatusVersion 替代 checkInTick hack
  @StorageLink('repoSnapshot')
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
  private dateTimer: number = -1;
  private statusTimer: number = -1;
  private messageScroller: Scroller = new Scroller(); // 消息列表滚动控制器：发送消息 / AI 流式回复后滚到底部
  @State showJumpBtn: boolean = false;   // 上滑超过一屏时显示「回到底部」悬浮按钮
  @State scrollViewportH: number = 0;   // 消息区可视高度(vp)，用于判定「离底是否超过一屏」
  private maxScrollY: number = 0;       // 已观测到的最大滚动偏移（贴底位置），用于计算离底距离
  private firstScrollSettled: boolean = false; // 首次进入的自动滚底是否完成；完成前强制隐藏回底按钮，避免加载/滚底过程闪现箭头
  @State streamingId: string = '';        // 当前正在流式渲染的 AI 消息 id；气泡据此绑定 streamingText（简单 @State 在 dataReceive 回调里已验证可实时刷 UI，绕开“数组元素替换在异步回调不刷”的坑）
  @State streamingText: string = '';      // 流式增量实时累积文本（@State string，dataReceive 里直接 += 即可逐字刷 UI）
  private inputController: TextInputController = new TextInputController(); // 输入框控制器：发送后 stopEditing 收起键盘
  @State statusBarH: number = 0;     // 顶部状态栏高度(vp)；全屏沉浸下用于把顶部 pill 下移到状态栏正下方（由 KeyboardAware @Link 回传）
  @State keyboardActive: boolean = false; // 键盘是否弹起（由 KeyboardAware 回传）：弹起时隐藏全屏居中空状态插画，避免与上移的输入区重叠遮挡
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
    this.updateTime();
    this.dateTimer = setInterval(() => this.updateTime(), 60000);
    this.statusTimer = setInterval(() => this.rotateStatus(), 3000);
    // ⑨ 数据经 @StorageLink('repoSnapshot') 响应式驱动（goals + todayStatusVersion），无需手动 subscribe
    // P2.1：加载持久化的聊天记录（切 Tab/重进不丢）
    const ctx: common.Context = getContext(this) as common.Context;
    preferences.getPreferences(ctx, 'starward')
      .then((pref: preferences.Preferences) => {
        this.chatPref = pref;
        const raw: string = pref.getSync('chat_messages', '[]') as string;
        if (raw.length > 2) {
          const parsed: ChatMessage[] = JSON.parse(raw) as ChatMessage[];
          if (parsed.length > 0) {
            this.messages = parsed;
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
      // B 引擎：进入今日页主动拉取最新偏离（/api/chat/deviations），刷新预警卡片与星图亮度
      goalRepository.fetchDeviations();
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
    this.stopVoiceInput(false);
    this.releaseVoiceResources();
  }

  // 发送后收起键盘：KeyboardAware 已接管键盘避让（KeyboardAvoidMode.NONE），无系统自动收起；
  // 用输入框控制器 stopEditing 关闭编辑态并收起键盘；keyboardHeightChange 回调会把输入区平滑落回 12vp。
  private collapseKeyboard(): void {
    this.inputController.stopEditing();
  }

  rotateStatus(): void {
    const len: number = this.snapshot.goals.length;
    if (len === 0) {
      return; // 空数据时不轮播，避免 NaN 索引
    }
    this.statusIndex = (this.statusIndex + 1) % len;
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

  // 当前轮播计划（安全访问：goals 为空或索引越界时返回 undefined，避免首屏读 .health 崩溃）
  statusGoal(): Goal | undefined {
    const goals: ReadonlyArray<Goal> = this.snapshot.goals;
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
    if (next >= 0 && next < this.snapshot.goals.length) {
      this.checkInIndex = next;
    }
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
    const idx: number = goals.length === 0 ? 0 : this.checkInIndex % goals.length;
    return goals[idx] ?? goals[0];
  }

  // 是否存在目标（空数据兜底用：避免 getCheckInGoal() 在 Http 空数据时返回 undefined 触发崩溃）
  hasGoals(): boolean {
    return this.snapshot.goals.length > 0;
  }

  // 是否存在多个目标（日检视卡片需上下切换时才显示切换控件）
  hasMultiGoals(): boolean {
    return this.snapshot.goals.length > 1;
  }

  // —— B 引擎：防偏离预警卡片（消费 snapshot.deviations）——
  deviationTypeLabel(t: DeviationType): string {
    switch (t) {
      case 'lag': return '滞后';
      case 'stagnant': return '停滞';
      case 'starving': return '饥饿';
      case 'silent': return '失联';
      default: return '偏离';
    }
  }

  deviationSeverityColor(sev: DeviationSeverity): string {
    if (sev === 'high') { return uiTokens.dangerColor; }
    if (sev === 'mid') { return uiTokens.accentGold; }
    return SUCCESS_GREEN;
  }

  deviationGoalTitle(gid: string): string {
    const g: Goal | undefined = this.snapshot.goals.find((it: Goal): boolean => it.id === gid);
    return g ? g.title : '目标';
  }

  // 偏离预警列表：严重度竖条 + 类型标签 + 目标名 + 系统消息
  @Builder
  deviationCards() {
    Column({ space: 10 }) {
      Row({ space: 6 }) {
        Text('纠偏提醒')
          .fontSize(12)
          .fontColor(uiTokens.accentGold)
        Text(`· ${this.snapshot.deviations.length}`)
          .fontSize(12)
          .fontColor(themeTokens(this.theme).textTertiary)
      }
      .width('100%')
      .padding({ left: 2, top: 2, bottom: 2 })

      ForEach(this.snapshot.deviations.slice(), (d: Deviation) => {
        Row({ space: 10 }) {
          Column()
            .width(3)
            .height(36)
            .borderRadius(2)
            .backgroundColor(this.deviationSeverityColor(d.severity))
          Column({ space: 4 }) {
            Row({ space: 6 }) {
              Text(this.deviationTypeLabel(d.type))
                .fontSize(12)
                .fontColor(this.deviationSeverityColor(d.severity))
                .fontWeight(FontWeight.Medium)
              Text(this.deviationGoalTitle(d.goalId))
                .fontSize(13)
                .fontColor(themeTokens(this.theme).textPrimary)
                .fontWeight(FontWeight.Medium)
                .layoutWeight(1)
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
            }
            .width('100%')
            Text(d.message)
              .fontSize(12)
              .fontColor(themeTokens(this.theme).textSecondary)
              .width('100%')
            // lag 专项：应到 vs 实际 双进度条（仅 lag 有结构化进度）
            if (d.type === 'lag' && d.expectedProgress !== undefined && d.actualProgress !== undefined) {
              Column({ space: 4 }) {
                Row({ space: 6 }) {
                  Text('应到')
                    .fontSize(11)
                    .fontColor(themeTokens(this.theme).textTertiary)
                    .width(32)
                  Row() {
                    Row()
                      .width(`${(d.expectedProgress ?? 0).toFixed(0)}%`)
                      .height(6)
                      .backgroundColor(uiTokens.accentGold)
                      .borderRadius(uiTokens.pillRadius)
                  }
                  .width('100%')
                  .height(6)
                  .backgroundColor(themeTokens(this.theme).bubbleAi)
                  .borderRadius(uiTokens.pillRadius)
                  Text(`${(d.expectedProgress ?? 0).toFixed(0)}%`)
                    .fontSize(11)
                    .fontColor(themeTokens(this.theme).textTertiary)
                    .width(34)
                    .textAlign(TextAlign.End)
                }
                .width('100%')
                Row({ space: 6 }) {
                  Text('实际')
                    .fontSize(11)
                    .fontColor(this.deviationSeverityColor(d.severity))
                    .width(32)
                  Row() {
                    Row()
                      .width(`${(d.actualProgress ?? 0).toFixed(0)}%`)
                      .height(6)
                      .backgroundColor(this.deviationSeverityColor(d.severity))
                      .borderRadius(uiTokens.pillRadius)
                  }
                  .width('100%')
                  .height(6)
                  .backgroundColor(themeTokens(this.theme).bubbleAi)
                  .borderRadius(uiTokens.pillRadius)
                  Text(`${(d.actualProgress ?? 0).toFixed(0)}%`)
                    .fontSize(11)
                    .fontColor(this.deviationSeverityColor(d.severity))
                    .width(34)
                    .textAlign(TextAlign.End)
                }
                .width('100%')
              }
              .width('100%')
              .padding({ top: 2 })
            }
          }
          .layoutWeight(1)
          .alignItems(HorizontalAlign.Start)
        }
        .width('100%')
        .padding(12)
        .backgroundColor(themeTokens(this.theme).bubbleAi)
        .borderRadius(uiTokens.cardRadius)
        .alignItems(VerticalAlign.Center)
      }, (d: Deviation) => d.goalId + d.type)
    }
    .width('100%')
  }

  // 当前打卡计划的今日任务
  getCheckInTask(): TodayTask | undefined {
    return this.getCheckInGoal()?.todayTask;
  }

  // 选项索引映射为今日状态
  optionStatus(idx: number): TodayStatus {
    return idx === 0 ? 'done' : idx === 1 ? 'partial' : 'skipped';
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

  // 今日打卡卡片（日检视）：上下滑动切换计划，点击按钮设置今日进度
  @Builder
  checkInCard() {
    // 仅在 hasGoals() 时调用（build() 已判空切到 emptyState），直接渲染完整卡片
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
          Text(`${this.checkInIndex + 1}/${this.snapshot.goals.length}`)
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

        MascotStar({ starSize: 56, floatPx: 0 })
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

  // 今日周打卡情况 + 连续 + 星尘（设计稿今日页时间条下方一行）
  // 左：7 个圆点（已打卡=金，未打卡=灰）+ 下方"一 二 三 四 五 六 今"星期
  // 右：连续 N 天 · 星尘 N
  // 多目标轮播时跟随 getCheckInTask() 切换；缺 weekCheckIns 时回退为全灰占位（不报错）
  // ⚠️ @Builder 体内不允许 const/let，下面 4 个方法为 weeklyCheckInRow 内部调用而外提
  getWeekCheckIn(): boolean[] {
    return this.getCheckInTask()?.weekCheckIns ?? [false, false, false, false, false, false, false];
  }

  getWeekDotLabels(): string[] {
    return ['一', '二', '三', '四', '五', '六', '今'];
  }

  getWeekDotColor(): string {
    return uiTokens.accentGold;
  }

  getWeekMutedColor(): string {
    return themeTokens(this.theme).isDark ? uiTokens.btnBorderDark : uiTokens.btnBorderLight;
  }

  @Builder
  weeklyCheckInRow() {
    Row() {
      // 左：7 圆点 + 星期（固定 20vp 槽宽 + 小 gap，避免均分撑太开）
      Row({ space: 6 }) {
        ForEach(this.getWeekCheckIn().slice(0, 7), (done: boolean, idx: number) => {
          Column({ space: 3 }) {
            Circle()
              .width(8)
              .height(8)
              .fill(done ? this.getWeekDotColor() : this.getWeekMutedColor())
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

      // 右：连续 + 星尘（字号整体调小：标签/单位 11、数字 11）
      Row({ space: 5 }) {
        Row({ space: 4 }) {
          Text(`连续 ${this.getCheckInTask()?.streakDays ?? 0} 天`)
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
    .width('100%')
    .padding({ left: 16, right: 16, top: 4, bottom: 10 })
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
        Text(this.dateTimeStr)
          .fontSize(12)
          .fontColor(themeTokens(this.theme).textTertiary)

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

        // 顶部状态轮播卡：每个计划状态轮流展示
        Row() {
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

        // 防偏离引擎预警卡片（B 引擎 /api/chat/deviations）：进入今日页已拉取最新偏离
        if (this.snapshot.deviations.length > 0) {
          Row() {
            this.deviationCards()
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
                    .copyOption(CopyOptions.InApp)
                    .onClick(() => { this.suppressCollapse = true; })
                }
                .width('100%')
              } else if (m.kind === 'text') {
                Column() {
                  Text((m.id === this.streamingId && this.streamingText.length > 0) ? this.streamingText : (m.text ?? ''))
                    .fontSize(15)
                    .fontColor(themeTokens(this.theme).textPrimary)
                    .lineHeight(24)
                    .width('100%')
                    .copyOption(CopyOptions.InApp)
                }
                .width('100%')
                .padding({ left: 10, right: 4 })
              } else if (m.kind === 'draft') {
                this.draftCard(m)
              } else if (m.kind === 'goal_draft') {
                GoalDraftEditor({
                  message: m,
                  onSave: (id: string, d: GoalDraftCreate): void => { this.saveGoalDraftWithDraft(id, d); },
                  onDismiss: (id: string): void => { this.dismissGoalDraftById(id); },
                })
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
        KeyboardAware({ statusBarH: $statusBarH, onKeyboardActiveChange: (active: boolean): void => { this.keyboardActive = active; } }) {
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
                Row() {
                  VoiceWave()
                  Text('正在聆听…松手结束并转写')
                    .fontSize(13)
                    .fontColor(themeTokens(this.theme).textSecondary)
                    .margin({ left: 10 })
                }
                .layoutWeight(1)
                .height(32)
                .alignItems(VerticalAlign.Center)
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
                    const userText: string = text;
                    this.messages.push({ id: 'u' + Date.now().toString(), role: 'user', kind: 'text', text: userText });
                    this.input = '';
                    this.collapseKeyboard();
                    const aiId: string = 'a' + Date.now().toString();
                    this.messages.push({ id: aiId, role: 'ai', kind: 'text', text: '正在思考…' });
                    this.streamingId = aiId;
                    this.streamingText = '';
                    this.scrollToBottom();
                    this.saveMessages();
                    this.sendToAI(userText, aiId);
                  }
                })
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
    // 回底即隐藏悬浮按钮；maxScrollY 的真实底部由 onScrollEdge(Bottom) / 兜底定时器经
    // currentOffset() 权威维护，此处不读 currentOffset，避免读到滚底动画中途值
    this.showJumpBtn = false;
  }

  private sendToAI(userText: string, aiId: string): void {
    // A0 能力聚合：与下方主对话流式请求并行发起（能力抽取只看用户输入+历史，
    // 不依赖 AI 回复内容），消除「回复结束后还要等一会才出草稿卡」的割裂感。
    // 后端在 LLM 不可用时直接返回空结果，无需前端预判断成败。
    this.maybeRunCapabilities();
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
      this.streamingId = '';
      this.streamingText = '';
      this.saveMessages();
    });
  }

  // P2.3：核心流式请求，支持 token 刷新重试。
  // attempt=0 首次，attempt=1 token 刷新后的一次重试。
  private streamOnce(userText: string, aiId: string, token: string, attempt: number): void {
    // 重置流式累积缓冲（重试场景下清残留）
    this.streamingText = '';
    this.streamingId = aiId;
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
        // 直接累积到 @State 简单字段 streamingText，dataReceive 回调里改简单类型 @State 能实时驱动 UI 逐字刷新。
        // 不能改写 messages 数组元素——数组元素替换式更新在 dataReceive 异步回调里不触发 ForEach 重渲染。
        this.streamingText += text;
        this.scrollToBottom();
      } catch (_e) {
        // JSON 解析异常：跳过当前 chunk
      }
    };

    httpRequest.on('dataReceive', (data: ArrayBuffer): void => {
      const events: SseEvent[] = parser.feed(data);
      for (const evt of events) {
        appendToken(evt.data);
      }
    });

    httpRequest.on('dataEnd', (): void => {
      const tail: SseEvent[] = parser.flush();
      for (const evt of tail) {
        appendToken(evt.data);
      }
      // 收尾：最终刷文本 + 规整 id + 抽取
      this.finishStream(aiId);
      httpRequest.destroy();
    });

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
      const idx: number = this.messages.findIndex((m: ChatMessage): boolean => m.id === aiId);
      // 流式期间 messages[idx].text 始终是占位「正在思考…」，实际内容在 streamingText 里
      const hasContent: boolean = idx >= 0 && this.streamingText.length > 0;

      if (hasContent) {
        // 流式中断（已收到部分内容）：把半截内容固化进 messages，再显示重试提示
        this.messages[idx] = { id: aiId, role: 'ai', kind: 'text', text: this.streamingText };
        this.messages = [...this.messages];
        this.streamingId = '';
        this.streamingText = '';
        this.retryUserText = userText;
        this.retryId = aiId;
      } else if (attempt === 0) {
        // 未收到任何数据 → 会话过期，触发重登流程（清 token + 回入口页），不再静默游客降级
        onSessionExpired();
        if (idx >= 0) {
          this.messages.splice(idx, 1, {
            id: aiId + '_r', role: 'ai', kind: 'text',
            text: '[AI 暂时无法回复] 登录已失效，请重新登录',
          });
          this.messages = [...this.messages];
          this.saveMessages();
        }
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
        this.streamingId = '';
        this.streamingText = '';
      }
    });
  }

  // 流式结束收尾：把最终累积文本刷进气泡、清理定时器（已弃用，仅防御性清理）、规整占位 id、持久化并尝试抽取目标。
  private finishStream(aiId: string): void {
    // 本轮未拿到任何有效 AI 内容（如 LLM 不可用走兜底）：显示友好文案，而非裸「(无内容)」。
    const finalText: string = this.streamingText.length > 0
      ? this.streamingText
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
    this.streamingText = '';
    // 注意：能力聚合（A0）已在 sendToAI 入口与本次流式请求并行发起，
    // 不再于此处串行触发（避免回复结束后额外等待一次 LLM 往返）。
  }

  // P2.3：流式中断后点击重试 → 移除半截回复 + 重试提示条，完整重新生成
  private doRetry(): void {
    const userText: string = this.retryUserText;
    const oldId: string = this.retryId;
    this.retryUserText = '';
    this.retryId = '';
    this.streamingId = '';
    this.streamingText = '';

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

  // A0：流结束后调用能力聚合端点，单次往返触发 STREAM_END 能力（目标抽取 + 删除意图识别）。
  // 命中目标草稿 → 追加确认卡；命中删除意图 → 本地模糊匹配后追加删除确认卡。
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
    const prior: ChatHistoryItem[] = history.slice(0, lastUserIdx);
    const body: CapabilitiesReq = {
      content: content,
      history: prior,
      persona: this.persona,
      trigger: 'STREAM_END'
    };
    // 能力聚合是一次 LLM Function Calling 往返；DeepSeek 推理模型首响应偏慢
    // （实测 ~12s，偶发 >30s），必须显式放大 readTimeout，否则吃掉 http.ts 默认 10s 会
    // 在后端回包前触发 operation timeout 并把响应静默丢弃，导致草稿卡永不出现。
    // 后端 function_call httpx timeout 已调至 120s，前端必须 > 后端（150s）否则前端先断。
    post<CapabilitiesResp>('/api/chat/capabilities', body, 150000)
      .then((resp: CapabilitiesResp): void => {
        const drafts: GoalDraftCreate[] = resp.drafts ?? [];
        const clarifs: Clarification[] = resp.clarifications ?? [];
        for (const d of drafts) {
          this.appendGoalDraft(d, clarifs);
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
      })
      .catch((): void => {
        // 能力聚合失败（provider 不可用 / 无目标）不影响正常对话
      });
  }

  // P2.4：把抽取草稿渲染为确认卡消息（带澄清清单，供可编辑表单标红必填）
  private appendGoalDraft(draft: GoalDraftCreate, clarifs: Clarification[]): void {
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
      draft: draft,
      clarifications: clarifs,
    };
    this.messages.push(card);
    this.messages = [...this.messages];
    setTimeout(() => { this.scrollToBottom(); }, 50);
  }

  // P2.4：确认卡「存为目标」→ 落库 + 移除卡片
  private saveGoalDraft(m: ChatMessage): void {
    // 优先用 appendGoalDraft 回写的完整草稿（含 plan/startDate/endDate），
    // 避免用裁剪字段重建导致新抽出的计划树/时间丢失。
    const draft: GoalDraftCreate = m.draft ?? {
      title: m.draftTitle ?? '',
      type: m.goalType ?? 'short',
      polaris: m.polaris,
      milestones: (m.steps ?? []).map((s: DraftStep): MilestoneInput => ({ title: s.text })),
      dueDays: m.dueDays,
    };
    goalRepository.createGoal(draft)
      .then((): void => {
        // 聚焦刚保存的目标：让日检视卡片即时反映新目标（左滑滚动条由快照 seam 自动刷新）
        // ⑨ .then 回调里 @StorageLink 可能尚未 flush，直接读仓库源取最新长度
        const len: number = goalRepository.getGoals().length;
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
  private static readonly WAVE_OPACITY: number = 0.85;  // 波形色透明度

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
          .backgroundColor(uiTokens.dangerColor)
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

// P2.4：目标草稿可编辑表单组件。
// 预填后端抽取的草稿字段供用户直接修改（纠正 LLM 理解偏差），并将后端 clarifications
// 标记的缺失槽位以标红 + 必填提示呈现；一处改完回传 buildDraft() 由 ChatPage 落库。
@Component
struct GoalDraftEditor {
  @StorageLink('theme') theme: string = 'liquid';        // 与 ChatPage 同源，保证主题色一致
  message: ChatMessage = { id: '', role: 'ai', kind: 'goal_draft' };  // 确认卡消息（含 draft + clarifications）
  onSave: (id: string, d: GoalDraftCreate) => void = () => {};
  onDismiss: (id: string) => void = () => {};

  @State title: string = '';
  @State goalType: GoalType = 'short';
  @State polaris: string = '';
  @State dueDays: string = '';
  @State endDate: string = '';
  @State planText: string = '';          // short 行动清单（每行一个）
  @State milestonesText: string = '';    // long 里程碑（每行一个）

  aboutToAppear(): void {
    const d: GoalDraftCreate | undefined = this.message.draft;
    if (!d) return;
    this.title = d.title ?? '';
    this.goalType = d.type ?? 'short';
    this.polaris = d.polaris ?? '';
    // ⚠️ 后端 due_days 是 Optional[int]=None，long 类型序列化为 "dueDays": null。
    // 用 !== undefined 只防 undefined 不防 null → null.toString() 闪退。
    // 改用 != null 同时排除 null 和 undefined。
    this.dueDays = d.dueDays != null ? d.dueDays.toString() : '';
    this.endDate = d.endDate ?? '';
    this.planText = (d.plan ?? []).map((p: PlanItem): string => p.title).join('\n');
    this.milestonesText = (d.milestones ?? []).map((m: MilestoneInput): string => m.title).join('\n');
  }

  // 该字段是否在本草稿的缺失清单中（决定标红 + 必填提示）
  private isMissing(field: string): boolean {
    return (this.message.clarifications ?? []).some((c: Clarification): boolean => c.field === field);
  }

  // 取缺失字段的提问文案作为占位提示
  private hintFor(field: string): string {
    const c: Clarification | undefined = (this.message.clarifications ?? []).find(
      (x: Clarification): boolean => x.field === field
    );
    return c ? (c.question ?? field) : '';
  }

  // 由表单状态组装成后端 GoalCreate 结构
  private buildDraft(): GoalDraftCreate {
    const d: GoalDraftCreate = { title: this.title, type: this.goalType, polaris: this.polaris };
    if (this.goalType === 'short') {
      const n: number = parseInt(this.dueDays, 10);
      if (!isNaN(n)) { d.dueDays = n; }
      const acts: string[] = this.planText.split('\n').map((s: string): string => s.trim()).filter((s: string): boolean => s.length > 0);
      d.plan = acts.map((t: string, i: number): PlanItem => ({ id: 'p' + i.toString(), kind: 'milestone', title: t, weight: 1.0 }));
    } else {
      if (this.endDate.length > 0) { d.endDate = this.endDate; }
      const ms: string[] = this.milestonesText.split('\n').map((s: string): string => s.trim()).filter((s: string): boolean => s.length > 0);
      d.milestones = ms.map((t: string): MilestoneInput => ({ title: t }));
    }
    return d;
  }

  build() {
    Column({ space: 10 }) {
      Text('我注意到你想做这件事，可以直接修改下面的内容，补完后存成星图目标：')
        .fontSize(13)
        .fontColor(themeTokens(this.theme).textSecondary)
        .alignSelf(ItemAlign.Start)

      // 标题（预填可改）
      TextInput({ text: this.title, placeholder: '目标标题' })
        .width('100%')
        .backgroundColor($r('app.color.card_bg'))
        .onChange((v: string): void => { this.title = v; })

      // 长/短类型切换（可改）
      Row({ space: 8 }) {
        Button('短期', { type: ButtonType.Normal })
          .height(32).fontSize(13)
          .fontColor(this.goalType === 'short' ? uiTokens.userBubbleText : themeTokens(this.theme).textSecondary)
          .backgroundColor(this.goalType === 'short' ? $r('app.color.accent_blue') : themeTokens(this.theme).bubbleAi)
          .borderRadius(16)
          .onClick((): void => { this.goalType = 'short'; })
        Button('长期', { type: ButtonType.Normal })
          .height(32).fontSize(13)
          .fontColor(this.goalType === 'long' ? uiTokens.userBubbleText : themeTokens(this.theme).textSecondary)
          .backgroundColor(this.goalType === 'long' ? $r('app.color.accent_blue') : themeTokens(this.theme).bubbleAi)
          .borderRadius(16)
          .onClick((): void => { this.goalType = 'long'; })
      }
      .width('100%')

      // 北极星内核（预填可改，缺失则标红必填）
      TextArea({ text: this.polaris, placeholder: this.isMissing('polaris') ? this.hintFor('polaris') : '北极星内核：为什么重要' })
        .width('100%')
        .height(56)
        .backgroundColor(this.isMissing('polaris') ? $r('app.color.danger_bg') : $r('app.color.card_bg'))
        .onChange((v: string): void => { this.polaris = v; })

      if (this.goalType === 'short') {
        // 短期：预计天数（数字）+ 行动清单（每行一个）
        TextInput({ text: this.dueDays, placeholder: this.isMissing('due_days') ? this.hintFor('due_days') : '预计天数' })
          .width('100%')
          .type(InputType.Number)
          .backgroundColor(this.isMissing('due_days') ? $r('app.color.danger_bg') : $r('app.color.card_bg'))
          .onChange((v: string): void => { this.dueDays = v; })
        TextArea({ text: this.planText, placeholder: this.isMissing('plan') ? this.hintFor('plan') : '行动清单（每行一个）' })
          .width('100%')
          .height(80)
          .backgroundColor(this.isMissing('plan') ? $r('app.color.danger_bg') : $r('app.color.card_bg'))
          .onChange((v: string): void => { this.planText = v; })
      } else {
        // 长期：截止日 + 里程碑（每行一个）
        TextInput({ text: this.endDate, placeholder: this.isMissing('end_date') ? this.hintFor('end_date') : '截止日 YYYY-MM-DD' })
          .width('100%')
          .backgroundColor(this.isMissing('end_date') ? $r('app.color.danger_bg') : $r('app.color.card_bg'))
          .onChange((v: string): void => { this.endDate = v; })
        TextArea({ text: this.milestonesText, placeholder: this.isMissing('milestones') ? this.hintFor('milestones') : '里程碑（每行一个）' })
          .width('100%')
          .height(80)
          .backgroundColor(this.isMissing('milestones') ? $r('app.color.danger_bg') : $r('app.color.card_bg'))
          .onChange((v: string): void => { this.milestonesText = v; })
      }

      // 操作按钮
      Row({ space: 10 }) {
        Button('存为目标', { type: ButtonType.Normal })
          .height(36).fontSize(13)
          .fontColor(uiTokens.userBubbleText)
          .backgroundColor($r('app.color.accent_blue'))
          .borderRadius(18)
          .onClick((): void => { this.onSave(this.message.id, this.buildDraft()); })
        Button('忽略', { type: ButtonType.Normal })
          .height(36).fontSize(13)
          .fontColor(themeTokens(this.theme).textSecondary)
          .backgroundColor(themeTokens(this.theme).bubbleAi)
          .borderRadius(18)
          .onClick((): void => { this.onDismiss(this.message.id); })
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
}
