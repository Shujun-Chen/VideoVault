#!/usr/bin/env python3
"""全量 sha256 校验：磁盘文件与 manifest.jsonl 是否逐字节一致。

用法:
    python3 -I Tools/verify-integrity.py <导出目录>

退出码 0 = 全部通过；1 = 有不一致或缺失。
"""
import hashlib
import json
import os
import sys
import time

if len(sys.argv) < 2:
    print(__doc__)
    sys.exit(2)

D = sys.argv[1]
manifest = os.path.join(D, "manifest.jsonl")
if not os.path.exists(manifest):
    print(f"找不到清单: {manifest}", file=sys.stderr)
    sys.exit(2)

entries = [json.loads(l) for l in open(manifest, encoding="utf-8") if l.strip()]
total = len(entries)
total_bytes = sum(e.get("fileSize") or 0 for e in entries)

ok = bad = missing = 0
read_bytes = 0
t0 = time.time()

def sha(p):
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            h.update(chunk)
    return h.hexdigest()

for i, e in enumerate(entries, 1):
    p = os.path.join(D, e["exportedFile"])
    if not os.path.exists(p):
        missing += 1
        print(f"✗ 缺失 {e['exportedFile']}", flush=True)
        continue
    try:
        actual = sha(p)
    except Exception as ex:
        bad += 1
        print(f"✗ 读取失败 {e['exportedFile']}: {ex}", flush=True)
        continue
    read_bytes += e.get("fileSize") or 0
    if actual == e.get("sha256"):
        ok += 1
    else:
        bad += 1
        print(f"✗ 校验不一致 {e['exportedFile']}", flush=True)
        print(f"  清单 {e.get('sha256')}", flush=True)
        print(f"  实际 {actual}", flush=True)
    if i % 50 == 0 or i == total:
        el = max(time.time() - t0, 0.001)
        mbps = read_bytes / el / 1024 / 1024
        eta = (total_bytes - read_bytes) / max(read_bytes / el, 1)
        print(f"[{i}/{total}] 通过{ok} 失败{bad} 缺失{missing} | {read_bytes/1024**3:.1f}GiB {mbps:.0f}MB/s 预计剩余{eta/60:.0f}分钟", flush=True)

print(f"\n=== 全量 sha256 校验完成: {ok} 通过 / {bad} 不一致 / {missing} 缺失（共 {total}）===", flush=True)
failed = bad != 0 or missing != 0
print("RESULT:" + ("FAIL" if failed else "PASS"), flush=True)
sys.exit(1 if failed else 0)
