import SwiftUI

struct MainWindow: View {
    @ObservedObject var model: AppModel
    @State private var tab: Tab = .overview

    enum Tab: String, CaseIterable, Identifiable {
        case overview = "概览"
        case export = "导出"
        case purge = "删除"
        case restore = "导回"
        var id: String { rawValue }

        var symbol: String {
            switch self {
            case .overview: return "photo.on.rectangle.angled"
            case .export: return "square.and.arrow.up"
            case .purge: return "trash"
            case .restore: return "square.and.arrow.down"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HeaderBar(model: model)
            Divider()
            HStack(spacing: 0) {
                Sidebar(model: model, selection: $tab)
                Divider()
                VStack(spacing: 12) {
                    if let banner = model.banner {
                        BannerView(banner: banner)
                            .padding(.horizontal, 16)
                            .padding(.top, 12)
                    }
                    ScrollView {
                        VStack(spacing: 16) {
                            switch tab {
                            case .overview: OverviewView(model: model)
                            case .export: ExportView(model: model)
                            case .purge: PurgeView(model: model)
                            case .restore: RestoreView(model: model)
                            }
                        }
                        .padding(16)
                    }
                }
            }
            Divider()
            LogDrawer(model: model)
        }
        .alert("确认从相册删除这些视频？", isPresented: $model.showPurgeConfirm) {
            Button("取消", role: .cancel) { model.showPurgeConfirm = false }
            Button("确认删除", role: .destructive) {
                Task { await model.performPurge() }
            }
        } message: {
            Text(purgeConfirmMessage)
        }
    }

    private var purgeConfirmMessage: String {
        guard let p = model.purgePreview else { return "" }
        return """
        将从相册删除 \(Fmt.count(p.deleteCount)) 个已导出视频，共 \(Fmt.bytes(p.deleteBytes))。
        \(p.sharedCount > 0 ? "已自动跳过 \(p.sharedCount) 个共享图库视频（\(Fmt.bytes(p.sharedBytes))），不受影响。" : "没有共享图库视频需要跳过。")

        删除后进入相册「最近删除」，30 天内可恢复；必须到相册 App 清空「最近删除」后才真正释放 iCloud 空间。硬盘上的导出文件不会被改动，以后可用「导回」按原日期恢复。
        """
    }
}

struct HeaderBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "film.stack")
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 1) {
                Text("VideoVault").font(.title3.weight(.semibold))
                Text("相册视频导出 / 删除 / 导回，拍摄日期保持不乱")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            PhotoAccessChip(model: model)
            Button {
                model.chooseDirectory()
            } label: {
                Label(model.exportDirectory.isEmpty ? "选择导出目录" : "更换目录", systemImage: "folder")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

struct PhotoAccessChip: View {
    @ObservedObject var model: AppModel

    private var tint: Color {
        switch model.photoAccess {
        case .authorized, .limited: return Theme.success
        case .denied, .restricted: return Theme.danger
        case .notDetermined, .unknown: return Theme.warning
        }
    }

    var body: some View {
        Button {
            Task { await model.checkPhotoAccess(requestIfNeeded: true) }
        } label: {
            HStack(spacing: 5) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text("照片权限：\(model.photoAccess.title)").font(.caption)
            }
            .padding(.horizontal, 9).padding(.vertical, 5)
            .background(Capsule().fill(tint.opacity(0.14)))
        }
        .buttonStyle(.plain)
        .help("点击检查或申请照片访问权限。GUI 通过 Process 调用 videovault，CLI 继承本 App 的授权。")
    }
}

struct Sidebar: View {
    @ObservedObject var model: AppModel
    @Binding var selection: MainWindow.Tab

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(MainWindow.Tab.allCases) { item in
                Button {
                    selection = item
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: item.symbol).frame(width: 20)
                        Text(item.rawValue)
                        Spacer()
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
                    .background(RoundedRectangle(cornerRadius: 8)
                        .fill(selection == item ? Color.accentColor.opacity(0.16) : Color.clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                Text("目录").font(.caption2).foregroundStyle(.secondary)
                Text(model.exportDirectory.isEmpty ? "未选择" : (model.exportDirectory as NSString).abbreviatingWithTildeInPath)
                    .font(.caption2)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            if let problem = model.cliProblem {
                Text(problem).font(.caption2).foregroundStyle(Theme.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(width: 190, alignment: .leading)
    }
}

struct LogDrawer: View {
    @ObservedObject var model: AppModel
    @State private var expanded = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
                } label: {
                    Label("任务日志（\(model.log.lines.count)）",
                          systemImage: expanded ? "chevron.down" : "chevron.up")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                Spacer()
                if expanded {
                    Button("清空") { model.log.clear() }.font(.caption).buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)

            if expanded {
                LogView(store: model.log).frame(height: 180).padding(.horizontal, 16).padding(.bottom, 10)
            }
        }
    }
}
