import SwiftUI

enum Theme {
    static let card = Color(nsColor: .controlBackgroundColor)
    static let success = Color(red: 0.13, green: 0.62, blue: 0.36)
    static let warning = Color(red: 0.85, green: 0.58, blue: 0.10)
    static let danger = Color(red: 0.80, green: 0.22, blue: 0.20)
    static let neutral = Color.secondary
}

struct Card<Content: View>: View {
    var title: String? = nil
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline)
                    if let subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            content()
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.07)))
    }
}

struct StatTile: View {
    var label: String
    var value: String
    var hint: String? = nil
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(size: 22, weight: .semibold, design: .rounded)).foregroundStyle(tint)
            if let hint { Text(hint).font(.caption2).foregroundStyle(.secondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
    }
}

struct BannerView: View {
    var banner: AppModel.Banner

    private var tint: Color {
        switch banner.kind {
        case .info: return Color.accentColor
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .error: return Theme.danger
        }
    }

    private var symbol: String {
        switch banner.kind {
        case .info: return "info.circle.fill"
        case .success: return "checkmark.circle.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(banner.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(tint.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(tint.opacity(0.3)))
    }
}

struct LogView: View {
    @ObservedObject var store: LogStore

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(store.lines) { line in
                        HStack(alignment: .top, spacing: 6) {
                            Text(line.time, style: .time)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            Text(line.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(color(for: line.level))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .id(line.id)
                    }
                }
                .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor).opacity(0.55))
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onChange(of: store.lines.count) { _ in
                if let last = store.lines.last {
                    withAnimation(.linear(duration: 0.1)) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private func color(for level: LogLine.Level) -> Color {
        switch level {
        case .info: return .primary
        case .success: return Theme.success
        case .warning: return Theme.warning
        case .error: return Theme.danger
        }
    }
}

struct ProgressPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let p = model.progress
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if model.isBusy {
                    ProgressView().controlSize(.small)
                }
                Text(model.runningKind?.rawValue ?? "空闲")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if model.isBusy {
                    Button(model.stopping ? "正在停止…" : "取消任务") {
                        model.cancelCurrentTask()
                    }
                    .disabled(model.stopping)
                    .buttonStyle(.bordered)
                }
            }

            if p.total > 0 {
                ProgressView(value: p.fraction) {
                    HStack {
                        Text("\(p.current)/\(p.total)")
                            .font(.caption.monospacedDigit())
                        if !p.currentFile.isEmpty {
                            Text(p.currentFile).font(.caption).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text("\(Int(p.fraction * 100))%").font(.caption.monospacedDigit())
                    }
                }
            }

            HStack(spacing: 16) {
                if p.okCount > 0 {
                    Label("成功 \(p.okCount)", systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(Theme.success)
                }
                if p.failedCount > 0 {
                    Label("失败 \(p.failedCount)", systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(Theme.danger)
                }
                if p.bytes > 0 {
                    Label(Fmt.bytes(p.bytes), systemImage: "internaldrive")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if p.startedAt != nil && model.isBusy {
                    Label(Fmt.duration(p.elapsed), systemImage: "clock")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if p.batchIndex > 1 {
                    Text("第 \(p.batchIndex) 批").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }

            if !p.detail.isEmpty {
                Text(p.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
