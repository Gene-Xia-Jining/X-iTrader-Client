using System.Runtime.InteropServices;

namespace XTrader.Shell;

/// <summary>
/// Win32 窗口前台激活辅助。
///
/// 为什么不能只依赖 WinUI Window.Activate() 或裸 SetForegroundWindow()：
/// 1. 引导器（X-iTrader.exe）无窗口且以 DETACHED_PROCESS 拉起壳后退出，若上游未传递
///    AllowSetForegroundWindow 或跨 UAC/更新丢失前台权，Windows 的 Foreground Lock 会
///    静默拦截裸 SetForegroundWindow（窗口压在后台、任务栏闪橙光）；
/// 2. WinUI 3 的 Window.Activate() 在窗口非最小化但被遮挡时不会强制拉到前台
///    （microsoft/microsoft-ui-xaml#7595）。
///
/// 策略：先用标准 API，成功即立刻返回、零多余操作；被拦截时再临时 AttachThreadInput
/// 重试；若仍受高权限窗口或系统策略拦截，最后短暂置顶再立刻取消（不滞留 TOPMOST，
/// 不改全局系统参数，不模拟键盘输入）。
/// </summary>
internal static class WindowActivation
{
    private const int SW_SHOW = 5;
    private const int SW_RESTORE = 9;

    private static readonly IntPtr HWND_TOPMOST = new(-1);
    private static readonly IntPtr HWND_NOTOPMOST = new(-2);
    private const uint SWP_NOSIZE = 0x0001;
    private const uint SWP_NOMOVE = 0x0002;
    private const uint SWP_SHOWWINDOW = 0x0040;

    /// <summary>将指定顶层窗口可靠地恢复可见并带到当前前台。</summary>
    internal static void BringToFront(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero)
        {
            return;
        }

        if (IsIconic(hwnd))
        {
            ShowWindow(hwnd, SW_RESTORE);
        }
        else if (!IsWindowVisible(hwnd))
        {
            ShowWindow(hwnd, SW_SHOW);
        }

        // 1. 标准前台激活：上游已通过 AllowSetForegroundWindow 授权时一步到位
        if (SetForegroundWindow(hwnd) && GetForegroundWindow() == hwnd)
        {
            return;
        }

        var fg = GetForegroundWindow();
        if (fg == hwnd)
        {
            return;
        }

        // 2. Foreground Lock 兜底：把调用线程临时附加到当前前台窗口的输入线程，
        //    BringWindowToTop + SetForegroundWindow 后在 finally 立即分离。
        //    注意附加的是调用线程（curTid）而非目标窗口线程（targetTid），避免跨进程
        //    单实例唤醒时把已运行实例的 UI 线程绑定到第三方窗口线程上。
        if (fg != IntPtr.Zero)
        {
            var curTid = GetCurrentThreadId();
            var fgTid = GetWindowThreadProcessId(fg, out _);
            if (curTid != 0 && fgTid != 0 && curTid != fgTid
                && AttachThreadInput(curTid, fgTid, true))
            {
                try
                {
                    BringWindowToTop(hwnd);
                    SetForegroundWindow(hwnd);
                }
                finally
                {
                    AttachThreadInput(curTid, fgTid, false);
                }
            }
        }

        if (GetForegroundWindow() == hwnd)
        {
            return;
        }

        // 3. 最终视觉兜底：高权限前台窗口或系统策略仍拒绝焦点切换时，短暂置顶再立刻取消，
        //    保证窗口完整出现在普通窗口最前而不滞留 WS_EX_TOPMOST 样式。
        SetWindowPos(hwnd, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
        SetWindowPos(hwnd, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE | SWP_SHOWWINDOW);
    }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool IsIconic(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool IsWindowVisible(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetForegroundWindow(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr GetForegroundWindow();

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool BringWindowToTop(IntPtr hWnd);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint lpdwProcessId);

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern uint GetCurrentThreadId();

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool SetWindowPos(
        IntPtr hWnd, IntPtr hWndInsertAfter, int x, int y, int cx, int cy, uint uFlags);
}
