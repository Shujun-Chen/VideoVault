//! Calls the Go PhotoKit bridge (videovault-server). The bridge is data access
//! only; every decision (filters, manifest, dates, hashing) is made here.

use crate::models::parse_iso;
use chrono::{DateTime, Utc};
use serde::Deserialize;
use serde_json::Value;
use std::path::PathBuf;
use std::process::Command;

pub const RESOURCE_VIDEO: i64 = 2;
pub const RESOURCE_FULLSIZE_VIDEO: i64 = 6;

#[derive(Deserialize, Clone, Debug)]
pub struct BridgeResource {
    #[serde(rename = "type")]
    pub rtype: i64,
    #[serde(default)]
    pub filename: String,
    #[serde(default)]
    pub size: Option<i64>,
    #[serde(rename = "locallyAvailable", default)]
    pub locally_available: Option<bool>,
}

#[derive(Deserialize, Clone, Debug)]
pub struct BridgeAsset {
    pub uuid: String,
    #[serde(default)]
    pub filename: String,
    #[serde(rename = "creationDate", default)]
    pub creation_date: Option<String>,
    #[serde(rename = "modificationDate", default)]
    pub modification_date: Option<String>,
    #[serde(default)]
    pub duration: f64,
    #[serde(default)]
    pub favorite: bool,
    #[serde(default)]
    pub latitude: Option<f64>,
    #[serde(default)]
    pub longitude: Option<f64>,
    #[serde(default)]
    pub altitude: Option<f64>,
    #[serde(rename = "hasAdjustments", default)]
    pub has_adjustments: bool,
    #[serde(rename = "pixelWidth", default)]
    pub pixel_width: i64,
    #[serde(rename = "pixelHeight", default)]
    pub pixel_height: i64,
    #[serde(rename = "mediaType", default)]
    pub media_type: i64,
    #[serde(rename = "mediaSubtypes", default)]
    pub media_subtypes: i64,
    #[serde(rename = "sourceType", default)]
    pub source_type: i64,
    #[serde(default)]
    pub hidden: bool,
    #[serde(rename = "sharedLibrary", default)]
    pub shared_library: bool,
    #[serde(default)]
    pub albums: Vec<String>,
    #[serde(default)]
    pub resources: Vec<BridgeResource>,
}

impl BridgeAsset {
    pub fn creation_dt(&self) -> Option<DateTime<Utc>> {
        self.creation_date.as_deref().and_then(parse_iso)
    }
    pub fn modification_dt(&self) -> Option<DateTime<Utc>> {
        self.modification_date.as_deref().and_then(parse_iso)
    }
    pub fn resource_of_type(&self, t: i64) -> Option<&BridgeResource> {
        self.resources.iter().find(|r| r.rtype == t)
    }
}

#[derive(Debug, Clone)]
pub struct BridgeFailure {
    pub error: String,
    pub photos_error: Option<i64>,
}

pub fn bridge_path() -> PathBuf {
    if let Ok(p) = std::env::var("VIDEOVAULT_BRIDGE") {
        if !p.trim().is_empty() {
            return PathBuf::from(p);
        }
    }
    if let Ok(exe) = std::env::current_exe() {
        if let Some(dir) = exe.parent() {
            let candidates = [
                dir.join("videovault-server"),
                dir.join("../videovault-server"),
                dir.join("../server/videovault-server"),
                dir.join("../build/videovault-server"),
                dir.join("../../build/videovault-server"),
            ];
            for c in candidates {
                if c.exists() {
                    return c;
                }
            }
        }
    }
    for c in ["build/videovault-server", "server/videovault-server", "videovault-server"] {
        if PathBuf::from(c).exists() {
            return PathBuf::from(c);
        }
    }
    PathBuf::from("videovault-server")
}

fn call_raw(args: &[String]) -> Result<Value, String> {
    let out = Command::new(bridge_path())
        .args(args)
        .output()
        .map_err(|e| format!("无法运行 PhotoKit 桥接: {}", e))?;
    let text = String::from_utf8_lossy(&out.stdout);
    serde_json::from_str::<Value>(text.trim()).map_err(|_| "PhotoKit 桥接输出无法解析".to_string())
}

fn failure_from(v: &Value) -> BridgeFailure {
    BridgeFailure {
        error: v.get("error").and_then(|x| x.as_str()).unwrap_or("PhotoKit 操作失败").to_string(),
        photos_error: v.get("photosError").and_then(|x| x.as_i64()),
    }
}

fn ensure_ok(v: &Value) -> Result<(), BridgeFailure> {
    let ok = v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false);
    if ok { Ok(()) } else { Err(failure_from(v)) }
}

