// ChatSession.ets —— A1 架构解耦：把 ChatPage 的网络/SSE 流式逻辑抽成独立纯类。
//
// 职责（仅网络层，不持有任何 UI 状态）：
//   1. 获取鉴权 token（ensureAuthToken）；
//   2. 发起 /api/chat/stream 流式请求（requestInStream）；
//   3. 用 SseParser 解析分片、逐 token 累积；
//   4. 分类流式中断 / 会话过期 / 终态错误，回调给 ChatPage。
//
// 所有 UI 副作用（写 messages、loading、重试提示、重登、能力聚合）一律经 ChatSessionCallbacks
// 回传 ChatPage，本类完全不碰 messages / streamBuf / 定时器。行为与原 ChatPage.streamOnce 完全一致，
// 只是位置迁移，便于单测与隔离爆炸半径。
import { http } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { SseParser, SseEvent } from '../utils/SseParser';
import { getApiBaseUrl } from '../data/http';
import { ensureAuthToken } from '../data/auth';

// 对话历史条目（原定义在 ChatPage.ets，抽出供 ChatSession 复用）。
export interface ChatHistoryItem {
  role: string; // 'user' | 'ai'
  content: string;
}

// 单次发送的附加选项。
export interface ChatSendOptions {
  // 不污染真实对话历史的合成 prompt（如「AI 继续总结」场景）
  historyOverride?: ChatHistoryItem[];
  // 跳过能力聚合 / 硬门判断（如目标总结流）
  skipCaps?: boolean;
  // 覆盖「获取 token 失败」的兜底处理（目标总结流用友好文案，普通流用登录失效文案）
  onTokenFetchFailed?: (aiId: string) => void;
}

// ChatPage 注入的回调：UI 副作用全部经此接口回传，ChatSession 保持纯网络层。
export interface ChatSessionCallbacks {
  // 流式开始（requestInStream 发起前的绑定时刻）：ChatPage 在此把流式气泡挂到 streamBuf，
  // 并重置缓冲。等价于原 streamOnce 开头的「this.streamBuf.text=''; this.streamingId=aiId;」，
  // 抽成回调后所有调用方（dispatchUserText / doRetry / streamGoalSummary）共用同一绑定逻辑，不再散落。
  onStart(aiId: string): void;
  // 每收到一个 token：ChatPage 写入 streamBuf（@Observed，驱动气泡局部重绘）并滚到底
  onToken(rawText: string): void;
  // 流式正常收尾：accumulated 为本次累积全文（可能为空），skipCaps 透传原语义
  onComplete(aiId: string, accumulated: string, skipCaps: boolean): void;
  // 方案 1：主流式合并能力意图时，后端在流内直接下发的编排结果（drafts/intents 等）。
  // payload 与 /api/chat/capabilities 的响应体同构；前端收到后由 ChatPage 直接渲染，不再发第二轮。
  onCapabilities(payload: Record<string, Object>): void;
  // 流式中断但有半截内容：ChatPage 固化半截 + 显示重试提示条
  onInterrupted(aiId: string, partialText: string, userText: string): void;
  // 获取真实对话历史（historyOverride 场景由 send() 入参直接传，不走此回调）
  buildHistory(aiId: string): ChatHistoryItem[];
  // 当前人设（注入请求体 persona 字段）
  getPersona(): string;
  // 获取 token 失败（普通流：登录失效，请重启应用）
  onTokenFetchFailed(aiId: string): void;
  // 会话过期（attempt==0 且无内容）：触发重登 + 展示登录失效文案
  onSessionExpired(aiId: string): void;
  // 终态错误（已重试仍失败）：展示网络异常文案
  onFatal(aiId: string, message: string): void;
}

export class ChatSession {
  private cb: ChatSessionCallbacks;

  constructor(cb: ChatSessionCallbacks) {
    this.cb = cb;
  }

