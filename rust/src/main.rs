//! videovault — date-preserving export/import of videos from macOS Photos.
//! Rust CLI core; PhotoKit access goes through the Go bridge (videovault-server).

mod bridge;
mod commands;
mod models;
mod output;

use commands::export::{cmd_export, ExportOptions};
use commands::import::{cmd_import, ImportOptions};
use commands::purge::cmd_purge;
use commands::{cmd_delete, cmd_inspect, cmd_integrity, cmd_list, cmd_pending, cmd_verify};
use models::expand_path;
use output::{fail, say, set_command, set_json};
use std::collections::{HashMap, HashSet};
use std::io::Write;

const USAGE: &str = r#"VideoVault — 苹果相册视频灵活导出/导入（拍摄日期保持不乱）

用法:
  videovault <命令> <参数…> [--json]
      加 --json 时 stdout 只输出一行一个的 JSON 事件，人类可读文本转到 stderr
      （GUI 依赖这个开关；不加时输出与以前完全一致）

  videovault list [--album 相册名]
      概览相册中的视频数量、大小、年份分布

  videovault export <输出目录> [选项]
      导出视频到指定目录，并把拍摄日期写入文件属性 + manifest.jsonl 清单
      选项:
        --album 相册名        只导出指定相册
        --from YYYY-MM-DD     只导出该日期（含）之后
        --to YYYY-MM-DD       只导出该日期（含）之前
        --favorites           只导出收藏
        --limit N             只导出前 N 个
        --exclude-days N      排除最近 N 天内拍摄的视频（如 30 = 排除最近一个月）
        --version current     导出编辑后的当前版本（默认，未编辑则用原片）
        --version original    始终导出未编辑的原片
        --no-dedup            忽略已有清单记录，强制重新导出
      注: iCloud 上未下载的视频会自动联网下载

  videovault import <目录> [选项]
      按清单导入视频，日期/收藏/位置/相册精确还原（不依赖文件内嵌元数据）
      选项:
        --album 相册名        覆盖清单中的相册，导入到指定相册
        --dry-run             预览，不实际导入
        --limit N             只导入前 N 个
      注: 自动跳过 imported.log.jsonl 中已导入过的文件，可重复执行续传

  videovault purge <目录> [--confirm] [--limit N] [--include-shared]
      把清单里已导出的视频从相册删除（释放 iCloud 空间用）
      只按清单精确匹配，未导出的视频（如最近30天）不动
      **默认跳过 iCloud 共享图库中的视频**（家庭成员共用，不能删）
      加 --include-shared 才会连共享图库一起删
      默认仅预览，加 --confirm 执行；删除后可在相册"最近删除"中恢复

  videovault verify <目录>
      核对已导入视频在相册中的日期是否与清单一致

  videovault pending <目录> [--exclude-days N]
      列出还没导出的视频及其资源状态

  videovault inspect <目录> <文件名…>
      深度检查单个视频的资源构成（排查导出失败）

  videovault delete <目录> [--confirm]
      删除通过本工具 import 导入的视频（用于清理测试或重复导入）

  videovault verify-integrity <目录>
      按 manifest.jsonl 对磁盘文件做全量 sha256 校验（退出码 0 = 全部一致）

典型流程（释放 iCloud 空间）:
  1) videovault export ~/视频仓库 --exclude-days 30   # 全量导出（含 iCloud 下载）
  2) videovault purge ~/视频仓库                      # 预览删除范围
  3) videovault purge ~/视频仓库 --confirm            # 从相册删除已导出视频
  4) 在相册 App 清空"最近删除" → iCloud 空间即释放
  5) 以后随时: videovault import ~/视频仓库           # 日期、收藏、相册原样恢复
"#;

