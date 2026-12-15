import Foundation

/// 包内资源：运行时清单与依赖需求文件。
///
/// 打包态的 `.app` 不再内含 Python 运行时，只剩这两份声明文件。开发态
/// （swift run / 源码运行）没有包内资源，回退仓库内 build/backend 的同名文件。
public enum BundledPlan {
    public static var resourcesURL: URL? {
        Bundle.main.resourceURL
    }

    /// 后端源码根：打包态在 `Resources/backend/code`，开发态回退仓库 build/backend/code。
    public static var backendCodeURL: URL? {
        if let resources = resourcesURL {
            let code = resources.appendingPathComponent("backend/code")
            if FileManager.default.fileExists(atPath: code.path) { return code }
        }
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        // 源码运行：Bundle.main 指向 .build 下的 exe，向上多级找仓库根
        var root = Bundle.main.bundleURL
        for _ in 0..<6 {
            let candidate = root.appendingPathComponent("build/backend/code")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            root = root.deletingLastPathComponent()
        }
        return nil
    }

    /// 运行时下载清单。
    public static func runtimePlan() -> RuntimePlan? {
        guard let url = locate(RuntimeEnvironment.manifestName) else { return nil }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RuntimePlan.self, from: data)
    }

    /// 依赖需求文件（最小版本约束，构建期生成）。
    public static func requirements() -> URL? {
        locate(RuntimeEnvironment.requirementsName)
    }

    /// 精确锁定清单：构建期验证过的版本组合，导入探针失败时回退用。
    public static func requirementsLock() -> URL? {
        locate(RuntimeEnvironment.lockName)
    }

    private static func locate(_ name: String) -> URL? {
        if let resources = resourcesURL {
            let url = resources.appendingPathComponent("backend/\(name)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        guard Bundle.main.bundleURL.pathExtension != "app" else { return nil }
        var root = Bundle.main.bundleURL
        for _ in 0..<6 {
            let candidate = root.appendingPathComponent("build/backend/\(name)")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            root = root.deletingLastPathComponent()
        }
        return nil
    }
}
