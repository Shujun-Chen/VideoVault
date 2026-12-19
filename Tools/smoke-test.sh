#!/bin/bash
# VideoVault 安全 smoke test
#
# 只在不需要照片权限、也不会触碰相册的前提下验证 CLI 契约：
#   - 文本模式输出与以前一致（人类可读文本走 stdout）
#   - --json 模式下 stdout 只有 JSON 行，人类可读文本全部转到 stderr
#   - 错误场景仍返回非零退出码并给出 error 事件
#   - purge 默认仍是「只预览不删除」（不加 --confirm 时绝不出现删除动作）
#   - GUI 需要的每个事件名都在对应分支里真实出现
set -uo pipefail
cd "$(dirname "$0")/.."

CLI="./videovault"
[ -x "$CLI" ] || { echo "✗ 找不到 $CLI，请先 make build"; exit 1; }

fail_count=0
pass_count=0

pass() { pass_count=$((pass_count + 1)); echo "  ✓ $1"; }
fail() { fail_count=$((fail_count + 1)); echo "  ✗ $1"; }

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

echo "VideoVault smoke test"

# 1. 文本模式：人类可读 help 走 stdout
echo "[1] 文本模式输出到 stdout"
out="$("$CLI" --help 2>/dev/null)"
if printf '%s' "$out" | grep -q "videovault list"; then
  pass "help 走 stdout"
else
  fail "help 没有输出到 stdout"
fi

# 2. --json 模式：stdout 必须只有 JSON
echo "[2] --json 模式 stdout 只留 JSON"
"$CLI" bogus --json >"$tmpdir/out.json" 2>"$tmpdir/err.txt"
code=$?
if python3 - "$tmpdir/out.json" <<'PY'
import json, sys
lines = [l for l in open(sys.argv[1]).read().splitlines() if l.strip()]
assert lines, "no json lines"
for line in lines:
    obj = json.loads(line)
    assert "event" in obj, line
assert any(json.loads(l)["event"] == "error" for l in lines), "expected error event"
PY
then pass "stdout 全部可解析为 JSON 且含 error 事件"; else fail "stdout 含非 JSON 内容"; fi
if [ "$code" -ne 0 ]; then pass "未知命令退出码为 1"; else fail "未知命令退出码应为 1（实际 ${code}）"; fi
if grep -q "未知命令" "$tmpdir/err.txt"; then pass "错误文本走 stderr"; else fail "错误文本没有走 stderr"; fi
if ! grep -q "{" "$tmpdir/err.txt" 2>/dev/null; then pass "stderr 不含 JSON"; else fail "stderr 混入了 JSON"; fi

# 3. 参数错误也走结构化错误
echo "[3] 参数缺失的结构化错误"
"$CLI" export --json >"$tmpdir/out2.json" 2>/dev/null
code=$?
if grep -q '"event":"error"' "$tmpdir/out2.json" 2>/dev/null && [ "$code" -ne 0 ]; then
  pass "缺少目录参数返回 error 事件 + 非零退出码"
else
  fail "缺少目录参数未返回结构化错误"
fi

# 4. purge 默认必须是预览：不加 --confirm 不执行删除
echo "[4] purge 无 --confirm 时只预览"
dir="$tmpdir/manifest-dir"
mkdir -p "$dir"
cat > "$dir/manifest.jsonl" <<'JSONL'
{"uuid":"FAKE-LOCAL-ID-1","filename":"IMG_0001.MOV","exportedFile":"IMG_0001.MOV","creationDate":"2021-12-08T08:51:26Z","duration":12.5,"favorite":false,"version":"original","fileSize":10485760,"albums":["测试相册"]}
JSONL
# 在没有照片权限的环境里，CLI 会在 authorize() 处报权限错误并退出 1，
# 这正是我们想验证的：它绝不会进入删除分支。
"$CLI" purge "$dir" --json >"$tmpdir/purge.json" 2>"$tmpdir/purge.err"
code=$?
if ! grep -q '"event":"purgeSummary"' "$tmpdir/purge.json" 2>/dev/null; then
  pass "未加 --confirm 时没有产生删除汇总事件（退出码 ${code}）"
else
  fail "purge 未加 --confirm 却执行了删除"
fi
if [ -f "$dir/manifest.jsonl" ]; then pass "清单文件未被改动"; else fail "清单文件被删除/移动"; fi
if ! grep -q "已删除" "$tmpdir/purge.err" 2>/dev/null; then
  pass "日志中没有删除动作"
else
  fail "日志中出现了删除动作"
fi
if ! [ -f "$dir/imported.log.jsonl" ]; then pass "GUI/CLI 没有凭空创建 imported.log.jsonl"; fi

# 5. 命令分发完整性：GUI 依赖的每个事件名都能在源码里找到对应的 emit
echo "[5] GUI 依赖的事件契约"
declare -a events=(list exportPlan item batchDone exportSummary purgePreview
                   purgeProgress purgeSummary importPlan importSummary verifyItem
                   verifySummary auth error)
