//! export: copy videos from Photos to a directory, write date stamps onto the
//! files and append manifest.jsonl records. Resumable through the manifest.

use crate::bridge::{self, BridgeAsset, BridgeFailure};
use crate::commands::{authorize, fetch_videos, put_photos_error};
use crate::models::*;
use crate::output::{emit, fail, say, say_partial};
use chrono::{DateTime, Utc};
use serde_json::{json, Map, Value};
use std::collections::HashSet;
use std::fs::{self, File, OpenOptions};
use std::io::Write;
use std::path::PathBuf;
use std::time::{Duration, Instant};

pub struct ExportOptions {
    pub out_dir: PathBuf,
    pub album: Option<String>,
    pub from: Option<DateTime<Utc>>,
    pub to: Option<DateTime<Utc>>,
    pub favorites_only: bool,
    pub limit: i64,
    pub exclude_days: i64,
    pub version: String,
    pub no_dedup: bool,
}

fn no_resource() -> BridgeFailure {
    BridgeFailure { error: "找不到视频资源".to_string(), photos_error: None }
}

pub fn cmd_export(o: ExportOptions) {
    authorize();

    if let Err(e) = fs::create_dir_all(&o.out_dir) {
        fail(&format!("无法创建输出目录: {}", e));
    }

    let manifest_path = o.out_dir.join("manifest.jsonl");
    let mut done_uuids: HashSet<String> = HashSet::new();
    if !o.no_dedup {
        if let Ok(data) = fs::read_to_string(&manifest_path) {
            for line in data.lines() {
                if let Ok(e) = serde_json::from_str::<ManifestEntry>(line) {
                    done_uuids.insert(e.uuid);
                }
            }
        }
    }

    let assets = fetch_videos(o.album.as_deref());

    let recent_cutoff: Option<DateTime<Utc>> = if o.exclude_days > 0 {
        Some(Utc::now() - chrono::Duration::days(o.exclude_days))
    } else {
        None
    };
    let mut excluded_recent = 0i64;
    let mut targets: Vec<&BridgeAsset> = Vec::new();
    for a in &assets {
        let d = a.creation_dt();
        if let (Some(f), Some(dt)) = (o.from, d) {
            if dt < f { continue; }
        }
        if let (Some(t), Some(dt)) = (o.to, d) {
            if dt > t { continue; }
        }
        if o.favorites_only && !a.favorite { continue; }
        if let (Some(cutoff), Some(dt)) = (recent_cutoff, d) {
            if dt >= cutoff {
                excluded_recent += 1;
                continue;
            }
        }
        targets.push(a);
    }
    let pending: Vec<&BridgeAsset> = targets.iter().filter(|a| !done_uuids.contains(&a.uuid)).copied().collect();
    let skipped = (targets.len() - pending.len()) as i64;

    if o.exclude_days > 0 {
        if let Some(c) = recent_cutoff {
            say(&format!("已排除最近 {} 天（{} 起）拍摄的 {} 个视频", o.exclude_days, format_ymd(&c), excluded_recent));
        }
    }
    say(&format!(
        "共 {} 个视频匹配条件，已导出 {} 个（断点续传跳过），本次待导出 {} 个",
        targets.len(),
        skipped,
        pending.len()
    ));
    let mut plan = Map::new();
    plan.insert("targets".to_string(), json!(targets.len() as i64));
    plan.insert("skipped".to_string(), json!(skipped));
    plan.insert("pending".to_string(), json!(pending.len() as i64));
    plan.insert("excludedRecent".to_string(), json!(excluded_recent));
    plan.insert("excludeDays".to_string(), json!(o.exclude_days));
    plan.insert("manifest".to_string(), Value::String(manifest_path.display().to_string()));
    plan.insert("outDir".to_string(), Value::String(o.out_dir.display().to_string()));
    plan.insert("batchSize".to_string(), json!(150));
    emit("exportPlan", plan);

    if pending.is_empty() {
        say(&format!("清单位置: {}", manifest_path.display()));
        let mut f = Map::new();
        f.insert("ok".to_string(), json!(0));
        f.insert("failed".to_string(), json!(0));
        f.insert("bytes".to_string(), json!(0));
        f.insert("seconds".to_string(), json!(0));
        f.insert("pendingAtStart".to_string(), json!(0));
        f.insert("restart".to_string(), json!(false));
        f.insert("complete".to_string(), json!(true));
        emit("exportSummary", f);
        return;
    }

    let mut mf: File = match OpenOptions::new().create(true).append(true).open(&manifest_path) {
        Ok(f) => f,
        Err(e) => fail(&format!("无法写入清单文件 {}: {}", manifest_path.display(), e)),
    };

    let mut ok_count: i64 = 0;
    let mut fail_count: i64 = 0;
    let mut total_bytes: i64 = 0;
    let mut session_exported: i64 = 0;
    let session_batch: i64 = 150;
    let started = Instant::now();

    for (idx, asset) in pending.iter().enumerate() {
        if o.limit > 0 && ok_count >= o.limit {
            break;
        }
        let date_str = asset.creation_dt().map(|d| format_ymd_hms(&d)).unwrap_or_else(|| "?".to_string());
        let name = asset.resources.first().map(|r| r.filename.clone()).unwrap_or_else(|| "?".to_string());
        say_partial(&format!("[{}/{}] {}  {}  …", idx + 1, pending.len(), name, date_str));

        match export_one(asset, &o, &mut mf) {
            Ok(entry) => {
                ok_count += 1;
                session_exported += 1;
                let size = entry.file_size.unwrap_or(0);
                total_bytes += size;
                say(&format!(" 完成（{}）", human_size(size)));
                let mut f = Map::new();
                f.insert("index".to_string(), json!((idx + 1) as i64));
                f.insert("total".to_string(), json!(pending.len() as i64));
                f.insert("file".to_string(), Value::String(name));
                f.insert("date".to_string(), Value::String(entry.creation_date.clone()));
                f.insert("status".to_string(), Value::String("ok".to_string()));
                f.insert("size".to_string(), json!(size));
                f.insert("version".to_string(), Value::String(entry.version.clone()));
                f.insert("exportedFile".to_string(), Value::String(entry.exported_file.clone()));
                emit("item", f);
            }
            Err(e) => {
                fail_count += 1;
                say(&format!(" 失败: {}", e.error));
                let mut f = Map::new();
                f.insert("index".to_string(), json!((idx + 1) as i64));
                f.insert("total".to_string(), json!(pending.len() as i64));
                f.insert("file".to_string(), Value::String(name));
                f.insert("status".to_string(), Value::String("fail".to_string()));
                f.insert("error".to_string(), Value::String(e.error.clone()));
                put_photos_error(&mut f, &e);
                emit("item", f);
            }
        }

        std::thread::sleep(Duration::from_secs(1)); // let the Photos daemon settle
        if session_exported >= session_batch {
            say(&format!(
                "\n本批 {} 个完成，进程自动重启以释放内存（调度器会立即续传）",
                session_exported
            ));
            let mut f = Map::new();
            f.insert("exported".to_string(), json!(session_exported));
            f.insert("batchSize".to_string(), json!(session_batch));
            f.insert("total".to_string(), json!(pending.len() as i64));
            emit("batchDone", f);
            break;
        }
    }

    let elapsed = started.elapsed().as_secs() as i64;
    say(&format!(
        "\n导出完成: 成功 {} 个，失败 {} 个，共 {}，耗时 {} 秒",
        ok_count,
        fail_count,
        human_size(total_bytes),
        elapsed
    ));
    say(&format!("清单位置: {}", manifest_path.display()));
    if fail_count > 0 {
        eprintln!("有失败项，可重新运行同一命令自动续传");
    }
    let restart = session_exported >= session_batch;
    let mut f = Map::new();
    f.insert("ok".to_string(), json!(ok_count));
    f.insert("failed".to_string(), json!(fail_count));
    f.insert("bytes".to_string(), json!(total_bytes));
    f.insert("seconds".to_string(), json!(elapsed));
    f.insert("pendingAtStart".to_string(), json!(pending.len() as i64));
    f.insert("restart".to_string(), json!(restart));
    f.insert("complete".to_string(), json!(ok_count + fail_count >= pending.len() as i64 || restart));
    emit("exportSummary", f);
}

