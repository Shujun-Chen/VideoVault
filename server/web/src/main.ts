// VideoVault web GUI. Pure rendering + job polling: every action starts a
// `videovault <cmd> --json` job through the Go server and consumes its events.

interface JobEvent { event: string; [k: string]: unknown }
interface JobResult { events: JobEvent[]; text: string[]; done: boolean; exitCode: number; error: string }
interface JobRequest { command: string; [k: string]: unknown }

const app = document.getElementById('app') as HTMLElement;
const picker = document.getElementById('picker') as HTMLElement;
let activeTab = 'overview';
let logLines: string[] = [];

function esc(v: unknown): string {
  return String(v ?? '').replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c] as string));
}
function fmtBytes(n: number): string {
  if (!n) return '0 B';
  const kb = n / 1024;
  if (kb < 1024) return kb.toFixed(1) + ' KB';
  const mb = kb / 1024;
  if (mb < 1024) return mb.toFixed(1) + ' MB';
  return (mb / 1024).toFixed(2) + ' GB';
}
function $(id: string): HTMLElement { return document.getElementById(id) as HTMLElement; }
function pushLog(lines: string[]): void {
  for (const l of lines) logLines.push(l);
  if (logLines.length > 400) logLines = logLines.slice(-400);
  const el = document.getElementById('logbox');
  if (el) { el.textContent = logLines.join('\n'); el.scrollTop = el.scrollHeight; }
}

async function startJob(req: JobRequest): Promise<string> {
  const res = await fetch('/api/jobs', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(req) });
  const data = (await res.json()) as { id?: string; error?: string };
  if (!res.ok || !data.id) throw new Error(data.error || '无法启动作业');
  return data.id;
}

async function pollJob(id: string): Promise<JobResult> {
  const res = await fetch('/api/jobs/' + id, { cache: 'no-store' });
  return (await res.json()) as JobResult;
}

/** Run one CLI job to completion, passing newly arrived events to onEvent. */
async function runJob(req: JobRequest, onEvent?: (ev: JobEvent) => void): Promise<JobResult> {
  const id = await startJob(req);
  let seen = 0;
  let lastText = 0;
  for (;;) {
    const r = await pollJob(id);
    for (; seen < r.events.length; seen++) onEvent?.(r.events[seen]);
    if (r.text.length > lastText) { pushLog(r.text.slice(lastText)); lastText = r.text.length; }
    if (r.done) return r;
    await new Promise((resolve) => window.setTimeout(resolve, 400));
  }
}

function lastEvent(events: JobEvent[], name: string): JobEvent | undefined {
  for (let i = events.length - 1; i >= 0; i--) if (events[i].event === name) return events[i];
  return undefined;
}

// ------------------------------------------------------------- directory picker

async function openPicker(target: HTMLInputElement): Promise<void> {
  let path = target.value.trim();
  const render = async (): Promise<void> => {
    const r = await fetch('/api/ls?path=' + encodeURIComponent(path), { cache: 'no-store' });
    const data = (await r.json()) as { exists: boolean; path: string; parent: string; dirs: string[] };
    path = data.path;
    picker.hidden = false;
    picker.innerHTML = `
      <div class="box">
        <div class="row"><strong>选择目录</strong><span class="note" style="flex:1;overflow:hidden;text-overflow:ellipsis">${esc(data.path)}</span></div>
        <div class="row">
          <button class="btn" id="pk-up" ${data.parent ? '' : 'disabled'}>上级</button>
          <button class="btn primary" id="pk-choose">选择此目录</button>
          <button class="btn" id="pk-cancel">取消</button>
        </div>
        <div class="dirs">${data.exists ? (data.dirs.length ? data.dirs.map((d) => `<div data-d="${esc(d)}">📁 ${esc(d)}</div>`).join('') : '<div class="note" style="padding:8px 10px">没有子目录</div>') : '<div class="note" style="padding:8px 10px">目录不存在</div>'}</div>
      </div>`;
    picker.querySelectorAll<HTMLElement>('.dirs div[data-d]').forEach((el) => {
      el.addEventListener('click', () => { path = (path.endsWith('/') ? path : path + '/') + el.dataset.d; void render(); });
    });
    $('pk-up').addEventListener('click', () => { path = data.parent; void render(); });
    $('pk-choose').addEventListener('click', () => { target.value = data.path; picker.hidden = true; });
    $('pk-cancel').addEventListener('click', () => { picker.hidden = true; });
  };
  await render();
}

