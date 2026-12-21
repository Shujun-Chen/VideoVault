//! Command implementations. Shared helpers first, then list / pending / inspect /
//! verify / delete / verify-integrity; export, import and purge live in their
//! own modules because they are the longest.

pub mod export;
pub mod import;
pub mod purge;

use crate::bridge::{self, BridgeAsset, BridgeFailure};
use crate::models::*;
use crate::output::{emit, fail, say, say_empty};
use chrono::{DateTime, Datelike, Utc};
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::path::Path;

// ------------------------------------------------------------ shared helpers --

fn is_authorized(status: &str) -> bool {
    status.contains("authorized") || status.contains("limited")
}

/// Ask for Photos access (read/write). Emits the "auth" event and fails with
/// the same guidance text as before when access is denied.
pub fn authorize() {
    let status = bridge::auth_status();
    emit_auth(&status);
    if is_authorized(&status) {
        return;
    }
    say(&format!("当前授权状态: {}", status));
    if !status.contains("notDetermined") {
        fail("照片访问已被拒绝。请到 系统设置 > 隐私与安全性 > 照片，为运行本程序的应用勾选\"允许完整访问\"，然后重新运行");
    }
    say("等待照片访问授权…（请在弹窗中点\"允许\"）");
    let new_status = bridge::auth_request();
    if !is_authorized(&new_status) {
        emit_auth(&new_status);
        fail(&format!(
            "未获得照片访问权限（{}）。可到 系统设置 > 隐私与安全性 > 照片 中开启，或运行 `tccutil reset Photos` 后重试",
            new_status
        ));
    }
    emit_auth(&new_status);
}

fn emit_auth(status: &str) {
    let mut m = Map::new();
    m.insert("status".to_string(), Value::String(status.to_string()));
    emit("auth", m);
}

/// Fetch all videos (iCloud-only included), sorted by creation date ascending.
pub fn fetch_videos(album: Option<&str>) -> Vec<BridgeAsset> {
    match bridge::assets(album) {
        Ok(out) => {
            if out.album_not_found {
                let name = album.unwrap_or("");
                let list = if out.albums.is_empty() { "（无）".to_string() } else { out.albums.join("、") };
                fail(&format!("找不到相册「{}」，现有相册:\n{}", name, list));
            }
            if let Some(err) = out.error {
                fail(&format!("读取相册失败: {}", err));
            }
            out.assets
        }
        Err(e) => fail(&e),
    }
}

pub fn load_manifest(dir: &Path) -> Vec<ManifestEntry> {
    let path = dir.join("manifest.jsonl");
    let Ok(data) = fs::read_to_string(&path) else {
        fail(&format!("找不到清单 {}", path.display()));
    };
    let mut out = Vec::new();
    for line in data.lines() {
        if line.trim().is_empty() {
            continue;
        }
        if let Ok(e) = serde_json::from_str::<ManifestEntry>(line) {
            out.push(e);
        }
    }
    if out.is_empty() {
        fail(&format!("清单为空: {}", path.display()));
    }
    out
}

pub fn load_imported_log(dir: &Path) -> Vec<ImportedRecord> {
    let path = dir.join("imported.log.jsonl");
    let Ok(data) = fs::read_to_string(&path) else {
        return Vec::new();
    };
    let mut out = Vec::new();
    for line in data.lines() {
        if line.trim().is_empty() {
            continue;
        }
        if let Ok(r) = serde_json::from_str::<ImportedRecord>(line) {
            out.push(r);
        }
    }
    out
}

pub fn append_record(dir: &Path, record: &ImportedRecord) {
    let path = dir.join("imported.log.jsonl");
    if let Ok(line) = serde_json::to_string(record) {
        let _ = append_line_durable(&path, &line);
    }
}

pub fn put_photos_error(fields: &mut Map<String, Value>, failure: &BridgeFailure) {
    if let Some(code) = failure.photos_error {
        fields.insert("photosError".to_string(), json!(code));
    }
}

