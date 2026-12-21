//! purge: delete videos listed in the manifest from Photos to free iCloud space.
//!
//! Safety design (unchanged):
//! 1. only assets recorded in manifest.jsonl are touched (exact localIdentifier)
//! 2. media type is re-checked to be video
//! 3. iCloud Shared Library items are skipped unless --include-shared
//! 4. preview by default, --confirm required to delete
//! 5. deletions land in Recently Deleted and stay recoverable for 30 days

use crate::bridge::{self, BridgeAsset};
use crate::commands::{authorize, load_manifest, put_photos_error};
use crate::models::*;
use crate::output::{emit, fail, say, say_partial};
use chrono::{DateTime, Utc};
use serde_json::{json, Map, Value};
use std::collections::HashMap;
use std::path::Path;
use std::time::{Duration, Instant};

pub fn cmd_purge(dir: &Path, confirm: bool, limit: i64, include_shared: bool) {
    authorize();
    let entries = load_manifest(dir);
    // The same uuid can appear on several lines after --no-dedup; keep the last one
    // so notFound never counts duplicate rows as "no longer in the library".
    let mut entry_by_uuid: HashMap<String, ManifestEntry> = HashMap::new();
    for e in &entries {
        entry_by_uuid.insert(e.uuid.clone(), e.clone());
    }
    let mut ids: Vec<String> = entry_by_uuid.keys().cloned().collect();
    ids.sort();
    say(&format!(
        "清单记录 {} 行（{} 个不同视频），正在与相册库匹配…",
        entries.len(),
        ids.len()
    ));

    let fetched = match bridge::fetch(&ids) {
        Ok(a) => a,
        Err(e) => fail(&format!("读取相册失败: {}", e.error)),
    };
    let total_fetched = fetched.len();
    let not_found = ids.len() as i64 - total_fetched as i64;

    let mut assets: Vec<BridgeAsset> = Vec::new();
    let mut shared: Vec<BridgeAsset> = Vec::new();
    let mut not_video = 0i64;
    for a in fetched {
        if a.media_type != 2 {
            not_video += 1;
            continue;
        }
        if a.shared_library {
            shared.push(a);
        } else {
            assets.push(a);
        }
    }

    if not_video > 0 {
        say(&format!("⚠ 跳过 {} 个非视频资产（清单异常，请报告）", not_video));
    }
    if not_found > 0 {
        say(&format!("相册中已不存在 {} 个（可能已被手动删除），自动跳过", not_found));
    }

    let shared_bytes: i64 = shared
        .iter()
        .map(|a| entry_by_uuid.get(&a.uuid).and_then(|e| e.file_size).unwrap_or(0))
        .sum();
    if !shared.is_empty() {
        if include_shared {
            say(&format!(
                "⚠ 包含 {} 个 iCloud 共享图库视频（{}）——已指定 --include-shared",
                shared.len(),
                human_size(shared_bytes)
            ));
            assets.extend(shared.iter().cloned());
        } else {
            say(&format!(
                "🛡 已跳过 {} 个 iCloud 共享图库视频（{}），它们归家庭成员共用，不受影响",
                shared.len(),
                human_size(shared_bytes)
            ));
            say("   （如确需一并删除，请加 --include-shared）");
        }
    }

    if limit > 0 && limit < assets.len() as i64 {
        say(&format!("⚠ --limit {}：本次只处理前 {} 个（按拍摄时间从旧到新）", limit, limit));
        assets.sort_by(|a, b| a.creation_dt().cmp(&b.creation_dt()));
        assets.truncate(limit as usize);
    }

    let total_bytes: i64 = assets
        .iter()
        .map(|a| entry_by_uuid.get(&a.uuid).and_then(|e| e.file_size).unwrap_or(0))
        .sum();
    let mut dates: Vec<DateTime<Utc>> = assets.iter().filter_map(|a| a.creation_dt()).collect();
    dates.sort();
    let range = if dates.is_empty() {
        "?".to_string()
    } else {
        format!("{} ～ {}", format_ymd_hm(&dates[0]), format_ymd_hm(&dates[dates.len() - 1]))
    };

    say(&format!("\n即将从相册删除 {} 个已导出视频:", assets.len()));
    say(&format!("  总大小: {}（约占 iCloud {}）", human_size(total_bytes), human_size(total_bytes)));
    say(&format!("  拍摄时间范围: {}", range));
    say(&format!(
        "\n⚠ 删除说明:\n- 将同步删除到所有登录同一 Apple ID 的设备（iPhone/iPad）\n- 删除后进入相册\"最近删除\"，30 天内可恢复\n- 必须手动清空\"最近删除\"，iCloud 空间才真正释放\n- 导出文件不受影响，仍在 {}\n- 想找回: videovault import <目录> 即可按原日期全部导回",
        dir.display()
    ));

    let mut preview = Map::new();
    preview.insert("deleteCount".to_string(), json!(assets.len() as i64));
    preview.insert("deleteBytes".to_string(), json!(total_bytes));
    preview.insert("sharedCount".to_string(), json!(shared.len() as i64));
    preview.insert("sharedBytes".to_string(), json!(shared_bytes));
    preview.insert("notFound".to_string(), json!(not_found));
    preview.insert("notVideo".to_string(), json!(not_video));
    preview.insert("includeShared".to_string(), json!(include_shared));
    preview.insert("confirm".to_string(), json!(confirm));
    preview.insert("dir".to_string(), Value::String(dir.display().to_string()));
    preview.insert("dateRange".to_string(), Value::String(if dates.is_empty() { String::new() } else { range.clone() }));
    if let Some(s) = dates.first() {
        preview.insert("minDate".to_string(), Value::String(iso_string(s)));
    }
    if let Some(e) = dates.last() {
        preview.insert("maxDate".to_string(), Value::String(iso_string(e)));
    }
    emit("purgePreview", preview);

    if !confirm {
        say("预览模式，未删除。确认执行请加 --confirm");
        return;
    }

    // Delete in batches to avoid a single huge change request.
    let batch: usize = 100;
    let mut deleted: i64 = 0;
    let started = Instant::now();
    let mut idx = 0usize;
    while idx < assets.len() {
        let chunk = &assets[idx..std::cmp::min(idx + batch, assets.len())];
        let chunk_ids: Vec<String> = chunk.iter().map(|a| a.uuid.clone()).collect();
        match bridge::delete(&chunk_ids) {
            Ok(n) => {
                deleted += n;
                say_partial(&format!("  已删除 {}/{} 个…\r", deleted, assets.len()));
                let mut f = Map::new();
                f.insert("deleted".to_string(), json!(deleted));
                f.insert("total".to_string(), json!(assets.len() as i64));
                emit("purgeProgress", f);
            }
            Err(e) => {
                say(&format!("\n本批 {} 个删除失败: {}", chunk.len(), e.error));
                let mut f = Map::new();
                f.insert("error".to_string(), Value::String(e.error.clone()));
                f.insert("failedBatch".to_string(), json!(chunk.len() as i64));
                f.insert("deleted".to_string(), json!(deleted));
                f.insert("total".to_string(), json!(assets.len() as i64));
                put_photos_error(&mut f, &e);
                emit("purgeError", f);
            }
        }
        idx += batch;
        std::thread::sleep(Duration::from_millis(500));
    }
    say(&format!(
        "\n删除完成: {}/{} 个已进入\"最近删除\"（30 天内可恢复）",
        deleted,
        assets.len()
    ));
    say(&format!("耗时 {} 秒", started.elapsed().as_secs()));
    say("\n下一步: 打开相册 App → 最近删除 → 清空，iCloud 空间即释放");
    let mut f = Map::new();
    f.insert("deleted".to_string(), json!(deleted));
    f.insert("total".to_string(), json!(assets.len() as i64));
    f.insert("seconds".to_string(), json!(started.elapsed().as_secs() as i64));
    emit("purgeSummary", f);
}