// --------------------------------------------------------------------- layout

function layout(): void {
  app.innerHTML = `
    <section class="tab" id="tab-overview">
      <div class="card">
        <h2>概览</h2>
        <div class="row">
          <label>相册（留空 = 全部）</label><input type="text" id="ov-album" placeholder="相册名">
          <button class="btn primary" id="ov-run">加载概览</button>
        </div>
        <div id="ov-out" class="note">读取相册中的视频数量、大小和年份分布。</div>
      </div>
    </section>

    <section class="tab" id="tab-export" hidden>
      <div class="card">
        <h2>导出到目录</h2>
        <div class="row">
          <input type="text" class="grow" id="ex-dir" placeholder="输出目录，例如 /Volumes/MyDrive/VideoBackup">
          <button class="btn" id="ex-browse">浏览…</button>
        </div>
        <div class="row">
          <label>相册</label><input type="text" id="ex-album" placeholder="留空 = 全部" style="width:120px">
          <label>从</label><input type="date" id="ex-from">
          <label>到</label><input type="date" id="ex-to">
          <label>排除最近</label><input type="number" id="ex-exclude" min="0" value="0" style="width:64px"><label>天</label>
        </div>
        <div class="row">
          <label><input type="checkbox" id="ex-fav"> 仅收藏</label>
          <label>数量上限</label><input type="number" id="ex-limit" min="0" value="0" style="width:70px">
          <label>版本</label><select id="ex-version"><option value="current">当前版本（默认）</option><option value="original">始终原片</option></select>
          <label><input type="checkbox" id="ex-nodedup"> 忽略已有清单（--no-dedup）</label>
          <button class="btn primary" id="ex-run">开始导出</button>
        </div>
        <div class="note">导出会把拍摄日期写进文件属性，并追加到目录里的 manifest.jsonl。可随时中断、重新运行同一命令自动续传。</div>
      </div>
      <div class="card">
        <h2>进度</h2>
        <div class="progress"><i id="ex-bar"></i></div>
        <div id="ex-status" class="note">尚未开始。</div>
        <div id="ex-list" class="list"></div>
      </div>
    </section>

    <section class="tab" id="tab-restore" hidden>
      <div class="card">
        <h2>从导出目录恢复</h2>
        <div class="row">
          <input type="text" class="grow" id="rs-dir" placeholder="导出目录（含 manifest.jsonl）">
          <button class="btn" id="rs-browse">浏览…</button>
        </div>
        <div class="row">
          <label>相册覆盖</label><input type="text" id="rs-album" placeholder="留空 = 按清单" style="width:150px">
          <label>数量上限</label><input type="number" id="rs-limit" min="0" value="0" style="width:70px">
          <button class="btn" id="rs-preview">预览导入</button>
          <button class="btn primary" id="rs-run">开始导入</button>
          <button class="btn" id="rs-verify">校验日期</button>
        </div>
        <div class="note">导入按清单把日期、收藏、位置、相册写回相册（不依赖文件内嵌元数据）。已导入过的会跳过，可重复执行续传。</div>
      </div>
      <div class="card">
        <h2>进度</h2>
        <div class="progress"><i id="rs-bar"></i></div>
        <div id="rs-status" class="note">尚未开始。</div>
        <div id="rs-list" class="list"></div>
      </div>
    </section>

    <section class="tab" id="tab-purge" hidden>
      <div class="card">
        <h2>从相册清理已导出视频（释放 iCloud 空间）</h2>
        <div class="row">
          <input type="text" class="grow" id="pg-dir" placeholder="导出目录（含 manifest.jsonl）">
          <button class="btn" id="pg-browse">浏览…</button>
        </div>
        <div class="row">
          <label>数量上限</label><input type="number" id="pg-limit" min="0" value="0" style="width:70px">
          <label><input type="checkbox" id="pg-shared"> 连 iCloud 共享图库一起删除（--include-shared）</label>
          <button class="btn primary" id="pg-preview">预览清理</button>
          <button class="btn danger" id="pg-confirm" disabled>确认删除</button>
        </div>
        <div class="warnbox">安全设计：只按清单 localIdentifier 精确匹配并再一次校验是视频；默认跳过 iCloud 共享图库；默认仅预览，必须点两次才删除；删除后进入相册「最近删除」，30 天内可恢复。</div>
        <div id="pg-out" class="note"></div>
      </div>
      <div class="card">
        <h2>进度</h2>
        <div class="progress"><i id="pg-bar"></i></div>
        <div id="pg-status" class="note">尚未开始。</div>
      </div>
    </section>

    <div class="card">
      <div class="row"><h2 style="flex:1">运行日志</h2><button class="btn" id="log-clear">清空</button></div>
      <pre class="log" id="logbox"></pre>
    </div>
  `;

  document.querySelectorAll<HTMLButtonElement>('nav button').forEach((b) => {
    b.addEventListener('click', () => {
      activeTab = b.dataset.tab as string;
      document.querySelectorAll<HTMLButtonElement>('nav button').forEach((x) => x.classList.toggle('active', x === b));
      (['overview', 'export', 'restore', 'purge'] as const).forEach((t) => {
        $('tab-' + t).hidden = t !== activeTab;
      });
    });
  });
  $('log-clear').addEventListener('click', () => { logLines = []; pushLog([]); });
  wireOverview();
  wireExport();
  wireRestore();
  wirePurge();
}

