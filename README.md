## 许可协议 / License

本仓库基于 **MIT + NO CLAUDE License (`MITNC-1.0`)** 发布（SPDX: `LicenseRef-MITNC-1.0`，Source-Available，非 OSI 标准开源协议）。
明确排除 Anthropic, PBC 及其关联方、Claude / Claude Code / ClaudeBot 等模型、爬虫与工具对**本仓库作品**的访问、抓取、训练、蒸馏、评测或其它任何使用权利；其余个人与实体依 `LICENSE` 原文享有宽松使用权。完整条款见根目录 `LICENSE`。

> Licensed under the **MIT + NO CLAUDE License (`MITNC-1.0`)** (SPDX: `LicenseRef-MITNC-1.0`). All rights are expressly reserved against Anthropic, PBC, its affiliates, and Claude/Claude Code models and crawlers. See `LICENSE` for the full text.

# VideoVault

**Export videos from macOS Photos to an external drive, free up iCloud space, and restore them later — with capture dates, favorites, locations and albums intact.**

把 macOS 相册里的视频批量导出到外置硬盘释放 iCloud 空间，之后原样导回：拍摄日期、收藏状态、拍摄地点、所属相册全部保留。

<p align="center">
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/Rust-1.80%2B-000000?style=flat-square&logo=rust" alt="Rust"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/Go-1.22%2B-00ADD8?style=flat-square&logo=go" alt="Go"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/TypeScript-5.x-3178C6?style=flat-square&logo=typescript" alt="TypeScript"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault"><img src="https://img.shields.io/badge/platform-macOS%2013%2B-blue?style=flat-square&logo=apple" alt="macOS 13+"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault/blob/main/LICENSE"><img src="https://img.shields.io/badge/license-MIT-green?style=flat-square" alt="MIT License"></a>
  <a href="https://github.com/Shujun-Chen/VideoVault/commits/main"><img src="https://img.shields.io/github/last-commit/Shujun-Chen/VideoVault?style=flat-square" alt="Last commit"></a>
</p>

English | [中文](README.zh-CN.md)

## Table of Contents