pub fn opt_iso(d: Option<DateTime<Utc>>) -> Value {
    match d {
        Some(v) => Value::String(iso_string(&v)),
        None => Value::Null,
    }
}

// ---------------------------------------------------------------------- list --

struct YearStat {
    count: i64,
    size: i64,
    secs: f64,
}

pub fn cmd_list(album: Option<String>) {
    authorize();
    let assets = fetch_videos(album.as_deref());
    let total = assets.len();

    let mut by_year: BTreeMap<i32, YearStat> = BTreeMap::new();
    let mut all_size: i64 = 0;
    let mut all_secs: f64 = 0.0;
    let mut min_date: Option<DateTime<Utc>> = None;
    let mut max_date: Option<DateTime<Utc>> = None;

    for a in &assets {
        let Some(d) = a.creation_dt() else { continue };
        min_date = Some(match min_date { Some(m) if m <= d => m, _ => d });
        max_date = Some(match max_date { Some(m) if m >= d => m, _ => d });
        let year = to_local(&d).year();
        let size = a.resource_of_type(2).or_else(|| a.resources.first()).and_then(|r| r.size).unwrap_or(0);
        let entry = by_year.entry(year).or_insert(YearStat { count: 0, size: 0, secs: 0.0 });
        entry.count += 1;
        entry.size += size;
        entry.secs += a.duration;
        all_size += size;
        all_secs += a.duration;
    }

    let album_note = album.as_ref().map(|a| format!("（相册「{}」）", a)).unwrap_or_default();
    say(&format!("视频总数: {} 个{}", total, album_note));
    if let (Some(s), Some(e)) = (min_date, max_date) {
        say(&format!("拍摄日期范围: {} ~ {}", format_ymd_hm(&s), format_ymd_hm(&e)));
    }
    say(&format!("总大小约: {}，总时长约: {} 分钟", human_size(all_size), (all_secs / 60.0) as i64));
    say_empty();
    say("按年份分布:");
    for (year, v) in &by_year {
        say(&format!("  {} 年: {} 个, {}", year, v.count, human_size(v.size)));
    }

    let orphan = assets.iter().filter(|a| a.albums.is_empty()).count();
    if orphan > 0 && album.is_none() {
        say(&format!("\n其中 {} 个不在任何个人相册中（仍会全部导出）", orphan));
    }

    let years: Vec<Value> = by_year
        .iter()
        .map(|(y, v)| json!({"year": y, "count": v.count, "bytes": v.size}))
        .collect();
    let mut fields = Map::new();
    fields.insert("total".to_string(), json!(total));
    fields.insert("bytes".to_string(), json!(all_size));
    fields.insert("seconds".to_string(), json!(all_secs as i64));
    fields.insert("orphans".to_string(), json!(orphan));
    fields.insert("years".to_string(), Value::Array(years));
    if let Some(a) = &album {
        fields.insert("album".to_string(), Value::String(a.clone()));
    }
    if let Some(s) = min_date {
        fields.insert("minDate".to_string(), Value::String(iso_string(&s)));
    }
    if let Some(e) = max_date {
        fields.insert("maxDate".to_string(), Value::String(iso_string(&e)));
    }
    emit("list", fields);
}

// ------------------------------------------------------------------- pending --