fn main() {
    let bool_flags: HashSet<&str> = [
        "--favorites", "--dry-run", "--confirm", "--no-dedup", "--help", "-h", "--include-shared", "--json",
    ]
    .into_iter()
    .collect();

    let argv: Vec<String> = std::env::args().skip(1).collect();
    let mut positional: Vec<String> = Vec::new();
    let mut flags: HashMap<String, String> = HashMap::new();
    let mut bools: HashSet<String> = HashSet::new();

    let mut i = 0;
    while i < argv.len() {
        let a = &argv[i];
        if bool_flags.contains(a.as_str()) {
            bools.insert(a.clone());
            i += 1;
        } else if a.starts_with("--") {
            if i + 1 < argv.len() && !argv[i + 1].starts_with("--") {
                flags.insert(a.clone(), argv[i + 1].clone());
                i += 2;
            } else {
                flags.insert(a.clone(), String::new());
                i += 1;
            }
        } else {
            positional.push(a.clone());
            i += 1;
        }
    }

    // --json must take effect before any output.
    set_json(bools.contains("--json"));

    if bools.contains("--help") || bools.contains("-h") || argv.is_empty() {
        say(USAGE);
        std::process::exit(0);
    }

    let Some(cmd) = positional.first().cloned() else {
        say(USAGE);
        std::process::exit(0);
    };
    set_command(&cmd);

    let code = match cmd.as_str() {
        "list" => {
            cmd_list(flags.get("--album").cloned());
            0
        }
        "export" => {
            if positional.len() < 2 {
                fail("用法: videovault export <输出目录> [--album 名称] …\n详见 --help");
            }
            let mut o = ExportOptions {
                out_dir: expand_path(&positional[1]),
                album: flags.get("--album").cloned(),
                from: None,
                to: None,
                favorites_only: false,
                limit: 0,
                exclude_days: 0,
                version: "current".to_string(),
                no_dedup: false,
            };
            if let Some(f) = flags.get("--from") {
                match models::parse_day(f, false) {
                    Some(d) => o.from = Some(d),
                    None => fail("--from 日期格式应为 YYYY-MM-DD"),
                }
            }
            if let Some(t) = flags.get("--to") {
                match models::parse_day(t, true) {
                    Some(d) => o.to = Some(d),
                    None => fail("--to 日期格式应为 YYYY-MM-DD"),
                }
            }
            if bools.contains("--favorites") {
                o.favorites_only = true;
            }
            if let Some(l) = flags.get("--limit").and_then(|s| s.parse::<i64>().ok()) {
                o.limit = l;
            }
            if let Some(d) = flags.get("--exclude-days").and_then(|s| s.parse::<i64>().ok()) {
                if d > 0 {
                    o.exclude_days = d;
                }
            }
            if let Some(v) = flags.get("--version") {
                if v != "current" && v != "original" {
                    fail("--version 只能是 current 或 original");
                }
                o.version = v.clone();
            }
            if bools.contains("--no-dedup") {
                o.no_dedup = true;
            }
            cmd_export(o);
            0
        }
        "import" => {
            if positional.len() < 2 {
                fail("用法: videovault import <目录> [--dry-run]\n详见 --help");
            }
            let o = ImportOptions {
                dir: expand_path(&positional[1]),
                album: flags.get("--album").cloned(),
                dry_run: bools.contains("--dry-run"),
                limit: flags.get("--limit").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0),
            };
            cmd_import(o);
            0
        }
        "verify" => {
            if positional.len() < 2 {
                fail("用法: videovault verify <目录>");
            }
            cmd_verify(&expand_path(&positional[1]));
            0
        }
        "delete" => {
            if positional.len() < 2 {
                fail("用法: videovault delete <目录> [--confirm]");
            }
            cmd_delete(&expand_path(&positional[1]), bools.contains("--confirm"));
            0
        }
        "purge" => {
            if positional.len() < 2 {
                fail("用法: videovault purge <目录> [--confirm] [--limit N] [--include-shared]");
            }
            let lim = flags.get("--limit").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0);
            cmd_purge(
                &expand_path(&positional[1]),
                bools.contains("--confirm"),
                lim,
                bools.contains("--include-shared"),
            );
            0
        }
        "inspect" => {
            if positional.len() < 3 {
                fail("用法: videovault inspect <目录> <文件名1> [文件名2 …]");
            }
            cmd_inspect(&expand_path(&positional[1]), &positional[2..]);
            0
        }
        "pending" => {
            if positional.len() < 2 {
                fail("用法: videovault pending <目录> [--exclude-days N]");
            }
            let ed = flags.get("--exclude-days").and_then(|s| s.parse::<i64>().ok()).unwrap_or(0);
            cmd_pending(&expand_path(&positional[1]), ed);
            0
        }
        "verify-integrity" | "integrity" => {
            if positional.len() < 2 {
                fail("用法: videovault verify-integrity <目录>");
            }
            cmd_integrity(&expand_path(&positional[1]))
        }
        _ => {
            say(USAGE);
            fail(&format!("未知命令: {}", cmd));
        }
    };
    let _ = std::io::stdout().flush();
    std::process::exit(code);
}