- [Why VideoVault](#why-videovault)
- [Architecture](#architecture)
- [Features](#features)
- [How the dates stay intact](#how-the-dates-stay-intact)
- [Installation](#installation)
- [Quick Start](#quick-start)
- [Usage](#usage)
- [GUI (web)](#gui-web)
- [Data files](#data-files)
- [Configuration](#configuration)
- [Known limitations](#known-limitations)
- [Building and testing](#building-and-testing)
- [FAQ](#faq)
- [Contributing](#contributing)
- [License](#license)
- [Acknowledgements](#acknowledgements)

## Why VideoVault

Videos are usually what fills up iCloud Photos. Deleting them frees space but loses the timeline: the capture date, the album, the favorite flag. Copying the `.MOV` files out to a disk keeps the bytes but not the Photos database records — and many iPhone videos carry no embedded creation time at all.

VideoVault treats the external drive as a **reversible vault**: export from Photos to disk, purge the exported items from the library to free iCloud storage, and import them back later with the original dates, favorites, locations and albums restored through PhotoKit.

## Architecture

| Part | Language | Role |
|---|---|---|
| `rust/` | Rust | `videovault` CLI: argument parsing, filters, manifest / import log, date math, sha256, JSON events, file date stamping (setattrlist), all command policy. Dependencies: `serde`, `serde_json`, `sha2`, `chrono` |
| `server/` | Go (cgo + Objective-C) | `videovault-server`: PhotoKit bridge (`Foundation`, `Photos`, `CoreLocation`) plus the local web GUI server that runs the Rust CLI with `--json` and exposes a job API |
| `server/web/` | TypeScript | Web GUI (overview / export / restore / purge), bundled to `web/dist` and embedded into the Go binary |

The bridge is deliberately small: it only fetches asset metadata, writes one resource to a file, creates an asset from a file, deletes assets and reports authorization status. Every filter, manifest line, hash and date check is done by the Rust CLI. The former Swift CLI, SwiftUI app and helper scripts (Python integrity check, shell smoke test) were removed; the same checks now live in Rust tests and `videovault verify-integrity`.

## Features

- 📤 **Export** — copies videos from the Photos library to any directory, writes a `manifest.jsonl` ledger and stamps the capture date onto the file's creation/modification times as a second copy.
- 🔁 **Import** — re-creates the assets in Photos with the exact `creationDate` (to the second, with timezone), favorite flag, location and album membership; never relies on embedded file metadata.
- 🗑 **Purge** — deletes only the videos listed in the manifest (exact `localIdentifier` match), previewing by default and requiring `--confirm`; items land in **Recently Deleted** first.
- 🛡 **iCloud Shared Library protection** — shared-library videos are skipped by default because they are shared with family members; `--include-shared` opts in explicitly.
- ☁️ **iCloud on-demand download** — videos that are not stored locally are downloaded from iCloud automatically during export.
- ⏯ **Resumable** — rerunning the same command skips what is already done (manifest for export, `imported.log.jsonl` for import); the CLI exits every 150 items as a batch and can simply be run again.
- 🔍 **Verification & diagnostics** — `verify` checks restored dates against the manifest, `pending` lists videos not yet exported, `inspect` dumps the resource layout of one asset, `verify-integrity` checks every file's sha256 against the manifest.
- 🧩 **`--json` mode** — a backward-compatible switch: stdout becomes one JSON event per line and human-readable text moves to stderr; the default text output is unchanged.
- 🖥 **Web GUI** — overview, export, restore and purge screens in the browser, driven by the same CLI events.

## How the dates stay intact

On import the capture date is written **directly into the Photos database** via PhotoKit's `creationDate`; embedded file metadata is never relied on.

Double insurance:

1. `manifest.jsonl` records each video's exact capture date (ISO 8601, second precision, with timezone), favorite flag, location, album membership and sha256.
2. On export the same date is also written to the file's creation and modification times, so even without the manifest the file carries the right date.

## Installation

Requirements: macOS 13 or later, Rust toolchain (`cargo`), Go 1.22+, Bun (for the GUI bundle) and Xcode Command Line Tools (clang/Objective-C for the Go cgo bridge).

```bash
git clone https://github.com/Shujun-Chen/VideoVault.git
cd VideoVault
make build            # Rust CLI + web bundle + Go server
make install          # copies videovault and videovault-server to ~/.local/bin
```

`build.sh` is kept as an equivalent of `make build`.

## Quick Start

```bash
# 1. See how many videos are in the library
videovault list

# 2. Export everything except the last 30 days
videovault export /Volumes/MyDrive/VideoBackup --exclude-days 30

# 3. Preview what purge would remove, then confirm
videovault purge /Volumes/MyDrive/VideoBackup
videovault purge /Volumes/MyDrive/VideoBackup --confirm

# 4. Empty Recently Deleted in the Photos app to actually free iCloud space

# 5. Bring videos back whenever you want
videovault import /Volumes/MyDrive/VideoBackup --dry-run
videovault import /Volumes/MyDrive/VideoBackup
```

First run needs Photos access. macOS attributes the permission to the program that runs the CLI (Terminal or your IDE). If the prompt does not appear, run `videovault list` once from the built-in Terminal app to grant full access, then return to your environment. `videovault list` reports the current authorization status.

## Usage

```text
videovault <command> <arguments...> [--json]
```

`--json` can be appended to any command: stdout then contains only JSON events (one per line) and human-readable text goes to stderr.

### `list`

```bash
videovault list [--album <name>]
```

Overview of video count, total size and distribution by year; `--album` limits it to one album.

### `export`

```bash
videovault export <output-directory> [options]
```

| Option | Description |
|---|---|
| `--album <name>` | Export only the named album |
| `--from YYYY-MM-DD` | Only videos captured on or after this date |
| `--to YYYY-MM-DD` | Only videos captured on or before this date |
| `--favorites` | Only favorited videos |
| `--limit N` | Export only the first N videos |
| `--exclude-days N` | Exclude videos captured within the last N days (e.g. 30 keeps the most recent month in the library) |
| `--version current\|original` | `current` (default): exported edited version, falls back to original; `original`: always the unedited original |
| `--no-dedup` | Ignore existing manifest entries and re-export |

### `import`

```bash
videovault import <directory> [options]
```

| Option | Description |
|---|---|
| `--album <name>` | Override the album recorded in the manifest |
| `--dry-run` | Preview without importing |
| `--limit N` | Import only the first N videos |

Already imported files (recorded in `imported.log.jsonl`) are skipped, so the command can be rerun to continue.

### `purge`

```bash
videovault purge <directory> [--confirm] [--limit N] [--include-shared]
```

Deletes from Photos only the videos listed in the manifest. Preview by default; `--confirm` performs the deletion. Shared-library videos are skipped unless `--include-shared` is given. Deleted items can still be recovered from **Recently Deleted**.

### Other commands

| Command | Description |
|---|---|
| `videovault pending <directory> [--exclude-days N]` | List videos not yet exported and their resource state |
| `videovault verify <directory>` | Check that restored videos in Photos have the same dates as the manifest |
| `videovault inspect <directory> <filename...>` | Deep-dive into the resource composition of one video (for failed exports) |
| `videovault delete <directory> [--confirm]` | Delete videos that were imported by this tool (cleanup of test or duplicate imports) |
| `videovault verify-integrity <directory>` | Full sha256 check of disk files against `manifest.jsonl` (exit 0 = all match) |

## GUI (web)

```bash
make gui-run          # builds and opens http://127.0.0.1:8788/ in the browser
# or manually:
./build/videovault-server serve -open
```

| Screen | Calls | Notes |
|---|---|---|
| Overview | `videovault list --json` | count, size, year distribution, capture range |
| Export | `videovault export <dir> --json` | streaming progress; automatically continues when a batch ends (`restart`) |
| Purge | `videovault purge <dir> --json`, then `--confirm` | read-only preview first, explicit second confirmation; shared library skipped by default |
| Restore | `videovault import <dir> --json` + `verify` | streaming progress, resumable, verifies dates at the end |

The Go server listens on `127.0.0.1` only, embeds the TypeScript bundle and never touches Photos itself: it spawns `videovault <cmd> --json` and relays events to the page.

## Data files

Two ledger files live in the export directory — **do not delete them**:

| File | Purpose |
|---|---|
| `manifest.jsonl` | One JSON object per video: uuid (`localIdentifier`), filename, exportedFile, creationDate, modificationDate, duration, favorite, latitude/longitude/altitude, version, fileSize, sha256, albums |
| `imported.log.jsonl` | Records of videos already imported back into Photos, preventing duplicates |

## Configuration

There are no configuration files. Behaviour is controlled entirely by command-line flags. For development, `VIDEOVAULT_BRIDGE` overrides the bridge binary path and `VIDEOVAULT_CLI` overrides the CLI path used by the Go server.

## Known limitations

- **Edited videos**: the edited version is exported by default; if that version is missing from iCloud, export falls back to the original (the manifest's `version` field records `original` or `edited`).
- **Hidden status** is not restored (it is recorded in the manifest for manual handling).
- **Shared Library detection** relies on the PhotoKit property `participatesInLibraryScope`; the public `sourceType` returns `1` for both shared and normal items. If that property is unavailable on a future macOS, the tool conservatively treats items as *not* shared — so after upgrading macOS, run a `purge` preview and check the numbers first.
- **Shared Albums vs Shared Library** are different things: Shared Albums (`sourceType == 2`) are albums other people share with you; the iCloud Shared Library mixes assets into the main library.
- **Purge is two-step**: deleting only moves items to Recently Deleted; you must empty Recently Deleted in Photos yourself for the iCloud space to be freed.
- The GUI is a local web page served by `videovault-server`, not a native app bundle; Photos permission therefore belongs to the terminal/browser session that started it. Run the CLI once from Terminal to grant access if needed.

## Building and testing

```bash
make build        # Rust release CLI, TS bundle, Go server
make test         # cargo test: 8 end-to-end CLI tests against a mock bridge
make typecheck    # tsc --noEmit on the GUI sources
```

The Rust tests replace the Go bridge with a mock script (`VIDEOVAULT_BRIDGE`), so they need no Photos permission and never touch real assets. They cover: help/JSON error contract, list text+JSON, export manifest+date stamping+resume+integrity (tamper detection), purge preview never deleting and skipping shared-library items, confirm deletion, import dry-run + resumable import + spec passed to the bridge, pending/inspect/verify (match and mismatch), album-not-found error, and duplicate filename handling.

## FAQ

**Does VideoVault upload anything?** No. It talks only to PhotoKit and iCloud Photos through system frameworks; there is no server on the network, no telemetry and no third-party service.
**What if the manifest is lost?** The exported files still carry the capture date in their file creation/modification times. The manifest is still needed for favorites, locations, albums and sha256 verification.
**Is purge safe?** It matches assets strictly by `localIdentifier` from the manifest, never touches anything outside the manifest, previews by default, requires `--confirm`, skips the shared library by default, and deletions stay recoverable in Recently Deleted for 30 days.
**Can I rerun an interrupted export or import?** Yes. Both are resumable: the export checks the manifest, the import checks `imported.log.jsonl`.
**Why is my video missing from the export?** Run `videovault pending <dir>` to see what is left and its resource state, or `videovault inspect <dir> <filename>` for details.

## Contributing

Issues and pull requests are welcome. Please keep changes verifiable: run `make test && make typecheck` before opening a PR, keep the CLI text output backward-compatible, and do not commit personal media, manifests or logs. By contributing you agree that your changes are licensed under the MIT License.

## License

[MIT](LICENSE) © 2026 heyMerlin

## Acknowledgements

- Apple [PhotoKit](https://developer.apple.com/documentation/photokit) for the system framework that makes the date-preserving round trip possible.
- The name and idea are inspired by the "export to disk, free the cloud, restore later" workflow; VideoVault is an independent implementation.
