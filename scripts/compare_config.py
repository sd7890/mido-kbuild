#!/usr/bin/env python3
"""对比两个内核 .config，输出统计与差异。

用法: compare_config.py <new.config> <reference.config> [--label A B] [--max N]

用途: 把 CI 里用 defconfig 生成出来的配置，跟设备上跑着的 /proc/config.gz 对照，
      以此判断"源码树 + defconfig 是否真的和设备内核一致"，
      以及"我们这次改动到底动了多少项"。
"""
import sys, re, argparse


def parse(path):
    cfg = {}
    with open(path, "r", errors="replace") as f:
        for line in f:
            line = line.strip()
            m = re.match(r"^(CONFIG_[A-Za-z0-9_]+)=(.*)$", line)
            if m:
                cfg[m.group(1)] = m.group(2)
                continue
            m2 = re.match(r"^# (CONFIG_[A-Za-z0-9_]+) is not set$", line)
            if m2:
                cfg[m2.group(1)] = "n"
    return cfg


def state(v):
    if v is None:
        return "ABSENT"
    return "n" if v == "n" else v


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("new")
    ap.add_argument("ref")
    ap.add_argument("--max", type=int, default=60)
    a = ap.parse_args()

    new, ref = parse(a.new), parse(a.ref)
    keys = sorted(set(new) | set(ref))

    same = diff = 0
    rows = []
    for k in keys:
        sn, sr = state(new.get(k)), state(ref.get(k))
        if sn == sr:
            same += 1
        else:
            diff += 1
            rows.append((k, sr, sn))

    print(f"对比: {a.new}  →  {a.ref}")
    print(f"  项目总数      : {len(keys)}")
    print(f"  完全一致      : {same}  ({100*same/len(keys):.1f}%)")
    print(f"  存在差异      : {diff}")

    # 分类: y→n 是我们关掉了 / n→y 是我们打开了 / ABSENT 涉及版本差异
    buckets = {"新配置打开(n→y)": [], "新配置关闭(y→n)": [], "取值变化": [], "新增/消失": []}
    for k, sr, sn in rows:
        if sr in ("n",) and sn not in ("n", "ABSENT"):
            buckets["新配置打开(n→y)"].append((k, sr, sn))
        elif sr not in ("n", "ABSENT") and sn == "n":
            buckets["新配置关闭(y→n)"].append((k, sr, sn))
        elif "ABSENT" in (sr, sn):
            buckets["新增/消失"].append((k, sr, sn))
        else:
            buckets["取值变化"].append((k, sr, sn))

    for name, items in buckets.items():
        if not items:
            continue
        print(f"\n-- {name}  ({len(items)} 项) --")
        for k, sr, sn in items[: a.max]:
            print(f"   {k:<50} 参考={sr:<8} 新={sn}")
        if len(items) > a.max:
            print(f"   ... 另有 {len(items)-a.max} 项未显示")


if __name__ == "__main__":
    main()