  // 统一发送入口（替代原 sendToAI / summarizeGoal 内联的 ensureAuthToken+streamOnce）。
  // attempt 参数已在原 streamOnce 中保留（实际恒为 0，token 刷新由 ensureAuthToken 内部完成）。
  send(userText: string, aiId: string, opts?: ChatSendOptions): void {
    const skipCaps: boolean = opts?.skipCaps ?? false;
    const historyOverride: ChatHistoryItem[] | undefined = opts?.historyOverride;
    const fetchFailed: (id: string) => void = opts?.onTokenFetchFailed ?? this.cb.onTokenFetchFailed;
    ensureAuthToken().then((token: string): void => {
      this.streamOnce(userText, aiId, token, 0, historyOverride, skipCaps);
    }).catch((_e: Object): void => {
      fetchFailed(aiId);
    });
  }

  // 核心流式请求（原 streamOnce 主体，纯网络层 + 回调）。
  // attempt=0 首次，attempt=1 token 刷新后的一次重试（当前 ensureAuthToken 已涵盖刷新，实际恒为 0）。
  private streamOnce(
    userText: string,
    aiId: string,
    token: string,
    attempt: number,
    historyOverride?: ChatHistoryItem[],
    skipCaps: boolean = false
  ): void {
    // 流式开始：通知 ChatPage 把流式气泡挂到 streamBuf 并重置缓冲（原 streamOnce 开头语义）
    this.cb.onStart(aiId);
    // 重置流式累积缓冲（重试场景下清残留）
    let accumulated: string = '';
    // 组装多轮上下文（同 P2.1 非流式逻辑）；historyOverride 优先，否则回调取真实对话历史
    let history: ChatHistoryItem[];
    if (historyOverride !== undefined) {
      history = historyOverride;
    } else {
      history = this.cb.buildHistory(aiId);
    }

    const url: string = getApiBaseUrl() + '/api/chat/stream';
    const httpRequest: http.HttpRequest = http.createHttp();
    const parser: SseParser = new SseParser();

    const appendToken = (rawData: string): void => {
      if (rawData === '[DONE]') {
        return;
      }
      try {
        const chunk: Record<string, Object> = JSON.parse(rawData) as Record<string, Object>;
        // 方案 1：流内能力编排块（与文本 delta 平级），交给 ChatPage 直接渲染，不再发第二轮
        const chunkType: string = (chunk.type as string) ?? '';
        if (chunkType === 'capabilities') {
          this.cb.onCapabilities(chunk.payload as Record<string, Object>);
          return;
        }
        const choices: Array<Record<string, Object>> = chunk.choices as Array<Record<string, Object>>;
        if (!choices || choices.length === 0) {
          return;
        }
        const delta: Record<string, Object> = choices[0].delta as Record<string, Object>;
        const text: string = (delta.content as string) ?? '';
        if (text.length === 0) {
          return;
        }
        // 累积到本地缓冲，并回调给 ChatPage 写入 streamBuf（@ObjectLink 驱动气泡局部重绘，不触发整页 build）
        accumulated += text;
        this.cb.onToken(text);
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
      // 收尾：最终刷文本 + 规整 id + 抽取；skipCaps 时（如目标总结流）不触发能力聚合/硬门
      this.cb.onComplete(aiId, accumulated, skipCaps);
      httpRequest.destroy();
    });

    httpRequest.requestInStream(url, {
      method: http.RequestMethod.POST,
      header: {
        'Content-Type': 'application/json',
        'Authorization': 'Bearer ' + token,
        'Accept': 'text/event-stream',
      },
      extraData: JSON.stringify({ content: userText, history: history, persona: this.cb.getPersona(), skipCaps: skipCaps }),
      readTimeout: 120000,
    } as http.HttpRequestOptions).catch((err: BusinessError): void => {
      httpRequest.destroy();
      const hasContent: boolean = accumulated.length > 0;
      if (hasContent) {
        // 流式中断（已收到部分内容）：把半截内容固化进 messages，再显示重试提示
        this.cb.onInterrupted(aiId, accumulated, userText);
      } else if (attempt === 0) {
        // 未收到任何数据 → 会话过期，触发重登流程（清 token + 回入口页）
        this.cb.onSessionExpired(aiId);
      } else {
        // 已重试过仍然失败 → 显示错误
        this.cb.onFatal(aiId, (err.message ?? '网络异常，请稍后再试'));
      }
    });
  }
}