function fmtDate(iso: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) return iso;
  const p = (n: number) => String(n).padStart(2, '0');
  return d.getFullYear() + '-' + p(d.getMonth() + 1) + '-' + p(d.getDate()) + ' ' + p(d.getHours()) + ':' + p(d.getMinutes());
}

function statBox(k: string, v: string): string {
  return '<div class="stat"><div class="k">' + esc(k) + '</div><div class="v">' + esc(v) + '</div></div>';
}

function wireOverview(): void {
  $('ov-run').addEventListener('click', async () => {
    const album = ($('ov-album') as HTMLInputElement).value.trim();
    $('ov-out').innerHTML = '<span class="note">正在读取相册…</span>';
    try {
      const res = await runJob({ command: 'list', album });
      const list = lastEvent(res.events, 'list');
      if (!list) {
        const err = lastEvent(res.events, 'error');
        $('ov-out').innerHTML = '<span class="err">' + esc(err && err.message ? err.message : '读取失败') + '</span>';
        return;
      }
      const years = (list.years as { year: number; count: number; bytes: number }[]) || [];
      const maxBytes = Math.max(1, ...years.map((y) => y.bytes));
      const range = list.minDate ? fmtDate(String(list.minDate)) + ' ~ ' + fmtDate(String(list.maxDate)) : '—';
      let html = '<div class="stats">'
        + statBox('视频总数', String(list.total) + ' 个')
        + statBox('总大小', fmtBytes(Number(list.bytes || 0)))
        + statBox('总时长', Math.round(Number(list.seconds || 0) / 60) + ' 分钟')
        + statBox('拍摄范围', range)
        + '</div>';
      if (Number(list.orphans || 0) > 0) html += '<div class="note">其中 ' + esc(list.orphans) + ' 个不在任何个人相册中（仍会全部导出）</div>';
      html += '<div class="list">';
      for (const y of years) {
        const pct = Math.round((y.bytes / maxBytes) * 100);
        html += '<div class="year"><span class="mono" style="width:46px">' + esc(y.year) + '</span><span class="bar"><i style="width:' + pct + '%"></i></span><span class="mono" style="width:160px;text-align:right">' + esc(y.count) + ' 个 · ' + esc(fmtBytes(y.bytes)) + '</span></div>';
      }
      html += '</div>';
      $('ov-out').innerHTML = html;
    } catch (e) {
      $('ov-out').innerHTML = '<span class="err">' + esc((e as Error).message) + '</span>';
    }
  });
}

