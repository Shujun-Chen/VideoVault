import SwiftUI
import AppKit

struct OverviewView: View {
    @ObservedObject var model: AppModel
    @State private var album = ""

    var body: some View {
        VStack(spacing: 16) {
            Card(title: "相册占用",
                 subtitle: "读取的是当前图库的全部视频，包括只在 iCloud 上的（会自动下载后才能导出）。") {
                HStack(spacing: 10) {
                    TextField("可选：只看某个相册", text: $album)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 240)
                    Button {
                        Task { await model.runList(album: album.isEmpty ? nil : album) }
                    } label: {
                        Label(model.summary == nil ? "读取概览" : "重新读取", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy || model.cliProblem != nil)
                    Spacer()
                }

                if let summary = model.summary {
                    HStack(spacing: 10) {
                        StatTile(label: "视频总数", value: Fmt.count(summary.total))
                        StatTile(label: "总大小", value: Fmt.bytes(summary.bytes),
                                 hint: "≈ iCloud 占用")
                        StatTile(label: "总时长", value: Fmt.duration(summary.seconds))
                    }
                    HStack(spacing: 10) {
                        StatTile(label: "最早拍摄",
                                 value: summary.earliest.map(Fmt.dateTime) ?? "—")
                        StatTile(label: "最近拍摄",
                                 value: summary.latest.map(Fmt.dateTime) ?? "—")
                    }
                    if !summary.years.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("按年份分布").font(.subheadline.weight(.medium))
                            YearBars(years: summary.years)
                        }
                    }
                } else {
                    Text(model.isBusy ? "正在读取…" : "还没有读取概览。点上面的「读取概览」。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            if let state = model.directoryState, !model.exportDirectory.isEmpty {
                Card(title: "导出目录状态",
                     subtitle: model.exportDirectory) {
                    HStack(spacing: 10) {
                        StatTile(label: "已导出（清单记录）", value: Fmt.count(state.manifestCount))
                        StatTile(label: "清单大小合计", value: Fmt.bytes(state.videoBytes))
                        StatTile(label: "已导回相册", value: Fmt.count(state.importedCount),
                                 hint: state.pendingImport > 0 ? "还有 \(state.pendingImport) 个未导回" : "全部已导回")
                    }
                    HStack(spacing: 10) {
                        StatTile(label: "拍摄范围",
                                 value: state.earliest.map(Fmt.dateTime) ?? "—",
                                 hint: state.latest.map { "至 " + Fmt.dateTime($0) } ?? "")
                        if state.missingFiles > 0 {
                            StatTile(label: "文件缺失", value: Fmt.count(state.missingFiles),
                                     hint: "清单有记录但文件不在目录", tint: Theme.danger)
                        }
                    }
                    if state.manifestCount == 0 {
                        Text("这个目录还没有清单（manifest.jsonl），说明还没导出过视频。可以到「导出」页开始第一次导出。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            EnvironmentCard(model: model)
        }
    }
}

struct YearBars: View {
    var years: [LibraryYear]
    private var maxCount: Int { max(1, years.map(\.count).max() ?? 1) }

    var body: some View {
        VStack(spacing: 4) {
            ForEach(years) { y in
                HStack(spacing: 8) {
                    Text("\(y.year)").font(.caption.monospacedDigit()).frame(width: 44, alignment: .leading)
                    GeometryReader { geo in
                        RoundedRectangle(cornerRadius: 3)
                            .fill(Color.accentColor.opacity(0.75))
                            .frame(width: max(2, geo.size.width * CGFloat(y.count) / CGFloat(maxCount)), height: 14)
                    }
                    .frame(height: 14)
                    Text("\(y.count) 个 · \(Fmt.bytes(y.bytes))")
                        .font(.caption2).foregroundStyle(.secondary).frame(width: 140, alignment: .leading)
                }
            }
        }
    }
}

struct EnvironmentCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Card(title: "环境检查",
             subtitle: "GUI 本身不碰 PhotoKit，所有相册操作都由 videovault 完成；本 App 作为父进程，让 CLI 使用这里授权的照片权限。") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: model.cliProblem == nil ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.cliProblem == nil ? Theme.success : Theme.danger)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("命令行工具").font(.caption).foregroundStyle(.secondary)
                        Text(model.selectedCLI?.displayName ?? "未找到").font(.caption.monospaced()).textSelection(.enabled)
                    }
                    Spacer()
                    Button("重新查找") { model.refreshCLI() }.font(.caption)
                    Button("选择…") { chooseCLI() }.font(.caption)
                }

                if !model.cliLocations.isEmpty {
                    Menu("可用的 CLI：\(model.cliLocations.count) 个") {
                        ForEach(model.cliLocations) { loc in
                            Button(loc.displayName) {
                                model.cliPath = loc.path
                                model.persistPreferences()
                            }
                        }
                    }
                    .font(.caption)
                    .menuStyle(.borderlessButton)
                    .frame(width: 220)
                }

                Divider()

                HStack(spacing: 8) {
                    Image(systemName: model.photoAccess.isUsable ? "lock.open.fill" : "lock.fill")
                        .foregroundStyle(model.photoAccess.isUsable ? Theme.success : Theme.warning)
                    Text("照片权限：\(model.photoAccess.title)").font(.caption)
                    Spacer()
                    if !model.photoAccess.isUsable {
                        Button("申请 / 检查") {
                            Task { await model.checkPhotoAccess(requestIfNeeded: true) }
                        }
                        .font(.caption)
                        Button("打开系统设置") { PhotoAccess.openSystemSettings() }.font(.caption)
                    }
                }

                if let problem = model.cliProblem {
                    Text(problem).font(.caption).foregroundStyle(Theme.danger)
                }
                Text("提示：如果权限一直是「已被拒绝」，到 系统设置 › 隐私与安全性 › 照片 里给 VideoVault 勾选「完整访问」，或执行 tccutil reset Photos 后重试。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func chooseCLI() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = "选择 videovault 可执行文件"
        if panel.runModal() == .OK, let url = panel.url {
            model.cliPath = url.path
            model.persistPreferences()
            model.refreshCLI()
        }
    }
}
