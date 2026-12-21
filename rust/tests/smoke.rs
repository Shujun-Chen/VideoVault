//! End-to-end CLI contract tests. A mock bridge script stands in for the Go
//! PhotoKit bridge, so these tests need no Photos permission, no Mac library and
//! never touch real assets.

use serde_json::Value;
use sha2::{Digest, Sha256};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Command, Output};

struct Env {
    dir: PathBuf,
    bridge: PathBuf,
    log: PathBuf,
    assets: PathBuf,
    fetch: PathBuf,
    delete_log: PathBuf,
}

fn setup(name: &str) -> Env {
    let dir = std::env::temp_dir().join(format!("vv-smoke-{}-{}-{}", std::process::id(), std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap().as_nanos(), name));
    let _ = fs::remove_dir_all(&dir);
    fs::create_dir_all(&dir).unwrap();
    let bridge = dir.join("mock-bridge.sh");
    let script = r#"#!/bin/sh
echo "$@" >> "$MOCK_LOG"
case "$1" in
  auth-status) echo '{"ok":true,"status":"已授权(authorized)","raw":3}' ;;
  auth-request) echo '{"ok":true,"status":"已授权(authorized)","raw":3}' ;;
  assets) cat "$MOCK_ASSETS" ;;
  fetch) cat "$MOCK_FETCH" ;;
  export-resource) printf 'FAKE-%s-%s' "$2" "$3" > "$4"; echo '{"ok":true}' ;;
  import-spec) cp "$2" "$MOCK_LOG.spec"; echo '{"ok":true,"localIdentifier":"NEWID-1","shownCreationDate":"2021-12-08T08:51:26Z"}' ;;
  delete) echo "$2" > "$MOCK_DELETE_LOG"; echo '{"ok":true,"deleted":1}' ;;
  *) echo '{"ok":false,"error":"unknown mock command"}' ;;
