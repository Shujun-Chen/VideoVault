import SwiftUI

struct ExportView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Card(title: "导出到硬盘",
                 subtitle: "视频会原样复制（不改写内容），同时写入 manifest.jsonl 清单：拍摄日期、收藏、地点、相簿、大小、sha256。") {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary)
                    Text(model.exportDirectory.isEmpty ? "尚未选择导出目录" : model.exportDirectory)
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer()
                    Button("选择目录…") { model.chooseDirectory() }
                }

                Divider()

                HStack(spacing: 18) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("排除最近 N 天").font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            TextField("30", value: $model.excludeDays, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 64)
                            Stepper("", value: $model.excludeDays, in: 0...365).labelsHidden()
                            Text("天").font(.caption)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("导出哪个版本").font(.caption).foregroundStyle(.secondary)
                        Picker("", selection: $model.version) {
                            Text("编辑后的当前版本").tag("current")
                            Text("始终原片").tag("original")
                        }
                        .labelsHidden()
                        .frame(width: 170)
                    }
                    Toggle("只导收藏", isOn: $model.favoritesOnly)
                        .toggleStyle(.checkbox)
                    Spacer()
                }

                HStack(spacing: 8) {
                    Text("排除最近一段时间可避免把刚拍、还没备份的视频删掉。推荐保留默认 30 天。")
                        .font(.caption).foregroundStyle(.secondary)
                }

                HStack {
                    Button {
                        Task { await model.startExport() }
                    } label: {
                        Label(model.lastExportFailed ? "继续导出" : "开始导出", systemImage: "square.and.arrow.up")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy || model.cliProblem != nil || model.exportDirectory.isEmpty)

                    if model.runningKind != .exporting {
                        Button("查看概览") {
                            Task { await model.runList() }
                        }
                        .disabled(model.isBusy || model.cliProblem != nil)
                    }
                    Spacer()
                    if model.isBusy { ProgressView().controlSize(.small) }
                }

                if !model.exportPhaseText.isEmpty {
                    Text(model.exportPhaseText).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.runningKind == .exporting {
                Card(title: "进度") { ProgressPanel(model: model) }
            }

            if let state = model.directoryState, state.manifestCount > 0, model.runningKind != .exporting {
                Card(title: "这个目录已有 \(Fmt.count(state.manifestCount)) 个已导出视频",
                     subtitle: "重新开始同一任务会断点续传：清单里已有的会自动跳过。") {
                    HStack(spacing: 10) {
                        StatTile(label: "清单记录", value: Fmt.count(state.manifestCount))
                        StatTile(label: "合计大小", value: Fmt.bytes(state.videoBytes))
                        StatTile(label: "尚未导回", value: Fmt.count(state.pendingImport))
                    }
                }
            }

            Card(title: "关于自动续跑",
                 subtitle: "CLI 每导出 150 个会主动退出一次，以释放 PhotoKit 的内存占用（否则跑到几百个时进程会被系统静默终止）。") {
                Text("这里会自动把它当作「本批完成」，立刻再启动下一批，直到待导出为 0 个。你看到的进度会跨批次累积，不需要也不应该手动重开。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