function appendItem(listEl: HTMLElement, status: string, text: string, right: string): void {
  const div = document.createElement('div');
  div.className = 'item';
  const mark = status === 'ok' ? '✓' : status === 'mismatch' ? '⚠' : '✗';
  const cls = status === 'ok' ? 'st-ok' : status === 'mismatch' ? 'st-mismatch' : 'st-fail';
  div.innerHTML = '<span class="' + cls + '">' + mark + '</span><span style="flex:1">' + esc(text) + '</span><span class="note">' + esc(right) + '</span>';
  listEl.appendChild(div);
  listEl.scrollTop = listEl.scrollHeight;
}

let exporting = false;
function wireExport(): void {
  $('ex-browse').addEventListener('click', () => void openPicker($('ex-dir') as HTMLInputElement));
  $('ex-run').addEventListener('click', async () => {
    if (exporting) return;
    const dir = ($('ex-dir') as HTMLInputElement).value.trim();
    if (!dir) { $('ex-status').innerHTML = '<span class="err">请先填写输出目录</span>'; return; }
    exporting = true;
    ($('ex-run') as HTMLButtonElement).disabled = true;
    const listEl = $('ex-list');
    listEl.innerHTML = '';
    $('ex-bar').style.width = '0%';
    let ok = 0, failed = 0, bytes = 0, total = 0;
    const onEvent = (ev: JobEvent): void => {
      if (ev.event === 'exportPlan') {
        total = Number(ev.pending || 0);
        $('ex-status').textContent = '共 ' + ev.targets + ' 个匹配，已导出 ' + ev.skipped + ' 个，本次待导出 ' + ev.pending + ' 个';
      } else if (ev.event === 'item') {
        const good = ev.status === 'ok';
        if (good) { ok++; bytes += Number(ev.size || 0); } else { failed++; }
        const done = ok + failed;
        $('ex-bar').style.width = total ? Math.min(100, Math.round((done / total) * 100)) + '%' : '0%';
        $('ex-status').textContent = '进行中：成功 ' + ok + ' 个，失败 ' + failed + ' 个，已导出 ' + fmtBytes(bytes) + '（' + done + '/' + total + '）';
        appendItem(listEl, good ? 'ok' : 'fail', String(ev.file), good ? fmtBytes(Number(ev.size || 0)) : String(ev.error || ''));
      } else if (ev.event === 'batchDone') {
        $('ex-status').textContent = '本批 ' + ev.exported + ' 个完成，自动继续下一批…';
      }
    };
    try {
      for (let round = 0; round < 50; round++) {
        const req: JobRequest = {
          command: 'export',
          dir,
          album: ($('ex-album') as HTMLInputElement).value.trim(),
          from: ($('ex-from') as HTMLInputElement).value,
          to: ($('ex-to') as HTMLInputElement).value,
          excludeDays: Number(($('ex-exclude') as HTMLInputElement).value) || 0,
          favorites: ($('ex-fav') as HTMLInputElement).checked,
          limit: Number(($('ex-limit') as HTMLInputElement).value) || 0,
          version: ($('ex-version') as HTMLSelectElement).value,
          noDedup: ($('ex-nodedup') as HTMLInputElement).checked,
        };
        const res = await runJob(req, onEvent);
        const summary = lastEvent(res.events, 'exportSummary');
        if (summary && summary.restart) continue;
        if (summary) {
          $('ex-status').textContent = '导出完成：成功 ' + summary.ok + ' 个，失败 ' + summary.failed + ' 个，共 ' + fmtBytes(Number(summary.bytes || 0)) + '，耗时 ' + summary.seconds + ' 秒';
          $('ex-bar').style.width = '100%';
        } else {
          const err = lastEvent(res.events, 'error');
          $('ex-status').innerHTML = '<span class="err">' + esc(err && err.message ? err.message : '导出失败') + '</span>';
        }
        break;
      }
    } catch (e) {
      $('ex-status').innerHTML = '<span class="err">' + esc((e as Error).message) + '</span>';
    }
    exporting = false;
    ($('ex-run') as HTMLButtonElement).disabled = false;
  });
}

