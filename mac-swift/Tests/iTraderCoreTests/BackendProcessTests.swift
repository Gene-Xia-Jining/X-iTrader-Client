import XCTest
@testable import iTraderCore

/// 打包态拉起后端时传给解释器的参数。
final class BackendProcessTests: XCTestCase {
    // 字节码缓存必须引到包外：Python 写回包内会让签名校验在装好一运行后就不过。
    // 这串参数拼错一个字符就静默失效，逐项钉死。
    //
    // 注意没有 `-s`：运行时与依赖外置后，依赖装在解释器的标准 user site 里，
    // `-s` 会关掉用户级 site-packages，后端一启动就 import 失败。
    func testPackagedArgumentsKeepBytecodeCacheOutOfBundle() {
        let workdir = URL(fileURLWithPath: "/Users/u/.X-iTrader-Client", isDirectory: true)
        let entry = "/Apps/X-iTrader-Client.app/Contents/Resources/backend/code/backend_entry.py"
        XCTAssertEqual(
            BackendProcess.packagedArguments(entry: entry, workdir: workdir),
            ["-E", "-X", "pycache_prefix=/Users/u/.X-iTrader-Client/pycache", entry]
        )
    }

    /// `-s` 一旦回归，共享依赖立刻失效，单独钉一条防止误加
    func testPackagedArgumentsNeverDisableUserSite() {
        let workdir = URL(fileURLWithPath: "/Users/u/.X-iTrader-Client", isDirectory: true)
        let args = BackendProcess.packagedArguments(entry: "/e.py", workdir: workdir)
        XCTAssertFalse(args.contains("-s"), "依赖在 user site，不能带 -s")
        XCTAssertTrue(args.contains("-E"), "-E 仍需保留，屏蔽 PYTHON* 环境污染")
    }
}