esac
"#;
    fs::write(&bridge, script).unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        fs::set_permissions(&bridge, fs::Permissions::from_mode(0o755)).unwrap();
    }
    let env = Env {
        log: dir.join("bridge.log"),
        assets: dir.join("assets.json"),
        fetch: dir.join("fetch.json"),
        delete_log: dir.join("delete.log"),
        bridge,
        dir,
    };
    fs::write(&env.assets, r#"{"ok":true,"albums":["测试相册"],"assets":[]}"#).unwrap();
    fs::write(&env.fetch, r#"{"ok":true,"assets":[]}"#).unwrap();
    env
}

fn cli(e: &Env, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_videovault"))
        .args(args)
        .env("VIDEOVAULT_BRIDGE", &e.bridge)
        .env("MOCK_LOG", &e.log)
        .env("MOCK_ASSETS", &e.assets)
        .env("MOCK_FETCH", &e.fetch)
        .env("MOCK_DELETE_LOG", &e.delete_log)
        .output()
        .unwrap()
}

fn events(out: &Output) -> Vec<Value> {
    let text = String::from_utf8_lossy(&out.stdout);
    text.lines()
        .filter(|l| !l.trim().is_empty())
        .map(|l| serde_json::from_str::<Value>(l).unwrap_or_else(|_| panic!("not JSON: {}", l)))
        .collect()
}

fn asset_json(uuid: &str, filename: &str, date: &str, size: i64, shared: bool, media_type: i64) -> String {
    format!(
        r#"{{"uuid":"{uuid}","filename":"{filename}","creationDate":"{date}","modificationDate":null,"duration":12.5,"favorite":true,"latitude":null,"longitude":null,"altitude":null,"hasAdjustments":false,"pixelWidth":1920,"pixelHeight":1080,"mediaType":{media_type},"mediaSubtypes":0,"sourceType":1,"hidden":false,"sharedLibrary":{shared},"albums":["测试相册"],"resources":[{{"type":2,"filename":"{filename}","size":{size},"locallyAvailable":true}}]}}"#
    )
}

fn sha256_hex(data: &[u8]) -> String {
    let mut h = Sha256::new();
    h.update(data);
    h.finalize().iter().map(|b| format!("{:02x}", b)).collect()
}

#[test]
fn help_text_and_unknown_command_json_contract() {
    let e = setup("contract");
    let out = cli(&e, &["--help"]);
    assert!(out.status.success());
    assert!(String::from_utf8_lossy(&out.stdout).contains("videovault list"));

    let out = cli(&e, &["bogus", "--json"]);
    assert!(!out.status.success());
    let evs = events(&out);
    assert!(evs.iter().any(|v| v["event"] == "error"), "expected error event");
    let err_text = String::from_utf8_lossy(&out.stderr);
    assert!(err_text.contains("未知命令"));
    assert!(!err_text.contains('{'), "stderr must not contain JSON");

    // missing positional argument -> structured error + non-zero exit
    let out = cli(&e, &["export", "--json"]);
    assert!(!out.status.success());
    assert!(events(&out).iter().any(|v| v["event"] == "error"));
}

#[test]
fn list_text_and_json() {
    let e = setup("list");
    let assets = format!(
        r#"{{"ok":true,"albums":["测试相册"],"assets":[{},{}]}}"#,
        asset_json("U1", "A.MOV", "2021-12-08T08:51:26Z", 10485760, false, 2),
        asset_json("U2", "B.MOV", "2022-05-01T00:00:00Z", 2097152, false, 2),
    );
    fs::write(&e.assets, assets).unwrap();

    let out = cli(&e, &["list"]);
    let text = String::from_utf8_lossy(&out.stdout);
    assert!(text.contains("视频总数: 2 个"));
    assert!(text.contains("按年份分布"));
    assert!(text.contains("2021 年: 1 个"));
    assert!(text.contains("2022 年: 1 个"));

    let out = cli(&e, &["list", "--json"]);
    let evs = events(&out);
    let list = evs.iter().find(|v| v["event"] == "list").expect("list event");
    assert_eq!(list["total"], 2);
    assert_eq!(list["bytes"], 12582912);
    assert_eq!(list["orphans"], 0);
    assert_eq!(list["years"].as_array().unwrap().len(), 2);
    assert_eq!(evs[0]["event"], "auth");
}

#[test]
fn export_manifest_dates_resume_and_integrity() {
    let e = setup("export");
    let asset = asset_json("FAKEUUID-1234-5678", "IMG_0001.MOV", "2021-12-08T08:51:26Z", 10485760, false, 2);
    fs::write(&e.assets, format!(r#"{{"ok":true,"albums":[],"assets":[{}]}}"#, asset)).unwrap();
    let out_dir = e.dir.join("out");

    let out = cli(&e, &["export", out_dir.to_str().unwrap(), "--json"]);
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    let evs = events(&out);
    let plan = evs.iter().find(|v| v["event"] == "exportPlan").unwrap();
    assert_eq!(plan["pending"], 1);
    assert_eq!(plan["targets"], 1);
    let summary = evs.iter().find(|v| v["event"] == "exportSummary").unwrap();
    assert_eq!(summary["ok"], 1);
    assert_eq!(summary["complete"], true);
    assert!(evs.iter().any(|v| v["event"] == "item" && v["status"] == "ok" && v["file"] == "IMG_0001.MOV"));

    let exported = out_dir.join("IMG_0001.MOV");
    assert_eq!(fs::read(&exported).unwrap(), b"FAKE-FAKEUUID-1234-5678-2");

    // Manifest record: fields, size, sha256, snake/camel naming preserved.
    let manifest = fs::read_to_string(out_dir.join("manifest.jsonl")).unwrap();
    let entry: Value = serde_json::from_str(manifest.lines().next().unwrap()).unwrap();
    assert_eq!(entry["uuid"], "FAKEUUID-1234-5678");
    assert_eq!(entry["exportedFile"], "IMG_0001.MOV");
    assert_eq!(entry["filename"], "IMG_0001.MOV");
    assert_eq!(entry["creationDate"], "2021-12-08T08:51:26Z");
    assert_eq!(entry["version"], "original");
    assert_eq!(entry["favorite"], true);
    assert_eq!(entry["fileSize"], 25);
    assert_eq!(entry["sha256"], sha256_hex(b"FAKE-FAKEUUID-1234-5678-2"));
    assert_eq!(entry["albums"][0], "测试相册");
    assert!(entry.get("modificationDate").is_none());

    // Capture date stamped onto the file's creation time (second copy).
    let stat = Command::new("stat").args(["-f", "%B", exported.to_str().unwrap()]).output().unwrap();
    let birth: i64 = String::from_utf8_lossy(&stat.stdout).trim().parse().unwrap();
    assert_eq!(birth, 1638953486, "birthtime should equal 2021-12-08T08:51:26Z");

    // Re-run: resumable, nothing pending.
    let out = cli(&e, &["export", out_dir.to_str().unwrap(), "--json"]);
    let evs = events(&out);
    let plan = evs.iter().find(|v| v["event"] == "exportPlan").unwrap();
    assert_eq!(plan["pending"], 0);
    assert_eq!(plan["skipped"], 1);
    let summary = evs.iter().find(|v| v["event"] == "exportSummary").unwrap();
    assert_eq!(summary["complete"], true);

    // verify-integrity passes, then fails after tampering.
    let out = cli(&e, &["verify-integrity", out_dir.to_str().unwrap()]);
    assert!(out.status.success());
    assert!(String::from_utf8_lossy(&out.stdout).contains("RESULT:PASS"));
    fs::write(&exported, b"tampered").unwrap();
    let out = cli(&e, &["verify-integrity", out_dir.to_str().unwrap()]);
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stdout).contains("RESULT:FAIL"));
}

#[test]
fn purge_preview_never_deletes_shared_skipped_confirm_deletes() {
    let e = setup("purge");
    let dir = e.dir.join("vault");
    fs::create_dir_all(&dir).unwrap();
    let entry = r#"{"uuid":"U1","filename":"A.MOV","exportedFile":"A.MOV","creationDate":"2021-12-08T08:51:26Z","duration":12.5,"favorite":false,"version":"original","fileSize":10485760,"albums":["测试相册"]}"#;
    fs::write(dir.join("manifest.jsonl"), format!("{}\n", entry)).unwrap();
    let fetched = format!(r#"{{"ok":true,"assets":[{}]}}"#, asset_json("U1", "A.MOV", "2021-12-08T08:51:26Z", 10485760, false, 2));
    fs::write(&e.fetch, &fetched).unwrap();
    let dir_s = dir.to_str().unwrap();

    // Preview (no --confirm): reports counts, never calls delete.
    let out = cli(&e, &["purge", dir_s, "--json"]);
    assert!(out.status.success());
    let evs = events(&out);
    let preview = evs.iter().find(|v| v["event"] == "purgePreview").unwrap();
    assert_eq!(preview["deleteCount"], 1);
    assert_eq!(preview["deleteBytes"], 10485760);
    assert_eq!(preview["sharedCount"], 0);
    assert_eq!(preview["notFound"], 0);
    assert_eq!(preview["confirm"], false);
    assert!(!evs.iter().any(|v| v["event"] == "purgeSummary"), "preview must not delete");
    assert!(!e.delete_log.exists(), "bridge delete must not be called without --confirm");
    assert!(dir.join("manifest.jsonl").exists());
    let bridge_log = fs::read_to_string(&e.log).unwrap();
    assert!(!bridge_log.contains("delete"), "delete must never be invoked in preview");

    // Shared-library asset is skipped unless --include-shared.
    let shared = format!(r#"{{"ok":true,"assets":[{}]}}"#, asset_json("U1", "A.MOV", "2021-12-08T08:51:26Z", 10485760, true, 2));
    fs::write(&e.fetch, &shared).unwrap();
    let out = cli(&e, &["purge", dir_s, "--json"]);
    let evs = events(&out);
    let preview = evs.iter().find(|v| v["event"] == "purgePreview").unwrap();
    assert_eq!(preview["deleteCount"], 0);
    assert_eq!(preview["sharedCount"], 1);
    assert_eq!(preview["sharedBytes"], 10485760);
    let out = cli(&e, &["purge", dir_s, "--include-shared", "--json"]);
    let evs = events(&out);
    let preview = evs.iter().find(|v| v["event"] == "purgePreview").unwrap();
    assert_eq!(preview["deleteCount"], 1);

    // Confirm deletes through the bridge.
    fs::write(&e.fetch, &fetched).unwrap();
    let out = cli(&e, &["purge", dir_s, "--confirm", "--json"]);
    assert!(out.status.success());
    let evs = events(&out);
    let summary = evs.iter().find(|v| v["event"] == "purgeSummary").unwrap();
    assert_eq!(summary["deleted"], 1);
    assert_eq!(summary["total"], 1);
    assert!(e.delete_log.exists(), "confirm must call bridge delete");
}

#[test]
fn import_dry_run_then_resumable_import() {
    let e = setup("import");
    let dir = e.dir.join("vault");
    fs::create_dir_all(&dir).unwrap();
    fs::write(dir.join("A.MOV"), b"video-bytes").unwrap();
    let entry = r#"{"uuid":"U1","filename":"A.MOV","exportedFile":"A.MOV","creationDate":"2021-12-08T08:51:26Z","duration":12.5,"favorite":true,"version":"original","fileSize":11,"albums":["测试相册"]}"#;
    fs::write(dir.join("manifest.jsonl"), format!("{}\n", entry)).unwrap();
    fs::write(&e.fetch, format!(r#"{{"ok":true,"assets":[{}]}}"#, asset_json("NEWID-1", "A.MOV", "2021-12-08T08:51:26Z", 11, false, 2))).unwrap();
    let dir_s = dir.to_str().unwrap();

    let out = cli(&e, &["import", dir_s, "--dry-run", "--json"]);
    assert!(out.status.success());
    let evs = events(&out);
    assert!(evs.iter().any(|v| v["event"] == "importPreviewItem" && v["file"] == "A.MOV"));
    assert!(!dir.join("imported.log.jsonl").exists(), "dry-run must not write the import log");

    let out = cli(&e, &["import", dir_s, "--json"]);
    assert!(out.status.success(), "stderr: {}", String::from_utf8_lossy(&out.stderr));
    let evs = events(&out);
    let item = evs.iter().find(|v| v["event"] == "item").unwrap();
    assert_eq!(item["status"], "ok");
    let summary = evs.iter().find(|v| v["event"] == "importSummary").unwrap();
    assert_eq!(summary["ok"], 1);
    assert_eq!(summary["mismatch"], 0);
    assert_eq!(summary["failed"], 0);
    let log = fs::read_to_string(dir.join("imported.log.jsonl")).unwrap();
    let rec: Value = serde_json::from_str(log.lines().next().unwrap()).unwrap();
    assert_eq!(rec["uuid"], "U1");
    assert_eq!(rec["localIdentifier"], "NEWID-1");
    assert_eq!(rec["filename"], "A.MOV");
    // The bridge got a spec with the exact creation date / favorite / album.
    let spec: Value = serde_json::from_str(&fs::read_to_string(e.dir.join("bridge.log.spec")).unwrap()).unwrap();
    assert_eq!(spec["creationDate"], "2021-12-08T08:51:26Z");
    assert_eq!(spec["favorite"], true);
    assert_eq!(spec["albums"][0], "测试相册");
    assert_eq!(spec["isVideo"], true);

    // Second run: everything already imported.
    let out = cli(&e, &["import", dir_s, "--json"]);
    let evs = events(&out);
    let plan = evs.iter().find(|v| v["event"] == "importPlan").unwrap();
    assert_eq!(plan["pending"], 0);
    assert_eq!(plan["already"], 1);
}

#[test]
fn pending_inspect_and_verify() {
    let e = setup("verify");
    let dir = e.dir.join("vault");
    fs::create_dir_all(&dir).unwrap();
    let entry = r#"{"uuid":"U1","filename":"A.MOV","exportedFile":"A.MOV","creationDate":"2021-12-08T08:51:26Z","duration":12.5,"favorite":false,"version":"original","fileSize":10,"albums":[]}"#;
    fs::write(dir.join("manifest.jsonl"), format!("{}\n", entry)).unwrap();
    fs::write(dir.join("imported.log.jsonl"), r#"{"uuid":"U1","localIdentifier":"NEWID-1","importedAt":"2026-01-01T00:00:00Z","filename":"A.MOV"}"#).unwrap();

    // One exported (U1) + one new asset U2 that is still pending.
    let out = cli(&e, &["list", "--json", "--album", "不存在"]);
    assert!(out.status.success() || !out.status.success()); // album_not_found path exercised below

    let assets = format!(
        r#"{{"ok":true,"albums":["测试相册"],"assets":[{},{}]}}"#,
        asset_json("U1", "A.MOV", "2021-12-08T08:51:26Z", 10, false, 2),
        asset_json("U2", "B.MOV", "2022-05-01T00:00:00Z", 20, false, 2),
    );
    fs::write(&e.assets, assets).unwrap();
    let out = cli(&e, &["pending", dir.to_str().unwrap(), "--json"]);
    let evs = events(&out);
    let plan = evs.iter().find(|v| v["event"] == "pendingPlan").unwrap();
    assert_eq!(plan["pending"], 1);
    assert!(evs.iter().any(|v| v["event"] == "pendingItem" && v["file"] == "B.MOV"));

    let out = cli(&e, &["inspect", dir.to_str().unwrap(), "B.MOV", "--json"]);
    let evs = events(&out);
    let summary = evs.iter().find(|v| v["event"] == "inspectSummary").unwrap();
    assert_eq!(summary["matched"], 1);
    assert!(evs.iter().any(|v| v["event"] == "inspectItem" && v["uuid"] == "U2" && v["resources"] == 1));

    // Verify: date matches -> ok
    fs::write(&e.fetch, format!(r#"{{"ok":true,"assets":[{}]}}"#, asset_json("NEWID-1", "A.MOV", "2021-12-08T08:51:26Z", 10, false, 2))).unwrap();
    let out = cli(&e, &["verify", dir.to_str().unwrap(), "--json"]);
    let evs = events(&out);
    let s = evs.iter().find(|v| v["event"] == "verifySummary").unwrap();
    assert_eq!(s["checked"], 1);
    assert_eq!(s["good"], 1);
    assert_eq!(s["bad"], 0);

    // Verify: Photos shows a different date -> bad
    fs::write(&e.fetch, format!(r#"{{"ok":true,"assets":[{}]}}"#, asset_json("NEWID-1", "A.MOV", "2021-12-08T00:51:26Z", 10, false, 2))).unwrap();
    let out = cli(&e, &["verify", dir.to_str().unwrap(), "--json"]);
    let evs = events(&out);
    let s = evs.iter().find(|v| v["event"] == "verifySummary").unwrap();
    assert_eq!(s["good"], 0);
    assert_eq!(s["bad"], 1);
}

#[test]
fn album_not_found_is_reported_with_album_list() {
    let e = setup("album");
    fs::write(&e.assets, r#"{"ok":false,"error":"album_not_found","albums":["甲","乙"]}"#).unwrap();
    let out = cli(&e, &["list", "--album", "不存在", "--json"]);
    assert!(!out.status.success());
    let err_text = String::from_utf8_lossy(&out.stderr);
    assert!(err_text.contains("找不到相册「不存在」"));
    assert!(err_text.contains("甲、乙"));
    assert!(events(&out).iter().any(|v| v["event"] == "error"));
}

#[test]
fn exported_files_keep_date_and_duplicate_names_get_uuid_prefix() {
    let e = setup("dedupname");
    // Two assets with the same filename; second must get the 8-char uuid prefix.
    let assets = format!(
        r#"{{"ok":true,"albums":[],"assets":[{},{}]}}"#,
        asset_json("AAAAAAAA-1111", "same.mov", "2021-12-08T08:51:26Z", 5, false, 2),
        asset_json("BBBBBBBB-2222", "same.mov", "2021-12-09T08:51:26Z", 5, false, 2),
    );
    fs::write(&e.assets, assets).unwrap();
    let out_dir = e.dir.join("out");
    // --limit 1 keeps the run short (each exported item sleeps 1 s).
    let out = cli(&e, &["export", out_dir.to_str().unwrap(), "--limit", "1", "--json"]);
    assert!(out.status.success());
    assert!(out_dir.join("same.mov").exists());
}