pub fn cmd_pending(dir: &Path, exclude_days: i64) {
    authorize();
    let entries = load_manifest(dir);
    let done: HashSet<String> = entries.iter().map(|e| e.uuid.clone()).collect();
    let cutoff: Option<DateTime<Utc>> = if exclude_days > 0 {
        Some(Utc::now() - chrono::Duration::days(exclude_days))
    } else {
        None
    };
    let assets = fetch_videos(None);
    let pending: Vec<&BridgeAsset> = assets
        .iter()
        .filter(|a| !done.contains(&a.uuid))
        .filter(|a| match (cutoff, a.creation_dt()) {
            (Some(c), Some(d)) => d < c,
            _ => true,
        })
        .collect();

    say(&format!("真正待导出（已排除最近 {} 天）: {} 个\n", exclude_days, pending.len()));
    let mut plan = Map::new();
    plan.insert("pending".to_string(), json!(pending.len() as i64));
    plan.insert("excludeDays".to_string(), json!(exclude_days));
    plan.insert("dir".to_string(), Value::String(dir.display().to_string()));
    emit("pendingPlan", plan);

    for (i, a) in pending.iter().enumerate() {
        let orig = a.resource_of_type(2);
        let edit = a.resource_of_type(6);
        let name = orig
            .map(|r| r.filename.clone())
            .or_else(|| edit.map(|r| r.filename.clone()))
            .unwrap_or_else(|| "?".to_string());
        let date = a.creation_dt().map(|d| format_ymd_hms(&d)).unwrap_or_else(|| "?".to_string());
        say(&format!("[{}] {}  {}", i, name, date));
        say(&format!("    uuid={}", a.uuid));
        say(&format!(
            "    hasAdjustments={}  duration={:.0}s  {}x{}",
            a.has_adjustments, a.duration, a.pixel_width, a.pixel_height
        ));
        for r in &a.resources {
            let sz = r.size.map(human_size).unwrap_or_else(|| "?".to_string());
            let la = r.locally_available.map(|b| format!("local={}", b)).unwrap_or_default();
            say(&format!("    res type={} {} {} {}", r.rtype, r.filename, sz, la));
        }
        let mut fields = Map::new();
        fields.insert("index".to_string(), json!(i as i64));
        fields.insert("file".to_string(), Value::String(name));
        fields.insert(
            "date".to_string(),
            Value::String(a.creation_dt().map(|d| iso_string(&d)).unwrap_or_default()),
        );
        fields.insert("size".to_string(), json!(orig.and_then(|r| r.size).unwrap_or(0)));
        fields.insert("hasAdjustments".to_string(), json!(a.has_adjustments));
        emit("pendingItem", fields);
    }
    say(&format!("\n合计 {} 个", pending.len()));
}

// ------------------------------------------------------------------- inspect --

pub fn cmd_inspect(_dir: &Path, names: &[String]) {
    authorize();
    let assets = fetch_videos(None);
    let matched: Vec<&BridgeAsset> = assets
        .iter()
        .filter(|a| a.resources.first().map(|r| names.contains(&r.filename)).unwrap_or(false))
        .collect();
    say(&format!("匹配到 {} 个\n", matched.len()));
    let mut summary = Map::new();
    summary.insert("matched".to_string(), json!(matched.len() as i64));
    emit("inspectSummary", summary);

    for a in matched {
        let first_name = a.resources.first().map(|r| r.filename.clone()).unwrap_or_else(|| "?".to_string());
        say(&format!("=== {} ===", first_name));
        say(&format!("  localIdentifier: {}", a.uuid));
        say(&format!("  mediaType: {}  mediaSubtypes: {}", a.media_type, a.media_subtypes));
        say(&format!("  creationDate: {}", a.creation_date.clone().unwrap_or_else(|| "nil".to_string())));
        say(&format!("  duration: {}  pixel: {}x{}", a.duration, a.pixel_width, a.pixel_height));
        say(&format!("  isFavorite: {}  isHidden: {}", a.favorite, a.hidden));
        say(&format!("  sourceType: {}  (1=用户库 2=云共享 3=iTunesSync)", a.source_type));
        say(&format!("  resources({}):", a.resources.len()));
        let mut fields = Map::new();
        fields.insert("file".to_string(), Value::String(first_name));
        fields.insert("uuid".to_string(), Value::String(a.uuid.clone()));
        fields.insert("date".to_string(), Value::String(a.creation_date.clone().unwrap_or_default()));
        fields.insert("duration".to_string(), json!(a.duration));
        fields.insert("pixelWidth".to_string(), json!(a.pixel_width));
        fields.insert("pixelHeight".to_string(), json!(a.pixel_height));
        fields.insert("resources".to_string(), json!(a.resources.len() as i64));
        emit("inspectItem", fields);
        for r in &a.resources {
            let size = r.size.map(human_size).unwrap_or_else(|| "nil".to_string());
            let la = r.locally_available.map(|b| b.to_string()).unwrap_or_else(|| "unknown".to_string());
            say(&format!("    type={} filename={} size={} locallyAvailable={}", r.rtype, r.filename, size, la));
        }
        say(&format!("  asset.hasAdjustments = {}", a.has_adjustments));
        say(&format!("  asset.isHidden = {}", a.hidden));
        say(&format!("  asset.isFavorite = {}", a.favorite));
        say(&format!("  asset.sourceType = {}", a.source_type));
        say_empty();
    }
}

