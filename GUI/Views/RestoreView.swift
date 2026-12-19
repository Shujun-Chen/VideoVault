import SwiftUI

struct RestoreView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Card(title: "导回相册",
                 subtitle: "按清单把视频导回，拍摄日期、收藏、地点、相簿都原样恢复——日期通过 PhotoKit 写进相册数据库，不依赖文件内嵌元数据。") {
                HStack(spacing: 10) {
                    Image(systemName: "folder.fill").foregroundStyle(.secondary)
                    Text(model.exportDirectory.isEmpty ? "尚未选择导出目录" : model.exportDirectory)
                        .font(.callout).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    Button("选择目录…") { model.chooseDirectory() }
                }

                if let state = model.directoryState {
                    HStack(spacing: 10) {
                        StatTile(label: "清单记录", value: Fmt.count(state.manifestCount))
                        StatTile(label: "已导回", value: Fmt.count(state.importedCount))
                        StatTile(label: "待导回", value: Fmt.count(state.pendingImport),
                                 tint: state.pendingImport > 0 ? Theme.warning : Theme.success)
                    }
                    if state.pendingImport == 0 && state.manifestCount > 0 {
                        Text("这个目录里的视频已全部导回（imported.log.jsonl 里有记录），重复点击不会重复导入。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                HStack {
                    Button {
                        Task { await model.startImport() }
                    } label: {
                        Label(model.lastImportFailed ? "继续导回" : "开始导回", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.isBusy || model.cliProblem != nil || model.exportDirectory.isEmpty)

                    Button {
                        Task { await model.runVerify() }
                    } label: {
                        Label("核对日期", systemImage: "calendar.badge.checkmark")
                    }
                    .disabled(model.isBusy || model.cliProblem != nil || model.exportDirectory.isEmpty)
                    Spacer()
                }

                if !model.importPhaseText.isEmpty {
                    Text(model.importPhaseText).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if model.isBusy && (model.runningKind == .importing || model.runningKind == .verifying) {
                Card(title: "进度") { ProgressPanel(model: model) }
            }

            if let report = model.verifyReport {
                Card(title: "日期核对结果",
                     subtitle: "生成于 \(Fmt.dateTimeSeconds(report.generatedAt)) · 逐个比对相册中实际显示的拍摄时间与清单记录") {
                    HStack(spacing: 10) {
                        StatTile(label: "已核对", value: Fmt.count(report.checked))
                        StatTile(label: "日期一致", value: Fmt.count(report.good), tint: Theme.success)
                        StatTile(label: "日期异常", value: Fmt.count(report.bad),
                                 tint: report.bad > 0 ? Theme.danger : Theme.neutral)
                    }
                    if report.checked == 0 {
                        Text("还没有已导回的记录可核对。先导回视频，再点「核对日期」。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if report.bad > 0 {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("不一致的条目").font(.subheadline.weight(.medium))
                            ForEach(report.items.filter { $0.status == .bad }.prefix(30)) { item in
                                HStack(spacing: 8) {
                                    Image(systemName: item.missing ? "questionmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(Theme.danger)
                                    Text(item.file).font(.caption.monospaced()).lineLimit(1)
                                    Text("清单 \(short(item.expected))").font(.caption2).foregroundStyle(.secondary)
                                    Text("相册 \(short(item.shown))").font(.caption2).foregroundStyle(Theme.danger)
                                }
                            }
                            if report.bad > 30 {
                                Text("（其余 \(report.bad - 30) 条见日志）").font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if report.checked > 0 && report.bad == 0 {
                        Label("全部视频的拍摄日期与清单完全一致", systemImage: "checkmark.seal.fill")
                            .font(.callout).foregroundStyle(Theme.success)
                    }
                }
            }

            Card(title: "导回是怎么做到日期不变的",
                 subtitle: "这也是 GUI 必须复用 CLI、不能自己重写 PhotoKit 逻辑的原因。") {
                VStack(alignment: .leading, spacing: 6) {
                    Label("导入时用 PHAssetCreationRequest.creationDate 直接写入相册数据库", systemImage: "calendar")
                    Label("不读视频内嵌元数据（原片常常没有，或写成 UTC 导致时区错位）", systemImage: "xmark.bin")
                    Label("已导入的记录写进 imported.log.jsonl，重复执行自动跳过，可中断续传", systemImage: "arrow.triangle.2.circlepath")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func short(_ iso: String) -> String {
        guard let date = Fmt.parseISO(iso) else { return iso.isEmpty ? "—" : iso }
        return Fmt.dateTimeSeconds(date)
    }
}
