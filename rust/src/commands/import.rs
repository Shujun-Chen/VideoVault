//! import: recreate assets in Photos through the Go bridge with the exact
//! creationDate, favorite flag, location and album membership from the manifest.
//! Resumable through imported.log.jsonl.

use crate::bridge;
use crate::commands::{append_record, authorize, load_imported_log, load_manifest, put_photos_error};
use crate::models::*;
use crate::output::{emit, say};
use chrono::Utc;
use serde_json::{json, Map, Value};
use std::collections::HashSet;
use std::fs;
use std::path::PathBuf;
use std::time::{Duration, Instant};

pub struct ImportOptions {
    pub dir: PathBuf,
    pub album: Option<String>,
    pub dry_run: bool,
    pub limit: i64,
}

fn is_video_file(path: &std::path::Path) -> bool {
    let ext = path.extension().map(|e| e.to_string_lossy().to_lowercase()).unwrap_or_default();
    matches!(
        ext.as_str(),
        "mov" | "mp4" | "m4v" | "avi" | "mkv" | "3gp" | "mts" | "m2ts" | "webm" | "mpg" | "mpeg"
    )
}

pub fn cmd_import(o: ImportOptions) {
    authorize();
    let entries = load_manifest(&o.dir);
    let already = load_imported_log(&o.dir);
    let imported: HashSet<String> = already.iter().map(|r| r.uuid.clone()).collect();

    let pending: Vec<&ManifestEntry> = entries.iter().filter(|e| !imported.contains(&e.uuid)).collect();
    say(&format!(
        "清单共 {} 个视频，已导入 {} 个，本次待导入 {} 个",
        entries.len(),
        entries.len() - pending.len(),
        pending.len()
    ));
    let mut plan = Map::new();
    plan.insert("total".to_string(), json!(entries.len() as i64));
    plan.insert("already".to_string(), json!((entries.len() - pending.len()) as i64));
    plan.insert("pending".to_string(), json!(pending.len() as i64));
    plan.insert("dryRun".to_string(), json!(o.dry_run));
    plan.insert("dir".to_string(), Value::String(o.dir.display().to_string()));
    plan.insert("manifest".to_string(), Value::String(o.dir.join("manifest.jsonl").display().to_string()));
    emit("importPlan", plan);

    if pending.is_empty() {
        say("全部已导入，无需操作");
        let mut f = Map::new();
        f.insert("ok".to_string(), json!(0));
        f.insert("mismatch".to_string(), json!(0));
        f.insert("failed".to_string(), json!(0));
        f.insert("seconds".to_string(), json!(0));
        f.insert("pendingAtStart".to_string(), json!(0));
        f.insert("complete".to_string(), json!(true));
        emit("importSummary", f);
        return;
    }

    if o.dry_run {
        say("\n预览（未实际导入）:");
        for e in &pending {
            let albums: Vec<String> = match &o.album {
                Some(a) => vec![a.clone()],
                None => e.albums.clone(),
            };
            say(&format!(
                "  {}  拍摄时间 {}  {}",
                e.exported_file,
                e.creation_date,
                if albums.is_empty() { String::new() } else { format!("→ 相册: {}", albums.join("、")) }
            ));
            let mut f = Map::new();
            f.insert("file".to_string(), Value::String(e.exported_file.clone()));
            f.insert("date".to_string(), Value::String(e.creation_date.clone()));
            f.insert("albums".to_string(), Value::Array(albums.iter().map(|a| Value::String(a.clone())).collect()));
            f.insert("size".to_string(), json!(e.file_size.unwrap_or(0)));
            emit("importPreviewItem", f);
        }
        say("\n去掉 --dry-run 后执行导入");
        return;
    }

    let started = Instant::now();
    let mut ok: i64 = 0;
    let mut failed: i64 = 0;
    let mut mismatch: i64 = 0;

    for (idx, e) in pending.iter().enumerate() {
        if o.limit > 0 && ok >= o.limit {
            break;
        }
        let file_path = o.dir.join(&e.exported_file);
        if !file_path.exists() {
            say(&format!("[{}/{}] {}  文件缺失，跳过", idx + 1, pending.len(), e.exported_file));
            let mut f = Map::new();
            f.insert("index".to_string(), json!((idx + 1) as i64));
            f.insert("total".to_string(), json!(pending.len() as i64));
            f.insert("file".to_string(), Value::String(e.exported_file.clone()));
            f.insert("status".to_string(), Value::String("fail".to_string()));
            f.insert("error".to_string(), Value::String("文件缺失（导出文件不在目录中）".to_string()));
            emit("item", f);
            failed += 1;
            continue;
        }
        let Some(creation) = parse_iso(&e.creation_date) else {
            say(&format!("[{}/{}] {}  清单日期无法解析，跳过", idx + 1, pending.len(), e.exported_file));
            let mut f = Map::new();
            f.insert("index".to_string(), json!((idx + 1) as i64));
            f.insert("total".to_string(), json!(pending.len() as i64));
            f.insert("file".to_string(), Value::String(e.exported_file.clone()));
            f.insert("status".to_string(), Value::String("fail".to_string()));
            f.insert("error".to_string(), Value::String("清单日期无法解析".to_string()));
            emit("item", f);
            failed += 1;
            continue;
        };

        let albums: Vec<String> = match &o.album {
            Some(a) => vec![a.clone()],
            None => e.albums.clone(),
        };
        let spec = json!({
            "path": file_path.to_string_lossy(),
            "filename": e.filename,
            "creationDate": e.creation_date,
            "favorite": e.favorite,
            "latitude": e.latitude,
            "longitude": e.longitude,
            "altitude": e.altitude,
            "albums": albums,
            "isVideo": is_video_file(&file_path),
        });
        let spec_path = std::env::temp_dir().join(format!("videovault-import-{}-{}.json", std::process::id(), idx));
        if fs::write(&spec_path, spec.to_string()).is_err() {
            say(&format!("[{}/{}] {}  失败: 无法写入临时参数文件", idx + 1, pending.len(), e.exported_file));
            failed += 1;
            continue;
        }
        let outcome = bridge::import_spec(spec_path.to_string_lossy().as_ref());
        let _ = fs::remove_file(&spec_path);

        match outcome {
            Err(err) => {
                say(&format!("[{}/{}] {}  失败: {}", idx + 1, pending.len(), e.exported_file, err.error));
                let mut f = Map::new();
                f.insert("index".to_string(), json!((idx + 1) as i64));
                f.insert("total".to_string(), json!(pending.len() as i64));
                f.insert("file".to_string(), Value::String(e.exported_file.clone()));
                f.insert("status".to_string(), Value::String("fail".to_string()));
                f.insert("error".to_string(), Value::String(err.error.clone()));
                put_photos_error(&mut f, &err);
                emit("item", f);
                failed += 1;
            }
            Ok(out) => {
                // Verify the date shown in Photos right after import.
                let mut shown_dt = None;
                if !out.local_identifier.is_empty() {
                    let fetched = bridge::fetch(std::slice::from_ref(&out.local_identifier)).unwrap_or_default();
                    if let Some(a) = fetched.first() {
                        shown_dt = a.creation_dt();
                    }
                    append_record(
                        &o.dir,
                        &ImportedRecord {
                            uuid: e.uuid.clone(),
                            local_identifier: out.local_identifier.clone(),
                            imported_at: iso_string(&Utc::now()),
                            filename: e.exported_file.clone(),
                        },
                    );
                }
                let date_ok = shown_dt.map(|s| (s - creation).num_milliseconds().abs() < 1000).unwrap_or(false);
                let expected = iso_string(&creation);
                if date_ok {
                    ok += 1;
                    say(&format!(
                        "[{}/{}] {}  ✓ 日期已恢复: {}",
                        idx + 1,
                        pending.len(),
                        e.exported_file,
                        format_ymd_hms(&creation)
                    ));
                    let mut f = Map::new();
                    f.insert("index".to_string(), json!((idx + 1) as i64));
                    f.insert("total".to_string(), json!(pending.len() as i64));
                    f.insert("file".to_string(), Value::String(e.exported_file.clone()));
                    f.insert("status".to_string(), Value::String("ok".to_string()));
                    f.insert("date".to_string(), Value::String(expected.clone()));
                    f.insert("shown".to_string(), Value::String(expected));
                    emit("item", f);
                } else {
                    mismatch += 1;
                    let shown_text = shown_dt.map(|d| format_ymd_hms(&d)).unwrap_or_else(|| "?".to_string());
                    say(&format!(
                        "[{}/{}] {}  ⚠ 日期不一致（期望 {}，实际 {}）",
                        idx + 1,
                        pending.len(),
                        e.exported_file,
                        format_ymd_hms(&creation),
                        shown_text
                    ));
                    let mut f = Map::new();
                    f.insert("index".to_string(), json!((idx + 1) as i64));
                    f.insert("total".to_string(), json!(pending.len() as i64));
                    f.insert("file".to_string(), Value::String(e.exported_file.clone()));
                    f.insert("status".to_string(), Value::String("mismatch".to_string()));
                    f.insert("date".to_string(), Value::String(expected));
                    f.insert("shown".to_string(), Value::String(shown_text));
                    emit("item", f);
                }
            }
        }
        std::thread::sleep(Duration::from_secs(1));
    }

    let elapsed = started.elapsed().as_secs() as i64;
    say(&format!(
        "\n导入完成: 成功 {} 个，日期异常 {} 个，失败 {} 个，耗时 {} 秒",
        ok, mismatch, failed, elapsed
    ));
    if ok > 0 {
        say(&format!("已写入 {}", o.dir.join("imported.log.jsonl").display()));
        say(&format!(
            "确认无误后，可用 `videovault delete {} --confirm` 删除这些导入的测试/重复项，或自行在相册中删除",
            o.dir.display()
        ));
    }
    let mut f = Map::new();
    f.insert("ok".to_string(), json!(ok));
    f.insert("mismatch".to_string(), json!(mismatch));
    f.insert("failed".to_string(), json!(failed));
    f.insert("seconds".to_string(), json!(elapsed));
    f.insert("pendingAtStart".to_string(), json!(pending.len() as i64));
    f.insert("complete".to_string(), json!(ok + mismatch + failed >= pending.len() as i64));
    emit("importSummary", f);
}
