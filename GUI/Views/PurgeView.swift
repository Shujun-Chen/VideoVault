import SwiftUI

struct PurgeView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 16) {
            Card(title: "从相册删除已导出的视频",
                 subtitle: "只按 manifest.jsonl 里的 localIdentifier 精确匹配——清单之外的任何照片/视频都不会被碰。") {
                Text("删除前会先做一次只读预览：统计将删除数量、总大小、拍摄时间范围，以及被自动跳过的共享图库视频数量与大小。确认后才真正执行。")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack {
                    Button {
                        Task { await model.loadPurgePreview() }
                    } label: {
                        Label("预览删除范围", systemImage: "magnifyingglass")
                    }
                    .buttonStyle(.bordered)
                    .disabled(model.isBusy || model.cliProblem != nil || model.exportDirectory.isEmpty)
                    Spacer()
                    if model.isBusy { ProgressView().controlSize(.small) }
                }
            }

            if model.isBusy && model.runningKind == .purging {
                Card(title: "进度") { ProgressPanel(model: model) }
            }

            if let p = model.purgePreview {
                Card(title: "删除预览",
                     subtitle: model.purgePreviewAt.map { "生成于 " + Fmt.dateTimeSeconds($0) } ?? "") {
                    HStack(spacing: 10) {
                        StatTile(label: "将删除", value: "\(Fmt.count(p.deleteCount)) 个", tint: p.deleteCount > 0 ? Theme.danger : Theme.neutral)
                        StatTile(label: "释放空间", value: Fmt.bytes(p.deleteBytes))
                        StatTile(label: "拍摄范围", value: p.dateRangeText.isEmpty ? "—" : p.dateRangeText)
                    }

                    HStack(spacing: 10) {
                        StatTile(label: "跳过 · 共享图库",
                                 value: "\(Fmt.count(p.sharedCount)) 个",
                                 hint: p.sharedCount > 0 ? "\(Fmt.bytes(p.sharedBytes)) · 家庭成员共用，默认保留" : "没有共享图库视频",
                                 tint: p.sharedCount > 0 ? Theme.warning : Theme.neutral)
                        if p.notFound > 0 {
                            StatTile(label: "相册中已不存在", value: "\(Fmt.count(p.notFound)) 个", hint: "可能已手动删除，自动跳过")
                        }
                        if p.notVideo > 0 {
                            StatTile(label: "清单异常（非视频）", value: "\(Fmt.count(p.notVideo)) 个", hint: "已跳过", tint: Theme.warning)
                        }
                    }

                    if p.sharedCount > 0 {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "person.2.badge.gearshape.fill").foregroundStyle(Theme.warning)
                            Text("这 \(Fmt.count(p.sharedCount)) 个视频（\(Fmt.bytes(p.sharedBytes))）属于 iCloud 共享图库，与你共用图库的家庭成员也在使用。CLI 默认保护它们，本界面不会绕过这个保护，它们会被原样保留。")
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Divider()

                    Text("""
                    删除会同步到所有登录同一 Apple ID 的设备；删除后进入相册「最近删除」，30 天内可恢复。必须到相册 App 清空「最近删除」，iCloud 空间才真正释放。硬盘上的导出文件不受影响，以后可以用「导回」按原拍摄日期恢复。
                    """)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack {
                        Button {
                            model.showPurgeConfirm = true
                        } label: {
                            Label("执行删除（需二次确认）", systemImage: "trash")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(Theme.danger)
                        .disabled(model.isBusy || p.deleteCount == 0)

                        Button("重新预览") { Task { await model.loadPurgePreview() } }
                            .disabled(model.isBusy)
                        Spacer()
                    }
                }
            }

            Card(title: "安全边界", subtitle: "这些是 CLI 本来的行为，GUI 只调用、不改写语义。") {
                VStack(alignment: .leading, spacing: 6) {
                    Label("仅删除清单里记录过、且当前仍在相册中的视频", systemImage: "checkmark.shield")
                    Label("共享图库视频默认跳过，无「一并删除」入口", systemImage: "checkmark.shield")
                    Label("默认只预览，必须显式确认才真正删除", systemImage: "checkmark.shield")
                    Label("清单与 imported.log.jsonl 一律不动", systemImage: "checkmark.shield")
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
