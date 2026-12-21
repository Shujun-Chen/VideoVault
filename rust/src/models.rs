//! Manifest / import-log records, date helpers and file utilities.

use chrono::{DateTime, Datelike, Duration, Local, NaiveDate, SecondsFormat, TimeZone, Timelike, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use std::ffi::CString;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::os::raw::{c_char, c_void};
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

/// One line of manifest.jsonl.
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ManifestEntry {
    pub uuid: String,
    pub filename: String,
    #[serde(rename = "exportedFile")]
    pub exported_file: String,
    #[serde(rename = "creationDate")]
    pub creation_date: String,
    #[serde(rename = "modificationDate", default, skip_serializing_if = "Option::is_none")]
    pub modification_date: Option<String>,
    pub duration: f64,
    pub favorite: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latitude: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub longitude: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub altitude: Option<f64>,
    pub version: String,
    #[serde(rename = "fileSize", default, skip_serializing_if = "Option::is_none")]
    pub file_size: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    pub albums: Vec<String>,
}

/// One line of imported.log.jsonl.
#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct ImportedRecord {
    pub uuid: String,
    #[serde(rename = "localIdentifier")]
    pub local_identifier: String,
    #[serde(rename = "importedAt")]
    pub imported_at: String,
    pub filename: String,
}

pub fn iso_string(d: &DateTime<Utc>) -> String {
    d.to_rfc3339_opts(SecondsFormat::Secs, true)
}

pub fn parse_iso(s: &str) -> Option<DateTime<Utc>> {
    DateTime::parse_from_rfc3339(s).ok().map(|d| d.with_timezone(&Utc))
}

pub fn to_local(d: &DateTime<Utc>) -> DateTime<Local> {
    d.with_timezone(&Local)
}

/// Parse YYYY-MM-DD in local time; is_end gives 23:59:59 of that day, computed
/// as (next day start - 1s) so DST transitions never land on 23:59:58.
pub fn parse_day(s: &str, is_end: bool) -> Option<DateTime<Utc>> {
    let date = NaiveDate::parse_from_str(s, "%Y-%m-%d").ok()?;
    let start_local = Local.from_local_datetime(&date.and_hms_opt(0, 0, 0)?).earliest()?;
    if !is_end {
        return Some(start_local.with_timezone(&Utc));
    }
    let next = date.succ_opt()?;
    let next_start = Local.from_local_datetime(&next.and_hms_opt(0, 0, 0)?).earliest()?;
    Some((next_start - Duration::seconds(1)).with_timezone(&Utc))
}

pub fn now_utc() -> DateTime<Utc> {
    Utc::now()
}

pub fn format_ymd_hm(d: &DateTime<Utc>) -> String {
    let l = to_local(d);
    format!("{:04}-{:02}-{:02} {:02}:{:02}", l.year(), l.month(), l.day(), l.hour(), l.minute())
}

pub fn format_ymd_hms(d: &DateTime<Utc>) -> String {
    let l = to_local(d);
    format!("{:04}-{:02}-{:02} {:02}:{:02}:{:02}", l.year(), l.month(), l.day(), l.hour(), l.minute(), l.second())
}

pub fn format_ymd(d: &DateTime<Utc>) -> String {
    let l = to_local(d);
    format!("{:04}-{:02}-{:02}", l.year(), l.month(), l.day())
}

pub fn human_size(bytes: i64) -> String {
    let kb = bytes as f64 / 1024.0;
    if kb < 1024.0 {
        return format!("{:.1} KB", kb);
    }
    let mb = kb / 1024.0;
    if mb < 1024.0 {
        return format!("{:.1} MB", mb);
    }
    format!("{:.2} GB", mb / 1024.0)
}

pub fn sanitize_filename(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .map(|c| if "/:\\?%*|\"<>".contains(c) { '_' } else { c })
        .collect();
    if cleaned.is_empty() { "video.mov".to_string() } else { cleaned }
}

pub fn expand_path(p: &str) -> PathBuf {
    if let Some(rest) = p.strip_prefix("~") {
        if let Ok(home) = std::env::var("HOME") {
            return PathBuf::from(format!("{}{}", home, rest));
        }
    }
    PathBuf::from(p)
}

pub fn file_exists(p: &Path) -> bool {
    p.exists()
}

pub fn sha256_file(path: &Path) -> Option<String> {
    let mut f = File::open(path).ok()?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = f.read(&mut buf).ok()?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let digest = hasher.finalize();
    Some(digest.iter().map(|b| format!("{:02x}", b)).collect())
}

#[repr(C)]
struct AttrList {
    bitmapcount: u16,
    reserved: u16,
    commonattr: u32,
    volattr: u32,
    dirattr: u32,
    fileattr: u32,
    forkattr: u32,
}

#[repr(C)]
struct Timespec {
    tv_sec: i64,
    tv_nsec: i64,
}

extern "C" {
    fn setattrlist(path: *const c_char, attrlist: *const AttrList, attrbulk: *const c_void, attrsize: usize, options: u32) -> i32;
}

const ATTR_CMN_CRTIME: u32 = 0x0000_0200;
const ATTR_CMN_MODTIME: u32 = 0x0000_0400;

/// Write the capture date onto the file's creation and modification times as a
/// second copy of the manifest (macOS setattrlist for birth time).
pub fn set_file_dates(path: &Path, creation: &DateTime<Utc>, modified: Option<&DateTime<Utc>>) -> bool {
    let mod_time = modified.unwrap_or(creation);
    let times = [
        Timespec { tv_sec: creation.timestamp(), tv_nsec: 0 },
        Timespec { tv_sec: mod_time.timestamp(), tv_nsec: 0 },
    ];
    let list = AttrList {
        bitmapcount: 5,
        reserved: 0,
        commonattr: ATTR_CMN_CRTIME | ATTR_CMN_MODTIME,
        volattr: 0,
        dirattr: 0,
        fileattr: 0,
        forkattr: 0,
    };
    let Ok(cpath) = CString::new(path.to_string_lossy().as_bytes()) else { return false };
    let rc = unsafe {
        setattrlist(
            cpath.as_ptr(),
            &list as *const AttrList,
            times.as_ptr() as *const c_void,
            std::mem::size_of::<[Timespec; 2]>(),
            0,
        )
    };
    rc == 0
}

pub fn file_size(path: &Path) -> Option<i64> {
    fs::metadata(path).ok().map(|m| m.len() as i64)
}

/// Append one line (JSON + newline) to a ledger file and fsync it.
pub fn append_line_durable(path: &Path, line: &str) -> std::io::Result<()> {
    let mut f = OpenOptions::new().create(true).append(true).open(path)?;
    f.write_all(line.as_bytes())?;
    f.write_all(b"\n")?;
    f.sync_all()?;
    Ok(())
}

pub fn unix_now() -> i64 {
    SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_secs() as i64).unwrap_or(0)
}
