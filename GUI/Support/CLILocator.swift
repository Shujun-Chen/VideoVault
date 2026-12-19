import Foundation

struct CLILocation: Identifiable, Hashable {
    let path: String
    let label: String
    var id: String { path }
    var url: URL { URL(fileURLWithPath: path) }
    var displayName: String { "\(label) · \(path)" }
}

/// 按固定优先级查找 videovault 可执行文件。
/// 优先已安装到 ~/.local/bin 的版本（与 CLI 文档一致），再回退到可配置路径与 App 自带副本。
enum CLILocator {
    static func locate(overridePath: String? = nil) -> CLILocation? {
        candidates(overridePath: overridePath).first
    }

    static func candidates(overridePath: String? = nil) -> [CLILocation] {
        var raw: [(String, String)] = []

        let env = ProcessInfo.processInfo.environment["VIDEOVAULT_CLI"] ?? ""
        if !env.isEmpty { raw.append((env, "环境变量 VIDEOVAULT_CLI")) }

        if let override = overridePath, !override.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            raw.append((override, "自定义路径"))
        }

        raw.append((NSHomeDirectory() + "/.local/bin/videovault", "~/.local/bin"))
        raw.append(("/opt/homebrew/bin/videovault", "/opt/homebrew/bin"))
        raw.append(("/usr/local/bin/videovault", "/usr/local/bin"))

        if let bundled = Bundle.main.url(forResource: "videovault", withExtension: nil) {
            raw.append((bundled.path, "应用自带"))
        }

        if let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let repoGuess = exe
                .deletingLastPathComponent()   // Contents/MacOS
                .deletingLastPathComponent()   // Contents
                .deletingLastPathComponent()   // .app
                .deletingLastPathComponent()   // build/
                .appendingPathComponent("videovault")
            raw.append((repoGuess.path, "工程目录"))
        }

        var seen = Set<String>()
        var result: [CLILocation] = []
        let fm = FileManager.default
        for (path, label) in raw {
            let expanded = PathTool.expand(path)
            guard !expanded.isEmpty, seen.insert(expanded).inserted else { continue }
            guard fm.isExecutableFile(atPath: expanded) else { continue }
            result.append(CLILocation(path: expanded, label: label))
        }
        return result
    }
}
