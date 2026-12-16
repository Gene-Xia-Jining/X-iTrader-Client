namespace XTrader.Shell.Core;

/// <summary>
/// 应用目录布局（与 Python 侧 src/infrastructure/paths.py 保持一致的定义）。
///
/// 打包态下所有可写数据集中在用户主目录的一个根目录下，与程序安装位置无关：
///
///   %USERPROFILE%\.X-iTrader-Client\data\   业务数据（后端 workdir、SQLite、token）
///
/// 程序目录只带壳与后端源码（backend\code\ + 两份清单），由 backend-python/build.py 拼装；
/// Python 运行时与依赖都在包外，由壳首次启动时安装到标准共享位置
/// （%APPDATA%\uv\python\ 与解释器的 user site）。
/// </summary>
internal static class AppPaths
{
    /// <summary>数据根目录名（位于用户主目录下）</summary>
    internal const string AppDirName = ".X-iTrader-Client";

    /// <summary>数据根目录（打包态后端的 workdir）</summary>
    internal static string DataRoot =>
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), AppDirName);

    /// <summary>backend.json 的路径（后端启动后写入，壳据此连接）</summary>
    internal static string BackendInfoFile => Path.Combine(DataRoot, "data", "backend.json");

    /// <summary>后端日志文件（由后端自己写入，5MB × 6 份轮转）</summary>
    internal static string BackendLogFile => Path.Combine(DataRoot, "data", "logs", "backend.log");
}