/// Authorization status text, e.g. "已授权(authorized)".
pub fn auth_status() -> String {
    match call_raw(&["auth-status".to_string()]) {
        Ok(v) => v.get("status").and_then(|x| x.as_str()).unwrap_or("未知").to_string(),
        Err(_) => "未知(unknown)".to_string(),
    }
}

/// Blocks until the user answers the Photos permission prompt.
pub fn auth_request() -> String {
    match call_raw(&["auth-request".to_string()]) {
        Ok(v) => v.get("status").and_then(|x| x.as_str()).unwrap_or("未知").to_string(),
        Err(_) => "未知(unknown)".to_string(),
    }
}

pub struct AssetsOutcome {
    pub albums: Vec<String>,
    pub assets: Vec<BridgeAsset>,
    pub error: Option<String>,
    pub album_not_found: bool,
}

/// Fetch all video assets (optionally restricted to one album) with resources
/// and album membership.
pub fn assets(album: Option<&str>) -> Result<AssetsOutcome, String> {
    let mut args = vec!["assets".to_string()];
    if let Some(a) = album {
        args.push("--album".to_string());
        args.push(a.to_string());
    }
    let v = call_raw(&args)?;
    let albums: Vec<String> = v
        .get("albums")
        .and_then(|x| x.as_array())
        .map(|a| a.iter().filter_map(|x| x.as_str().map(|s| s.to_string())).collect())
        .unwrap_or_default();
    let ok = v.get("ok").and_then(|x| x.as_bool()).unwrap_or(false);
    if !ok {
        let err = v.get("error").and_then(|x| x.as_str()).unwrap_or("获取相册视频失败").to_string();
        return Ok(AssetsOutcome { albums, assets: Vec::new(), album_not_found: err == "album_not_found", error: Some(err) });
    }
    let assets: Vec<BridgeAsset> = v
        .get("assets")
        .cloned()
        .map(serde_json::from_value)
        .transpose()
        .map_err(|e| format!("桥接返回的资产数据格式错误: {}", e))?
        .unwrap_or_default();
    Ok(AssetsOutcome { albums, assets, error: None, album_not_found: false })
}

/// Look up specific assets by localIdentifier.
pub fn fetch(uuids: &[String]) -> Result<Vec<BridgeAsset>, BridgeFailure> {
    let json = serde_json::to_string(uuids).unwrap_or_else(|_| "[]".to_string());
    let v = call_raw(&["fetch".to_string(), json]).map_err(|e| BridgeFailure { error: e, photos_error: None })?;
    ensure_ok(&v)?;
    let assets: Vec<BridgeAsset> = v
        .get("assets")
        .cloned()
        .map(serde_json::from_value)
        .transpose()
        .map_err(|e| BridgeFailure { error: format!("桥接返回的资产数据格式错误: {}", e), photos_error: None })?
        .unwrap_or_default();
    Ok(assets)
}

/// Write one resource (by PhotoKit resource type) to out_path (iCloud download allowed).
pub fn export_resource(uuid: &str, resource_type: i64, out_path: &str) -> Result<(), BridgeFailure> {
    let v = call_raw(&[
        "export-resource".to_string(),
        uuid.to_string(),
        resource_type.to_string(),
        out_path.to_string(),
    ])
    .map_err(|e| BridgeFailure { error: e, photos_error: None })?;
    ensure_ok(&v)
}

pub struct ImportOutcome {
    pub local_identifier: String,
    pub shown_creation_date: Option<String>,
}

/// Create a Photos asset from a file according to spec.json.
pub fn import_spec(spec_path: &str) -> Result<ImportOutcome, BridgeFailure> {
    let v = call_raw(&["import-spec".to_string(), spec_path.to_string()]).map_err(|e| BridgeFailure { error: e, photos_error: None })?;
    ensure_ok(&v)?;
    Ok(ImportOutcome {
        local_identifier: v.get("localIdentifier").and_then(|x| x.as_str()).unwrap_or("").to_string(),
        shown_creation_date: v.get("shownCreationDate").and_then(|x| x.as_str()).map(|s| s.to_string()),
    })
}

/// Delete assets by localIdentifier; returns how many were deleted.
pub fn delete(uuids: &[String]) -> Result<i64, BridgeFailure> {
    let json = serde_json::to_string(uuids).unwrap_or_else(|_| "[]".to_string());
    let v = call_raw(&["delete".to_string(), json]).map_err(|e| BridgeFailure { error: e, photos_error: None })?;
    ensure_ok(&v)?;
    Ok(v.get("deleted").and_then(|x| x.as_i64()).unwrap_or(0))
}