fn export_one(asset: &BridgeAsset, o: &ExportOptions, mf: &mut File) -> Result<ManifestEntry, BridgeFailure> {
    let original = asset.resource_of_type(bridge::RESOURCE_VIDEO);
    let edited = asset.resource_of_type(bridge::RESOURCE_FULLSIZE_VIDEO);
    if original.is_none() && edited.is_none() {
        return Err(no_resource());
    }
    // Candidate resources and version tag, in priority order.
    let mut candidates: Vec<(i64, &'static str)> = Vec::new();
    if o.version == "original" {
        if let Some(r) = original { candidates.push((r.rtype, "original")); }
        if let Some(r) = edited { candidates.push((r.rtype, "edited")); }
    } else {
        if let Some(r) = edited { candidates.push((r.rtype, "edited")); }
        if let Some(r) = original { candidates.push((r.rtype, "original")); }
    }

    let mut last_error: Option<BridgeFailure> = None;
    for (rtype, ver) in &candidates {
        match write_one(asset, *rtype, ver, o, mf) {
            Ok(entry) => return Ok(entry),
            Err(e) => {
                last_error = Some(e);
                if candidates.len() > 1 {
                    say_partial(&format!("\n  {} 版本导出失败，尝试回退…", ver));
                }
            }
        }
    }
    Err(last_error.unwrap_or_else(no_resource))
}

fn write_one(asset: &BridgeAsset, rtype: i64, version: &str, o: &ExportOptions, mf: &mut File) -> Result<ManifestEntry, BridgeFailure> {
    let chosen = asset.resource_of_type(rtype).ok_or_else(no_resource)?;
    let raw_name = if chosen.filename.is_empty() { "video.mov".to_string() } else { chosen.filename.clone() };
    let base_name = sanitize_filename(&raw_name);

    // Prefer the original filename; on conflict add the uuid prefix, then a counter.
    let mut out_url = o.out_dir.join(&base_name);
    if out_url.exists() {
        let uid: String = asset.uuid.chars().take(8).collect();
        out_url = o.out_dir.join(format!("{}-{}", uid, base_name));
        let mut n = 2;
        while out_url.exists() {
            out_url = o.out_dir.join(format!("{}-{}-{}", uid, n, base_name));
            n += 1;
        }
    }
    let out_path_str = out_url.to_string_lossy().to_string();

    // Write the file (iCloud on-demand download; retry twice with backoff).
    let mut last_error: Option<BridgeFailure> = None;
    for attempt in 0..3 {
        match bridge::export_resource(&asset.uuid, rtype, &out_path_str) {
            Ok(()) => {
                last_error = None;
                break;
            }
            Err(e) => {
                last_error = Some(e);
                if attempt < 2 {
                    let _ = fs::remove_file(&out_url);
                    let wait = if attempt == 0 { 2 } else { 5 };
                    std::thread::sleep(Duration::from_secs(wait));
                    say_partial(&format!("\n  下载失败，重试 {}/2 …", attempt + 1));
                }
            }
        }
    }
    if let Some(e) = last_error {
        let _ = fs::remove_file(&out_url);
        return Err(e);
    }

    // Stamp the capture date onto the file as a fallback copy of the manifest.
    let creation = asset.creation_dt().unwrap_or_else(Utc::now);
    let _ = set_file_dates(&out_url, &creation, asset.modification_dt().as_ref());

    let size = file_size(&out_url);
    let exported_file = out_url
        .file_name()
        .map(|n| n.to_string_lossy().to_string())
        .unwrap_or_else(|| base_name.clone());

    let mut entry = ManifestEntry {
        uuid: asset.uuid.clone(),
        filename: if chosen.filename.is_empty() { base_name.clone() } else { chosen.filename.clone() },
        exported_file,
        creation_date: iso_string(&creation),
        modification_date: asset.modification_dt().map(|d| iso_string(&d)),
        duration: asset.duration,
        favorite: asset.favorite,
        latitude: None,
        longitude: None,
        altitude: None,
        version: version.to_string(),
        file_size: size,
        sha256: sha256_file(&out_url),
        albums: asset.albums.clone(),
    };
    if asset.latitude.is_some() && asset.longitude.is_some() {
        entry.latitude = asset.latitude;
        entry.longitude = asset.longitude;
        entry.altitude = asset.altitude;
    }

    if let Ok(line) = serde_json::to_string(&entry) {
        if mf.write_all(line.as_bytes()).is_ok() && mf.write_all(b"\n").is_ok() {
            let _ = mf.sync_all();
        }
    }
    Ok(entry)
}
