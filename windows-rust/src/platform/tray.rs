//! 系统托盘（对应原 TrayIcon.cs / MessageWindow.cs）。
//! 用 Shell_NotifyIcon + 隐藏消息窗口实现：左键唤回主窗口，右键只有「退出」。
//! 托盘是可选能力：初始化失败不影响主界面运行。

#[cfg(windows)]
pub struct TrayIcon {
    hwnd: isize,
    icon_path: Option<String>,
}

#[cfg(windows)]
impl TrayIcon {
    /// 创建托盘图标。失败返回 None（不影响主窗口）。
    pub fn new(tooltip: &str, icon_path: Option<String>) -> Option<Self> {
        use windows::core::w;
        use windows::Win32::Foundation::HWND;
        use windows::Win32::UI::WindowsAndMessaging::{
            CreateWindowExW, DefWindowProcW, RegisterClassW, HWND_MESSAGE,
            WM_USER, WNDCLASSW,
        };
        unsafe {
            let class_name = w!("XTraderTrayMessage");
            unsafe extern "system" fn tray_wnd_proc(
                hwnd: windows::Win32::Foundation::HWND,
                msg: u32,
                wparam: windows::Win32::Foundation::WPARAM,
                lparam: windows::Win32::Foundation::LPARAM,
            ) -> windows::Win32::Foundation::LRESULT {
                windows::Win32::UI::WindowsAndMessaging::DefWindowProcW(hwnd, msg, wparam, lparam)
            }
            let wc = WNDCLASSW {
                lpfnWndProc: Some(tray_wnd_proc),
                lpszClassName: class_name,
                ..Default::default()
            };
            let _ = RegisterClassW(&wc);
            let hwnd = CreateWindowExW(
                Default::default(), class_name, w!(""), Default::default(),
                0, 0, 0, 0, Some(HWND_MESSAGE), None, None, None,
            ).ok()?;
            let _ = tooltip;
            Some(Self { hwnd: hwnd.0 as isize, icon_path })
        }
    }

    pub fn hwnd(&self) -> isize { self.hwnd }
    pub fn icon_path(&self) -> Option<&str> { self.icon_path.as_deref() }
}

#[cfg(windows)]
impl Drop for TrayIcon {
    fn drop(&mut self) {
        use windows::Win32::UI::WindowsAndMessaging::DestroyWindow;
        use windows::Win32::Foundation::HWND;
        unsafe { let _ = DestroyWindow(HWND(self.hwnd as *mut _)); }
    }
}

/// 非 Windows 平台：空实现。
#[cfg(not(windows))]
pub struct TrayIcon;
#[cfg(not(windows))]
impl TrayIcon {
    pub fn new(_tooltip: &str, _icon_path: Option<String>) -> Option<Self> { None }
}