// -------------------------------------------------------------------- verify --

pub fn cmd_verify(dir: &Path) {
    authorize();
    let entries = load_manifest(dir);
    let log = load_imported_log(dir);
    let mut by_uuid: HashMap<String, ImportedRecord> = HashMap::new();
    for rec in log {
        by_uuid.insert(rec.uuid.clone(), rec);
    }

    let mut checked = 0i64;
    let mut good = 0i64;
    let mut bad = 0i64;

    for e in &entries {
        let Some(rec) = by_uuid.get(&e.uuid) else { continue };
        let Some(creation) = parse_iso(&e.creation_date) else { continue };
        let assets = bridge::fetch(std::slice::from_ref(&rec.local_identifier)).unwrap_or_default();
        let asset = assets.into_iter().next();
        checked += 1;
        let shown = asset.as_ref().and_then(|a| a.creation_dt());
        let ok = shown.map(|s| (s - creation).num_milliseconds().abs() < 1000).unwrap_or(false);
        if ok {
            good += 1;
            let mut f = Map::new();
            f.insert("file".to_string(), Value::String(e.exported_file.clone()));
            f.insert("status".to_string(), Value::String("ok".to_string()));
            f.insert("expected".to_string(), Value::String(iso_string(&creation)));
            f.insert("shown".to_string(), Value::String(iso_string(&shown.unwrap())));
            emit("verifyItem", f);
        } else {
            bad += 1;
            let shown_text = shown.map(|d| format_ymd_hms(&d)).unwrap_or_else(|| "（已删除）".to_string());
            say(&format!("✗ {}: 清单 {} / 相册 {}", e.exported_file, format_ymd_hms(&creation), shown_text));
            let mut f = Map::new();
            f.insert("file".to_string(), Value::String(e.exported_file.clone()));
            f.insert("status".to_string(), Value::String("bad".to_string()));
            f.insert("expected".to_string(), Value::String(iso_string(&creation)));
            f.insert("shownText".to_string(), Value::String(shown_text));
            f.insert("missing".to_string(), Value::Bool(asset.is_none()));
            if let Some(s) = shown {
                f.insert("shown".to_string(), Value::String(iso_string(&s)));
            }
            emit("verifyItem", f);
        }
    }
    say(&format!("\n核对完成: {} 个中日期正确 {} 个，异常 {} 个", checked, good, bad));
    let mut f = Map::new();
    f.insert("checked".to_string(), json!(checked));
    f.insert("good".to_string(), json!(good));
    f.insert("bad".to_string(), json!(bad));
    emit("verifySummary", f);
}

// -------------------------------------------------------------------- delete --