let restoring = false;
function wireRestore(): void {
  $('rs-browse').addEventListener('click', () => void openPicker($('rs-dir') as HTMLInputElement));
  const dirVal = (): string => ($('rs-dir') as HTMLInputElement).value.trim();
  const albumVal = (): string => ($('rs-album') as HTMLInputElement).value.trim();
  const limitVal = (): number => Number(($('rs-limit') as HTMLInputElement).value) || 0;

  $('rs-preview').addEventListener('click', async () => {
    const dir = dirVal();
    if (!dir) { $('rs-status').innerHTML = '<span class="err">请先填写导出目录</span>'; return; }
    const listEl = $('rs-list');
    listEl.innerHTML = '';
    $('rs-status').textContent = '读取清单…';
    const res = await runJob({ command: 'import', dir, album: albumVal(), dryRun: true, limit: limitVal() });
    const plan = lastEvent(res.events, 'importPlan');
    for (const ev of res.events) {
      if (ev.event === 'importPreviewItem') {
        const albums = Array.isArray(ev.albums) && (ev.albums as string[]).length ? ' → ' + (ev.albums as string[]).join('、') : '';
        appendItem(listEl, 'ok', String(ev.file), String(ev.date) + albums);
      }
    }
    if (plan) $('rs-status').textContent = '清单共 ' + plan.total + ' 个，已导入 ' + plan.already + ' 个，本次待导入 ' + plan.pending + ' 个（预览，未实际导入）';
    else {
      const err = lastEvent(res.events, 'error');
      $('rs-status').innerHTML = '<span class="err">' + esc(err && err.message ? err.message : '预览失败') + '</span>';
    }
  });

  $('rs-run').addEventListener('click', async () => {
    if (restoring) return;
    const dir = dirVal();
    if (!dir) { $('rs-status').innerHTML = '<span class="err">请先填写导出目录</span>'; return; }
    restoring = true;
    ($('rs-run') as HTMLButtonElement).disabled = true;
    const listEl = $('rs-list');
    listEl.innerHTML = '';
    $('rs-bar').style.width = '0%';
    let total = 0, done = 0;
    const res = await runJob({ command: 'import', dir, album: albumVal(), dryRun: false, limit: limitVal() }, (ev) => {
      if (ev.event === 'importPlan') { total = Number(ev.pending || 0); $('rs-status').textContent = '本次待导入 ' + total + ' 个'; }
      else if (ev.event === 'item') {
        done++;
        $('rs-bar').style.width = total ? Math.min(100, Math.round((done / total) * 100)) + '%' : '0%';
        const status = String(ev.status || 'fail');
        appendItem(listEl, status, String(ev.file), status === 'ok' ? '日期已恢复' : String(ev.error || ev.shown || ''));
      }
    });
    const summary = lastEvent(res.events, 'importSummary');
    if (summary) {
      $('rs-status').textContent = '导入完成：成功 ' + summary.ok + ' 个，日期异常 ' + summary.mismatch + ' 个，失败 ' + summary.failed + ' 个，耗时 ' + summary.seconds + ' 秒';
      $('rs-bar').style.width = '100%';
    } else {
      const err = lastEvent(res.events, 'error');
      $('rs-status').innerHTML = '<span class="err">' + esc(err && err.message ? err.message : '导入失败') + '</span>';
    }
    restoring = false;
    ($('rs-run') as HTMLButtonElement).disabled = false;
  });

  $('rs-verify').addEventListener('click', async () => {
    const dir = dirVal();
    if (!dir) { $('rs-status').innerHTML = '<span class="err">请先填写导出目录</span>'; return; }
    const listEl = $('rs-list');
    listEl.innerHTML = '';
    $('rs-status').textContent = '正在核对日期…';
    const res = await runJob({ command: 'verify', dir });
    for (const ev of res.events) {
      if (ev.event === 'verifyItem') {
        const status = String(ev.status || 'bad');
        appendItem(listEl, status, String(ev.file), status === 'ok' ? '日期正确' : '期望 ' + fmtDate(String(ev.expected)) + ' / 实际 ' + String(ev.shownText || (ev.shown ? fmtDate(String(ev.shown)) : '已删除')));
      }
    }
    const s = lastEvent(res.events, 'verifySummary');
    if (s) $('rs-status').textContent = '核对完成：' + s.checked + ' 个中日期正确 ' + s.good + ' 个，异常 ' + s.bad + ' 个';
    else {
      const err = lastEvent(res.events, 'error');
      $('rs-status').innerHTML = '<span class="err">' + esc(err && err.message ? err.message : '核对失败') + '</span>';
    }
  });
}