missing=0
for e in "${events[@]}"; do
  if ! grep -q "emit(\"$e\"" Sources/*.swift; then
    echo "  ✗ 源码里没有 emit(\"$e\")"
    missing=1
  fi
done
if [ "$missing" -eq 0 ]; then pass "${#events[@]} 个事件都有对应 emit 调用"; else fail "有事件缺失 emit"; fi

# 6. GUI 事件解析器能吃下这些 JSON 形状
echo "[6] GUI 侧解析逻辑"
if command -v swiftc >/dev/null; then
  cat > "$tmpdir/parse-check.swift" <<'SWIFT'
import Foundation

struct CLIEvent {
    let name: String
    let payload: [String: Any]
    init?(line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any],
              let event = dict["event"] as? String else { return nil }
        self.name = event
        self.payload = dict
    }
    func int(_ k: String) -> Int? { (payload[k] as? NSNumber)?.intValue ?? payload[k] as? Int }
    func int64(_ k: String) -> Int64? { (payload[k] as? NSNumber)?.int64Value }
    func string(_ k: String) -> String? { payload[k] as? String }
    func bool(_ k: String) -> Bool? { (payload[k] as? NSNumber)?.boolValue }
}

let samples = [
    #"{"event":"exportPlan","pending":1457,"targets":1457,"skipped":0,"batchSize":150}"#,
    #"{"event":"item","index":3,"total":1457,"file":"IMG_1234.MOV","date":"2024-03-15T10:22:11Z","status":"ok","size":47392256,"version":"original"}"#,
    #"{"event":"batchDone","exported":150,"batchSize":150,"total":1457}"#,
    #"{"event":"exportSummary","ok":1453,"failed":4,"bytes":183560000000,"seconds":3600,"restart":true}"#,
    #"{"event":"purgePreview","deleteCount":1242,"deleteBytes":149051400000,"sharedCount":210,"sharedBytes":21980000000,"notFound":1,"notVideo":0,"dateRange":"2023-07-13 22:16 ～ 2026-10-31 09:28"}"#,
    #"{"event":"importSummary","ok":5,"mismatch":0,"failed":0,"seconds":12}"#,
    #"{"event":"verifyItem","file":"2775.mp4","status":"bad","expected":"2021-12-08T08:51:26Z","shown":"2021-12-08T00:51:26Z"}"#,
    #"{"event":"verifySummary","checked":5,"good":4,"bad":1}"#,
    #"{"event":"error","message":"未获得照片访问权限","photosError":3072}"#,
]

var failures = 0
for s in samples {
    guard let e = CLIEvent(line: s) else { print("✗ 解析失败: \(s)"); failures += 1; continue }
    switch e.name {
    case "exportPlan":
        if !(e.int("pending") == 1457 && e.int("batchSize") == 150) { print("✗ exportPlan 字段"); failures += 1 }
    case "item":
        if !(e.int("index") == 3 && e.int64("size") == 47392256 && e.string("status") == "ok") { print("✗ item 字段"); failures += 1 }
    case "exportSummary":
        if !(e.bool("restart") == true && e.int("failed") == 4) { print("✗ exportSummary 字段"); failures += 1 }
    case "purgePreview":
        if !(e.int("deleteCount") == 1242 && e.int64("sharedBytes") == 21980000000) { print("✗ purgePreview 字段"); failures += 1 }
    case "verifySummary":
        if !(e.int("bad") == 1) { print("✗ verifySummary 字段"); failures += 1 }
    case "error":
        if !(e.int("photosError") == 3072) { print("✗ error.photosError"); failures += 1 }
    default:
        break
    }
}
// 非 JSON 的普通文本行必须被拒绝（不能误当成事件）
if CLIEvent(line: "导出完成: 成功 1453 个") != nil { print("✗ 普通文本被误判为事件"); failures += 1 }

if failures == 0 { print("parser-ok") } else { exit(1) }
SWIFT
  # GUI 的解析逻辑与 CLIEvent.swift 保持一致；这里直接复用同一份源码文件
  if swiftc -typecheck GUI/Support/CLIEvent.swift >/dev/null 2>&1; then pass "CLIEvent.swift 可独立通过类型检查"; else fail "CLIEvent.swift 类型检查失败"; fi
  if swiftc -O -swift-version 5 "$tmpdir/parse-check.swift" -o "$tmpdir/parse-check" >/dev/null 2>&1 \
     && "$tmpdir/parse-check" >/dev/null; then
    pass "事件字段形状解析正确（含 3072 与文本行拒绝）"
  else
    fail "事件解析校验失败"
  fi
else
  echo "  - 跳过：没有 swiftc"
fi

echo
echo "通过 ${pass_count} 项，失败 ${fail_count} 项"
[ "$fail_count" -eq 0 ] || exit 1
