import XCTest
@testable import iTraderCore

/// 打包态拉起后端时传给解释器的参数。
final class BackendProcessTests: XCTestCase {
    // 字节码缓存必须引到包外：Python 写回包内会让签名校验在装好一运行后就不过。
    // 这串参数拼错一个字符就静默失效，逐项钉死
    func testPackagedArgumentsKeepBytecodeCacheOutOfBundle() {
        let workdir = URL(fileURLWithPath: "/Users/u/.X-iTrader-Client", isDirectory: true)
        let entry = "/Apps/X-iTrader-Client.app/Contents/Resources/backend/code/backend_entry.py"
        XCTAssertEqual(
            BackendProcess.packagedArguments(entry: entry, workdir: workdir),
            ["-E", "-s", "-X", "pycache_prefix=/Users/u/.X-iTrader-Client/pycache", entry]
        )
    }
}