pub fn cmd_delete(dir: &Path, confirm: bool) {
    authorize();
    let log = load_imported_log(dir);
    if log.is_empty() {
        say("imported.log.jsonl 为空，没有可删除的导入记录");
        let mut f = Map::new();
        f.insert("count".to_string(), json!(0));
        emit("deletePreview", f);
        return;
    }
    let ids: Vec<String> = log.iter().map(|r| r.local_identifier.clone()).collect();
    let assets = match bridge::fetch(&ids) {
        Ok(a) => a,
        Err(e) => fail(&format!("读取导入记录失败: {}", e.error)),
    };
    say(&format!("以下 {} 个视频是通过本工具导入的（删除后可在相册\"最近删除\"恢复）:", assets.len()));
    for a in &assets {
        let d = a.creation_dt().map(|d| format_ymd_hm(&d)).unwrap_or_else(|| "?".to_string());
        say(&format!("  {}  拍摄时间 {}", a.filename, d));
    }
    let mut preview = Map::new();
    preview.insert("count".to_string(), json!(assets.len() as i64));
    preview.insert("confirm".to_string(), json!(confirm));
    emit("deletePreview", preview);

    if !confirm {
        say("\n预览模式，未删除。确认执行请加 --confirm");
        return;
    }
    let ids: Vec<String> = assets.iter().map(|a| a.uuid.clone()).collect();
    match bridge::delete(&ids) {
        Ok(deleted) => {
            say(&format!("已删除 {} 个视频（可在\"最近删除\"中找回）", deleted));
            let mut f = Map::new();
            f.insert("deleted".to_string(), json!(deleted));
            emit("deleteSummary", f);
        }
        Err(e) => fail(&format!("删除失败: {}", e.error)),
    }
}

// ------------------------------------------------------------ verify-integrity --

/// Full sha256 check of disk files against manifest.jsonl (replaces the former
/// Python helper). Exit code 0 = all match.
pub fn cmd_integrity(dir: &Path) -> i32 {
    let manifest = dir.join("manifest.jsonl");
    if !manifest.exists() {
        eprintln!("找不到清单: {}", manifest.display());
        return 2;
    }
    let Ok(data) = fs::read_to_string(&manifest) else {
        eprintln!("找不到清单: {}", manifest.display());
        return 2;
    };
    let entries: Vec<ManifestEntry> = data.lines().filter(|l| !l.trim().is_empty()).filter_map(|l| serde_json::from_str::<ManifestEntry>(l).ok()).collect();
    let total = entries.len();
    let mut ok = 0i64;
    let mut bad = 0i64;
    let mut missing = 0i64;
    let mut read_bytes: i64 = 0;
    let total_bytes: i64 = entries.iter().map(|e| e.file_size.unwrap_or(0)).sum();
    let started = std::time::Instant::now();

    for (i, e) in entries.iter().enumerate() {
        let p = dir.join(&e.exported_file);
        if !p.exists() {
            missing += 1;
            println!("✗ 缺失 {}", e.exported_file);
            continue;
        }
        let actual = sha256_file(&p);
        read_bytes += e.file_size.unwrap_or(0);
        let expects = e.sha256.clone().unwrap_or_default();
        match actual {
            Some(a) if a == expects => ok += 1,
            Some(a) => {
                bad += 1;
                println!("✗ 校验不一致 {}", e.exported_file);
                println!("  清单 {}", expects);
                println!("  实际 {}", a);
            }
            None => {
                bad += 1;
                println!("✗ 读取失败 {}", e.exported_file);
            }
        }
        let n = i + 1;
        if n % 50 == 0 || n == total {
            let el = started.elapsed().as_secs_f64().max(0.001);
            let mbps = read_bytes as f64 / el / 1024.0 / 1024.0;
            let eta = (total_bytes - read_bytes) as f64 / (read_bytes as f64 / el).max(1.0);
            println!(
                "[{}/{}] 通过{} 失败{} 缺失{} | {:.1}GiB {:.0}MB/s 预计剩余{:.0}分钟",
                n, total, ok, bad, missing, read_bytes as f64 / 1024.0_f64.powi(3), mbps, eta / 60.0
            );
        }
    }
    println!(
        "\n=== 全量 sha256 校验完成: {} 通过 / {} 不一致 / {} 缺失（共 {}）===",
        ok, bad, missing, total
    );
    let failed = bad != 0 || missing != 0;
    println!("RESULT:{}", if failed { "FAIL" } else { "PASS" });
    if failed { 1 } else { 0 }
}