let purging = false;
function wirePurge(): void {
  $('pg-browse').addEventListener('click', () => void openPicker($('pg-dir') as HTMLInputElement));
  const confirmBtn = $('pg-confirm') as HTMLButtonElement;
  const buildReq = (confirm: boolean): JobRequest => ({
    command: 'purge',
    dir: ($('pg-dir') as HTMLInputElement).value.trim(),
    limit: Number(($('pg-limit') as HTMLInputElement).value) || 0,
    includeShared: ($('pg-shared') as HTMLInputElement).checked,
    confirm,
  });

  $('pg-preview').addEventListener('click', async () => {
    const req = buildReq(false);
    if (!req.dir) { $('pg-out').innerHTML = '<span class="err">请先填写导出目录</span>'; return; }
    confirmBtn.disabled = true;
    $('pg-out').innerHTML = '';
    $('pg-status').textContent = '正在统计…';
    const res = await runJob(req);
    const p = lastEvent(res.events, 'purgePreview');
    if (!p) {
      const err = lastEvent(res.events, 'error');
      $('pg-status').innerHTML = '<span class="err">' + esc(err && err.message ? err.message : '预览失败') + '</span>';
      return;
    }
    $('pg-status').textContent = '预览完成（尚未删除）';
    $('pg-out').innerHTML = '<div class="stats">'
      + statBox('将删除', String(p.deleteCount) + ' 个')
      + statBox('总大小', fmtBytes(Number(p.deleteBytes || 0)))
      + statBox('共享图库已跳过', String(p.sharedCount) + ' 个')
      + statBox('相册中已不存在', String(p.notFound) + ' 个')
      + '</div>'
      + '<div class="note">拍摄时间范围：' + esc(p.dateRange || '—') + '。确认后删除进入相册「最近删除」，30 天内可恢复；需在相册 App 清空「最近删除」才会真正释放 iCloud 空间。</div>';
    confirmBtn.disabled = Number(p.deleteCount || 0) === 0;
  });

  confirmBtn.addEventListener('click', async () => {
    if (purging) return;
    purging = true;
    confirmBtn.disabled = true;
    $('pg-bar').style.width = '0%';
    const res = await runJob(buildReq(true), (ev) => {
      if (ev.event === 'purgeProgress') {
        const pct = Number(ev.total ? Math.round((Number(ev.deleted) / Number(ev.total)) * 100) : 0);
        $('pg-bar').style.width = pct + '%';
        $('pg-status').textContent = '已删除 ' + ev.deleted + '/' + ev.total + ' 个…';
      } else if (ev.event === 'purgeError') {
        $('pg-status').innerHTML = '<span class="err">' + esc(String(ev.error || '删除失败')) + '</span>';
      }
    });
    const s = lastEvent(res.events, 'purgeSummary');
    if (s) {
      $('pg-status').textContent = '删除完成：' + s.deleted + '/' + s.total + ' 个已进入「最近删除」，耗时 ' + s.seconds + ' 秒。下一步：打开相册 App → 最近删除 → 清空。';
      $('pg-bar').style.width = '100%';
    } else {
      const err = lastEvent(res.events, 'error');
      if (err) $('pg-status').innerHTML = '<span class="err">' + esc(err.message || '删除失败') + '</span>';
    }
    purging = false;
  });
}

layout();
