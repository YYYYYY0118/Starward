#!/usr/bin/env python3
"""压测脚本：度量 tracing.record 同步写盘阻塞事件循环的成本。

配合 app/services/llm/tracing.py 里的 get_record_metrics() 使用（该文件已加
零依赖 metrics）。本脚本不依赖项目任何第三方包，用 importlib 直接加载 tracing.py
（其导入全为标准库），因此可以在干净的虚拟环境里跑。

为什么要压测 record？
- record 在 ``async with span`` 的 __aexit__ 里被「同步」调用，其耗时即事件循环
  线程被阻塞的时长。高并发下，每个请求退出时都同步写一次盘，会累积成可观的阻塞。
- 通过模拟大量请求「灌 span」，再用 get_record_metrics() 读 p50/p95/p99 分位，
  就能用数据回答「要不要把 record 改成异步线程池 / 专用 Queue」。

两种模式：
- serial（串行）：模拟事件循环单线程——每个 record 直接卡住 loop，总耗时即累加阻塞。
- concurrent（并发，默认）：用线程池模拟高并发下多个请求交替退出 span、争抢写锁，
  暴露锁竞争 + 磁盘写在压力下的真实成本（这也是 record 未来进线程池后的样子）。

用法：
    python bench_tracing_record.py -n 5000 -c 16
    python bench_tracing_record.py -n 20000 -c 32 --mode serial
    python bench_tracing_record.py -n 1000 -c 4 --req-ms 800   # 假设单次 LLM 请求 800ms
"""
from __future__ import annotations

import argparse
import importlib.util
import sys
import tempfile
import time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path


def load_tracing(tracing_path: Path):
    """独立加载 tracing.py（不触发项目包依赖，纯标准库即可）。"""
    spec = importlib.util.spec_from_file_location("tracing_bench", str(tracing_path))
    mod = importlib.util.module_from_spec(spec)
    sys.modules["tracing_bench"] = mod
    spec.loader.exec_module(mod)
    return mod


def fmt_ms(seconds: float) -> str:
    return f"{seconds * 1000:.3f} ms"


def main() -> None:
    parser = argparse.ArgumentParser(description="压测 tracing.record 的阻塞成本")
    parser.add_argument("-n", "--requests", type=int, default=5000,
                        help="总 span 数（模拟多少次请求结束记录 trace）")
    parser.add_argument("-c", "--concurrency", type=int, default=16,
                        help="并发线程数（仅 concurrent 模式生效）")
    parser.add_argument("--mode", choices=["serial", "concurrent"], default="concurrent",
                        help="serial=单线程模拟事件循环；concurrent=多线程竞争写锁")
    parser.add_argument("-f", "--file", type=str, default=None,
                        help="trace 输出文件（默认临时文件，运行后打印路径）")
    parser.add_argument("--req-ms", type=float, default=500.0,
                        help="假设单次 LLM 请求耗时(ms)，用于估算 record 阻塞占比")
    args = parser.parse_args()

    here = Path(__file__).resolve().parent
    tracing_path = here / "app" / "services" / "llm" / "tracing.py"
    if not tracing_path.exists():
        # 兜底：从当前工作目录推导
        tracing_path = Path.cwd() / "app" / "services" / "llm" / "tracing.py"
    mod = load_tracing(tracing_path)

    out = Path(args.file) if args.file else (Path(tempfile.mkdtemp()) / "traces_bench.jsonl")
    tracer = mod.JsonlTracer(path=out)

    def make_span(i: int):
        # 构造一个较真实的 span：带 messages 触发 redact 深拷贝+截断，
        # 更接近真实成本（空 span 会低估 record 耗时）。
        s = mod.Span(name="chat", kind="chat", model="doubao",
                     user_id=(i % 5) + 1, duration_ms=float(i % 1000))
        s.set_input(messages=[{"role": "user", "content": "用户请求文本" * 40}])
        s.set_output(raw={"tool_calls": [{"function": {"arguments": "参数文本" * 40}}]})
        return s

    def worker(i: int) -> None:
        tracer.record(make_span(i))

    print(f"[bench] mode={args.mode} requests={args.requests} "
          f"concurrency={args.concurrency} out={out}")

    wall0 = time.perf_counter()
    if args.mode == "serial" or args.concurrency <= 1:
        for i in range(args.requests):
            worker(i)
    else:
        with ThreadPoolExecutor(max_workers=args.concurrency) as ex:
            list(ex.map(worker, range(args.requests)))
    wall = time.perf_counter() - wall0

    m = mod.get_record_metrics()
    throughput = args.requests / wall if wall else 0.0
    # p99 阻塞占单次请求耗时的比例（m 已经是秒，req_ms 转秒）
    blocking_ratio = (m["p99_s"] / (args.req_ms / 1000.0)) * 100 if args.req_ms else 0.0

    print("=" * 56)
    print(f"  总请求数      : {args.requests}")
    print(f"  并发度        : {args.concurrency if args.mode == 'concurrent' else 1}")
    print(f"  墙钟总耗时    : {fmt_ms(wall)}")
    print(f"  吞吐          : {throughput:.1f} req/s")
    print("-" * 56)
    print("  record 耗时分布（事件循环被阻塞时长）:")
    print(f"    count : {m['count']}")
    print(f"    mean  : {fmt_ms(m['mean_s'])}")
    print(f"    p50   : {fmt_ms(m['p50_s'])}")
    print(f"    p95   : {fmt_ms(m['p95_s'])}")
    print(f"    p99   : {fmt_ms(m['p99_s'])}")
    print(f"    max   : {fmt_ms(m['max_s'])}")
    print("-" * 56)
    print(f"  估算阻塞占比（p99 / 单次请求 {args.req_ms:.0f}ms）: {blocking_ratio:.2f}%")
    verdict = ("很低 -> 当前 Jsonl 后端改造成异步优先级低，先优化别处更划算"
               if blocking_ratio < 1
               else "显著 -> 值得做方案B（专用Queue+单消费者）把阻塞移出事件循环")
    print(f"  结论提示      : {verdict}")
    print("=" * 56)
    print(f"[bench] trace 文件: {out}  (行数≈{m['count']})")


if __name__ == "__main__":
    main()
