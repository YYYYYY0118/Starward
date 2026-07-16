// 手写 SSE（Server-Sent Events）解析器。
// 用途：配合 @kit.NetworkKit 的 requestInStream，在每次 dataReceive 分片到达时
// 立即把累积的 UTF-8 文本按 SSE 协议（data:/event:/空行分隔）解析为完整事件并 emit。
//
// 为什么不用 fetch_event_source：该库在部分真机上把 SSE 事件的 onmessage 回调
// 推迟到整个流结束（connection close）才触发，导致 UI 一次性显示完整回复、无流式效果。
// 本解析器逐分片处理，保证真流式（逐 token 回调、首字延迟低）。
import { util } from '@kit.ArkTS';

export interface SseEvent {
  data: string;
  event: string;
}

export class SseParser {
  private decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
  private buffer: string = '';
  private currentData: string = '';
  private currentEvent: string = 'message';

  // 每次 dataReceive 分片到达时调用，返回本次分片中解析出的所有完整 SSE 事件。
  // 不完整的最后一行留在 buffer，等下一个分片拼接。
  feed(chunk: ArrayBuffer): SseEvent[] {
    const events: SseEvent[] = [];
    // stream:true 让解码器自动缓冲跨分片的多字节 UTF-8 字符（中文 3 字节可能被切在分片边界）
    const text: string = this.decoder.decodeToString(new Uint8Array(chunk), { stream: true });
    this.buffer += text;
    const lines: string[] = this.buffer.split('\n');
    this.buffer = lines.pop() ?? ''; // 最后一行可能不完整，留到下次
    for (const line of lines) {
      const trimmed: string = line.trimEnd();
      if (trimmed === '') {
        // 空行 = 一个 SSE 事件结束
        if (this.currentData.length > 0) {
          events.push({ data: this.currentData, event: this.currentEvent });
          this.currentData = '';
          this.currentEvent = 'message';
        }
      } else if (trimmed.startsWith('data:')) {
        const content: string = trimmed.slice(5).trimStart();
        this.currentData += (this.currentData.length > 0 ? '\n' : '') + content;
      } else if (trimmed.startsWith('event:')) {
        this.currentEvent = trimmed.slice(6).trim();
      }
      // 忽略注释行(:开头)、id:/retry: 等
    }
    return events;
  }

  // 流结束时调用，flush 残留 buffer 中最后一个事件（若有）。
  flush(): SseEvent[] {
    const events: SseEvent[] = [];
    if (this.buffer.length > 0 && this.currentData.length > 0) {
      events.push({ data: this.currentData, event: this.currentEvent });
    }
    this.buffer = '';
    this.currentData = '';
    this.currentEvent = 'message';
    return events;
  }
}
