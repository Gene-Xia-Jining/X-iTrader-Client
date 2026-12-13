import Foundation

/// 运行环境的落点与清单。
///
/// 打包产物的 `.app` 只带壳与源码，Python 解释器与第三方依赖都在包外：
/// - 解释器：`~/.local/share/uv/python/cpython-<版本>-macos-aarch64-none/`
///   —— uv 的标准位置，uv 管理的其他工具天然共享这一份；
/// - 依赖：该解释器的标准 user site（`~/.local/lib/python3.14/site-packages`），
///   Python 自己的机制，同一运行时家族的应用无需任何约定即可复用。
///
/// 与服务端 `X-iTrader-Server` 的 RuntimeEnvironment 同构且共用同一套位置：
/// 两边依赖版本已对齐，共享同一个 user site 不会互相触发重装。
public enum RuntimeEnvironment {
    /// 运行时版本：与 specs/build_backend.py 的 PYTHON_VERSION 必须一致。
    /// 依赖 wheel 的 ABI tag 是 cp314，换 minor 版本要同时改这里与构建脚本。
    public static let pythonVersion = "3.14.3"
    public static let pythonMinor = "3.14"

    /// 打包清单文件名：构建期生成，记录下载地址与校验值。
    public static let manifestName = "runtime-plan.json"
    public static let requirementsName = "requirements.txt"

    /// uv 的 Python 目录。遵循 uv 自己的约定，uv 命令能直接看到这份运行时。
    public static var uvPythonRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share/uv/python")
    }

    /// 完整版本目录：uv 用 `cpython-<完整版本>-<平台>` 存放实体。
    public static var runtimeDirectory: URL {
        uvPythonRoot.appendingPathComponent("cpython-\(pythonVersion)-macos-aarch64-none")
    }

    /// uv 的浮动软链（`cpython-3.14-macos-aarch64-none` → 完整版本目录）。
    public static var floatingLink: URL {
        uvPythonRoot.appendingPathComponent("cpython-\(pythonMinor)-macos-aarch64-none")
    }

    /// 解释器实体。运行时目录缺失时返回 nil，调用方据此提示安装。
    ///
    /// 查找顺序（复用优先，符合 uv 的同目录约定）：
    /// 1. uv 的浮动软链 —— uv 可能已装过任意 3.14.x，直接用它，不重复下载；
    /// 2. 本应用锁定版本的实体目录；
    /// 3. uv 目录下的其他 3.14.x 实体（软链被删时兜底）。
    ///
    /// 只校验「是个能跑的 3.14 解释器」，不校验依赖——依赖是否齐全交给 pip 判断。
    /// 刚装好运行时、依赖还没装的中间态必须能通过这里。
    public static var pythonURL: URL? {
        for candidate in discoveryCandidates() {
            let exe = candidate.appendingPathComponent("bin/python\(pythonMinor)")
            guard FileManager.default.isExecutableFile(atPath: exe.path) else { continue }
            if verifyInterpreter(at: exe) { return exe }
        }
        return nil
    }

    /// 候选运行时目录，按优先级排列。
    public static func discoveryCandidates() -> [URL] {
        var list: [URL] = []
        list.append(floatingLink)
        list.append(runtimeDirectory)
        if let entries = try? FileManager.default.contentsOfDirectory(
            at: uvPythonRoot, includingPropertiesForKeys: nil) {
            for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = url.lastPathComponent
                guard name.hasPrefix("cpython-\(pythonMinor)."),
                      name.contains("macos-aarch64"),
                      !name.hasPrefix("cpython-\(pythonMinor)-") else { continue }
                list.append(url)
            }
        }
        return list
    }

    /// 解释器可用性检查：能启动、版本是 3.14。
    static func verifyInterpreter(at executable: URL) -> Bool {
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "-E", "-c",
            "import sys; sys.exit(0 if sys.version_info[:2] == (\(pythonMinorMajor), \(pythonMinorMinor)) else 1)",
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let deadline = Date().addingTimeInterval(15)
            while process.isRunning && Date() < deadline {
                usleep(20_000)
            }
            if process.isRunning {
                process.terminate()
                return false
            }
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// "3.14" -> 3
    static var pythonMinorMajor: Int {
        Int(pythonMinor.split(separator: ".").first ?? "3") ?? 3
    }

    /// "3.14" -> 14
    static var pythonMinorMinor: Int {
        let parts = pythonMinor.split(separator: ".")
        return parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
    }

    /// 依赖安装位置（该解释器的标准 user site）。
    public static func userSiteRoot() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/lib/python\(pythonMinor)/site-packages")
    }
}

/// 构建期生成的运行时下载清单。
public struct RuntimePlan: Decodable, Sendable {
    public struct Entry: Decodable, Sendable {
        public let version: String
        public let url: String
        public let sha256: String
        /// 压缩包字节数，用于在确认弹窗里显示体积
        public let bytes: Int64
        /// 解压后顶层目录名（install_only 包解出来是 `python/`）
        public let topLevel: String

        enum CodingKeys: String, CodingKey {
            case version, url, sha256, bytes
            case topLevel = "top_level"
        }

        public var expectedBytes: Int64 { bytes }
    }

    public let python: Entry
}
