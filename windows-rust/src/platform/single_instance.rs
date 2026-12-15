//! 单实例保护：命名 Mutex 判定是否已有实例；已有则唤出对方窗口后退出。
//! 对应原 SingleInstance.cs。

#[cfg(windows)]
use windows::Win32::Foundation::HANDLE;

/// 单实例守卫。持有期间保证只有一个壳实例。
pub struct SingletonGuard {
    #[cfg(windows)]
    handle: HANDLE,
}

#[cfg(windows)]
impl Drop for SingletonGuard {
    fn drop(&mut self) {
        unsafe {
            use windows::Win32::System::Threading::ReleaseMutex;
            let _ = ReleaseMutex(self.handle);
            let _ = windows::Win32::Foundation::CloseHandle(self.handle);
        }
    }
}

/// 尝试获取单实例所有权。已有实例时返回 None（并把已运行实例唤到前台）。
pub fn acquire() -> Option<SingletonGuard> {
    #[cfg(windows)]
    {
        use windows::Win32::System::Threading::{CreateMutexW, WaitForSingleObject};
        use windows::Win32::Foundation::WAIT_OBJECT_0;
        use windows::core::w;
        unsafe {
            let name = w!("X-iTrader-Client-Shell-Singleton");
            let handle: HANDLE = CreateMutexW(None, true, name).ok()?;
            if WaitForSingleObject(handle, 0) != WAIT_OBJECT_0 {
                bring_existing_to_front();
                let _ = windows::Win32::Foundation::CloseHandle(handle);
                return None;
            }
            Some(SingletonGuard { handle })
        }
    }
    #[cfg(not(windows))]
    {
        // 本地开发（macOS）：不做单实例，返回守卫
        Some(SingletonGuard {})
    }
}

#[cfg(windows)]
fn bring_existing_to_front() {
    use windows::Win32::UI::WindowsAndMessaging::{FindWindowW, SetForegroundWindow, ShowWindow, SW_RESTORE};
    use windows::core::w;
    unsafe {
        let title = w!("iTrader 智能交易系统");
        if let Ok(hwnd) = FindWindowW(None, title) {
            let _ = ShowWindow(hwnd, SW_RESTORE);
            let _ = SetForegroundWindow(hwnd);
        }
    }
}
