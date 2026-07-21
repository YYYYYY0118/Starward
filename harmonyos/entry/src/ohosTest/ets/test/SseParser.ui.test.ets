import { describe, it, expect } from '@ohos/hypium';
import { SseParser } from '../../../main/ets/utils/SseParser';

// Instrument 纯函数测试：SseParser 依赖 @kit.ArkTS 的 util.TextDecoder（仅设备运行时可用），
// 其核心价值是逐分片流式解析 + 跨分片 UTF-8 多字节拼接。Local Test 的 host 模式无 ArkTS 运行时会崩。
// 本测试不拉起 UI，直接驱动纯解析逻辑。用 asciiBytes/concat/buf helper 构造 ArrayBuffer，避开数组 spread。
function asciiBytes(s: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < s.length; i++) {
    out.push(s.charCodeAt(i));
  }
  return out;
}

function concat(a: number[], b: number[]): number[] {
  const out: number[] = [];
  for (let i = 0; i < a.length; i++) {
    out.push(a[i]);
  }
  for (let i = 0; i < b.length; i++) {
    out.push(b[i]);
  }
  return out;
}

function buf(bytes: number[]): ArrayBuffer {
  return new Uint8Array(bytes).buffer;
}

// 把 ASCII 文本（如 'data: hello\n\n'）直接按码点转字节，构造 ArrayBuffer
function s(text: string): ArrayBuffer {
  return buf(asciiBytes(text));
}

export default function sseParserTest(): void {
  describe('SseParserStream', () => {
    it('basic_single_event', 0, () => {
      const p = new SseParser();
      const evs = p.feed(s('data: hello\n\n'));
      expect(evs.length).assertEqual(1);
      expect(evs[0].data).assertEqual('hello');
      expect(evs[0].event).assertEqual('message');
    });

    it('multiple_events', 0, () => {
      const p = new SseParser();
      const evs = p.feed(s('data: a\n\ndata: b\n\n'));
      expect(evs.length).assertEqual(2);
      expect(evs[0].data).assertEqual('a');
      expect(evs[1].data).assertEqual('b');
    });

    it('event_field_overrides_default', 0, () => {
      const p = new SseParser();
      const evs = p.feed(s('event: ping\ndata: x\n\n'));
      expect(evs.length).assertEqual(1);
      expect(evs[0].event).assertEqual('ping');
      expect(evs[0].data).assertEqual('x');
    });

    it('multiline_data_joined_with_newline', 0, () => {
      const p = new SseParser();
      const evs = p.feed(s('data: line1\ndata: line2\n\n'));
      expect(evs.length).assertEqual(1);
      expect(evs[0].data).assertEqual('line1\nline2');
    });

    it('incomplete_line_buffered_across_feeds', 0, () => {
      const p = new SseParser();
      const first = p.feed(s('data: hel'));
      expect(first.length).assertEqual(0); // 行未结束，留 buffer
      const second = p.feed(s('lo\n\n'));
      expect(second.length).assertEqual(1);
      expect(second[0].data).assertEqual('hello');
    });

    it('utf8_multibyte_split_across_chunks', 0, () => {
      const p = new SseParser();
      // '你' 的 UTF-8 为 E4 BD A0，故意把首字节切在分片边界，验证 stream 模式跨片拼接
      const chunk1 = buf(concat(asciiBytes('data: '), [0xE4]));
      const chunk2 = buf(concat([0xBD, 0xA0], asciiBytes('\n\n')));
      const first = p.feed(chunk1);
      expect(first.length).assertEqual(0); // 多字节字符未完，无事件
      const second = p.feed(chunk2);
      expect(second.length).assertEqual(1);
      expect(second[0].data).assertEqual('你');
    });

    // flush 语义（已与修复后的 SseParser 核对）：feed 不再丢弃"无换行的最后一行"，
    // 而是整段保留在 buffer；flush 会解析 buffer 残留行（data:/event:）后补出，
    // 流结束时末行数据不再丢失。
    it('flush_after_complete_event_is_empty', 0, () => {
      const p = new SseParser();
      const evs = p.feed(s('data: done\n\n'));
      expect(evs.length).assertEqual(1);
      expect(evs[0].data).assertEqual('done');
      // 完整事件已在 feed 时 emit，flush 不应重复补出
      const flushed = p.flush();
      expect(flushed.length).assertEqual(0);
    });

    it('flush_emits_residual_single_line_without_newline', 0, () => {
      const p = new SseParser();
      // 单条 data、无换行结尾：feed 不丢，保留在 buffer；flush 解析补出
      const evs = p.feed(s('data: last'));
      expect(evs.length).assertEqual(0); // 无换行，feed 不解析
      const flushed = p.flush();
      expect(flushed.length).assertEqual(1);
      expect(flushed[0].data).assertEqual('last');
    });

    it('flush_emits_accumulated_data_when_stream_ends', 0, () => {
      const p = new SseParser();
      // 多行 data、最后一行无换行：'data: a' 解析进 currentData，'data: b' 留 buffer
      const evs = p.feed(s('data: a\ndata: b'));
      expect(evs.length).assertEqual(0); // 无空行终止，feed 不 emit
      const flushed = p.flush();
      // 修复后：flush 解析 buffer 残留的 'data: b' 并拼回 currentData，无丢失
      expect(flushed.length).assertEqual(1);
      expect(flushed[0].data).assertEqual('a\nb');
    });
  });
}
