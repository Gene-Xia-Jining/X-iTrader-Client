// X-iTrader Windows 引导器（根级 X-iTrader.exe）。
//
// 用户日常双击的入口，每次启动都先过一遍运行环境：检测系统已有的 .NET Desktop
// Runtime 与 Windows App SDK 运行时，就绪则直接静默拉起 X-iTrader-Shell.exe
// （WinUI 壳）；缺则下载官方安装器、校验 sha256、提权静默安装，装完同样拉起壳。
// 这样用户永远只认一个入口，不必先单独跑一次安装器。
//
// 单文件、零第三方依赖：只用 Windows 系统 DLL（winhttp / bcrypt / advapi32 /
// shell32 / user32）。JSON 用手写的最小解析器（清单结构固定，够用即可）。
// 本机 macOS 无法编译，靠 CI（windows-latest，VS2022 MSVC）+ 真机验证。
//
// 编译（build-windows.ps1 内）：先用 rc.exe 把 setup.rc 的图标编成 setup.res，
// 再把 Setup.cpp 与 setup.res 一起交给 cl：
//   rc /nologo /I windows-winui\Assets /fo build\setup\setup.res windows-winui\setup\setup.rc
//   cl /nologo /utf-8 /EHsc /std:c++17 /O2 /MT /SUBSYSTEM:WINDOWS ^
//      /Fe:build\setup\X-iTrader.exe windows-winui\setup\Setup.cpp build\setup\setup.res ^
//      shell32.lib advapi32.lib winhttp.lib bcrypt.lib user32.lib gdi32.lib ole32.lib windowsapp.lib

#define WIN32_LEAN_AND_MEAN
// WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY 需要 >= Win8.1（0x0603）；目标机要求 Win10。
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
// C++/WinRT 依赖 <experimental/coroutine>（/await），VS2022 17.11+ 对新 STL 会报
// STL1011 弃用错误，靠这个宏静默；同时编译命令要带 /await。
#ifndef _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS
#define _SILENCE_EXPERIMENTAL_COROUTINE_DEPRECATION_WARNINGS
#endif
#include <windows.h>
#include <unknwn.h>   // C++/WinRT 需要 IUnknown（WIN32_LEAN_AND_MEAN 会省掉它）
#include <shellapi.h>
#include <tlhelp32.h>
#include <winhttp.h>
#include <bcrypt.h>
#include <objbase.h>

// C++/WinRT（Windows SDK 自带，用于检测已安装的 WASDK Framework MSIX 包）。
// 必须包含 Foundation.Collections.h：IIIterable 的 begin/end 定义在那里，
// 只包含 Foundation.h 时 range-for 会报 C3779/C3536/C2100。
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.Management.Deployment.h>

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cwchar>
#include <fstream>
#include <functional>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

#pragma comment(lib, "shell32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "winhttp.lib")
#pragma comment(lib, "bcrypt.lib")
#pragma comment(lib, "user32.lib")
// 进度窗用 GDI 自绘文字与进度条（FillRect / DrawTextW / SelectObject / GetStockObject / SetTextColor / SetBkMode），
// 这些符号在 gdi32 里，缺了会 LNK2019 unresolved external（0.7.88 CI 实测）。
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "windowsapp.lib")

namespace {

// 真正的客户端主程序（WinUI 壳）文件名。引导器自身是根级 X-iTrader.exe，
// 壳单独叫 X-iTrader-Shell.exe，避免与引导器同名（同目录不允许两个同名 exe）。
const wchar_t* const kShellExeName = L"X-iTrader-Shell.exe";

// ---------------- 通用字符串 / 路径工具 ----------------

std::wstring NarrowToWide(const std::string& s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), nullptr, 0);
    std::wstring w((size_t)n, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), (int)s.size(), w.data(), n);
    return w;
}

std::string WideToUtf8(const std::wstring& w) {
    if (w.empty()) return {};
    int n = WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), nullptr, 0, nullptr, nullptr);
    std::string s((size_t)n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), (int)w.size(), s.data(), n, nullptr, nullptr);
    return s;
}

std::wstring DirName(const std::wstring& path) {
    size_t p = path.find_last_of(L"\\/");
    return p == std::wstring::npos ? std::wstring() : path.substr(0, p);
}

std::wstring JoinPath(const std::wstring& dir, const std::wstring& name) {
    if (dir.empty()) return name;
    return dir + (dir.back() == L'\\' || dir.back() == L'/' ? L"" : L"\\") + name;
}

// 归一化目录参数：旧版壳（≤0.7.82）用 AppContext.BaseDirectory 拼 --root，路径尾分隔符
// 会把 \" 变成「反斜杠 + 字面引号」，CommandLineToArgvW 于是给出 "...X-iTrader-Client\"" ——
// 值里多一个尾引号且引号不闭合。这里同时剥掉尾部引号与分隔符，让旧壳也能升上来。
std::wstring TrimTrailingSeparators(const std::wstring& path) {
    std::wstring out = path;
    while (!out.empty() && (out.back() == L'"' || out.back() == L'\\' || out.back() == L'/')) {
        // "D:\" 是盘符根，不能再截
        if (out.size() == 3 && out[1] == L':') break;
        out.pop_back();
    }
    return out;
}

// 递归删除目录（跳过重解析点/符号链接，避免误删），用于清理下载安装件所在的临时目录。
// 非递归的 RemoveDirectoryW 删不掉含文件的目录，会每次安装泄漏 ~180MB 安装包。
void RemoveDirTree(const std::wstring& dir) {
    WIN32_FIND_DATAW fd{};
    std::wstring pattern = dir + L"\\*";
    HANDLE h = FindFirstFileW(pattern.c_str(), &fd);
    if (h != INVALID_HANDLE_VALUE) {
        do {
            if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
            std::wstring child = dir + L"\\" + fd.cFileName;
            if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
                if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) RemoveDirTree(child);
            } else {
                SetFileAttributesW(child.c_str(), FILE_ATTRIBUTE_NORMAL);
                DeleteFileW(child.c_str());
            }
        } while (FindNextFileW(h, &fd));
        FindClose(h);
    }
    RemoveDirectoryW(dir.c_str());
}

std::string Trim(const std::string& s) {
    size_t a = 0, b = s.size();
    while (a < b && std::isspace((unsigned char)s[a])) ++a;
    while (b > a && std::isspace((unsigned char)s[b - 1])) --b;
    return s.substr(a, b - a);
}

std::string Lower(std::string s) {
    std::transform(s.begin(), s.end(), s.begin(), [](unsigned char c) { return (char)std::tolower(c); });
    return s;
}

bool EqualsNoCase(const std::string& a, const std::string& b) { return Lower(a) == Lower(b); }

std::wstring ErrorText(DWORD code) {
    LPWSTR buf = nullptr;
    FormatMessageW(FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
                       FORMAT_MESSAGE_IGNORE_INSERTS,
                   nullptr, code, 0, (LPWSTR)&buf, 0, nullptr);
    std::wstring r = buf ? buf : L"";
    if (buf) LocalFree(buf);
    return r;
}

// 引导器现在日常静默（就绪即拉起壳、不弹窗），只在出错时弹框，所以标题用
// 「运行环境」而不是「运行环境安装」。
void ShowError(const std::wstring& msg) {
    MessageBoxW(nullptr, msg.c_str(), L"X-iTrader 运行环境", MB_ICONERROR | MB_OK);
}

// ---------------- 安装进度窗 ----------------
//
// 提权子进程要下载 ~180MB 运行时并静默安装，原本全程无界面：用户双击后只见一次
// UAC，然后几分钟毫无反馈，很容易以为卡死而强杀。这里给提权阶段一个置顶进度窗
// （自绘，不依赖 comctl32），显示当前子步骤与下载百分比，安装结束立即关闭。
//
// 窗口跑在独立线程的消息泵里，安装线程通过 progress::Set 更新文字与进度。
// 安装期间忽略关闭按钮（WM_CLOSE 返回 0），避免用户误关导致替换半途中断。
namespace progress {

CRITICAL_SECTION g_cs;
std::once_flag g_csOnce;
HWND g_hwnd = nullptr;
std::wstring g_status = L"正在准备运行环境…";
int g_percent = -1;  // -1 = 不确定（安装阶段没有可算的百分比）
/// 窗口是否仍可投递。Close() 之后安装线程仍可能调用 Set()，靠它在同一把锁下
/// 与句柄一起判定，避免往已销毁的窗口发消息。
bool g_alive = false;

const UINT kMsgForceClose = WM_APP + 1;

void EnsureCs() {
    // 安装线程与窗口线程都会进来，once_flag 保证只初始化一次
    std::call_once(g_csOnce, [] { InitializeCriticalSection(&g_cs); });
}

LRESULT CALLBACK WndProc(HWND h, UINT msg, WPARAM w, LPARAM l) {
    switch (msg) {
        case WM_CLOSE:
            return 0;  // 安装中不允许关闭
        case kMsgForceClose:
            DestroyWindow(h);
            return 0;
        case WM_DESTROY:
            // 必须退出消息泵：DestroyWindow 只销毁窗口，不结束循环，
            // 缺这句线程会带着 GetMessage 永久挂住。
            PostQuitMessage(0);
            return 0;
        case WM_PAINT: {
            PAINTSTRUCT ps{};
            HDC dc = BeginPaint(h, &ps);
            RECT rc{};
            GetClientRect(h, &rc);
            FillRect(dc, &rc, (HBRUSH)GetStockObject(WHITE_BRUSH));
            SetBkMode(dc, TRANSPARENT);
            HFONT font = (HFONT)GetStockObject(DEFAULT_GUI_FONT);
            HFONT old = (HFONT)SelectObject(dc, font);
            SetTextColor(dc, RGB(0x20, 0x20, 0x20));

            std::wstring status;
            int pct;
            EnterCriticalSection(&g_cs);
            status = g_status;
            pct = g_percent;
            LeaveCriticalSection(&g_cs);

            RECT tr{20, 20, rc.right - 20, 56};
            DrawTextW(dc, status.c_str(), -1, &tr,
                      DT_LEFT | DT_WORDBREAK | DT_END_ELLIPSIS);

            // 进度条：外框 + 内部填充；不确定时画成静态空槽（不冒充进度）
            const int barTop = rc.bottom - 40;
            RECT outer{20, barTop, rc.right - 20, barTop + 10};
            FillRect(dc, &outer, (HBRUSH)GetStockObject(LTGRAY_BRUSH));
            if (pct >= 0) {
                RECT inner = outer;
                inner.right = outer.left + (outer.right - outer.left) * pct / 100;
                FillRect(dc, &inner, (HBRUSH)GetStockObject(DKGRAY_BRUSH));
            }

            RECT pr{20, barTop + 16, rc.right - 20, barTop + 34};
            std::wstring ptext = pct >= 0 ? (std::to_wstring(pct) + L"%")
                                          : L"安装可能需要几分钟，请勿关闭";
            SetTextColor(dc, RGB(0x60, 0x60, 0x60));
            DrawTextW(dc, ptext.c_str(), -1, &pr, DT_LEFT | DT_SINGLELINE);

            SelectObject(dc, old);
            EndPaint(h, &ps);
            return 0;
        }
        case WM_ERASEBKGND:
            return 1;
    }
    return DefWindowProcW(h, msg, w, l);
}

void ThreadProc(HANDLE ready) {
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = WndProc;
    wc.hInstance = GetModuleHandleW(nullptr);
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    // 复用 exe 内嵌图标（资源 ID 1），任务栏与 Alt+Tab 都显示应用图标
    wc.hIcon = LoadIconW(wc.hInstance, MAKEINTRESOURCEW(1));
    wc.lpszClassName = L"XTraderSetupProgress";
    RegisterClassExW(&wc);

    const int w = 460, h = 160;
    const int x = (GetSystemMetrics(SM_CXSCREEN) - w) / 2;
    const int y = (GetSystemMetrics(SM_CYSCREEN) - h) / 2;
    HWND hw = CreateWindowExW(WS_EX_TOPMOST | WS_EX_APPWINDOW, wc.lpszClassName,
                              L"X-iTrader 运行环境", WS_POPUP | WS_CAPTION | WS_SYSMENU,
                              x, y, w, h, nullptr, nullptr, wc.hInstance, nullptr);
    if (!hw) {
        SetEvent(ready);
        return;
    }
    EnterCriticalSection(&g_cs);
    g_hwnd = hw;
    g_alive = true;
    LeaveCriticalSection(&g_cs);
    ShowWindow(hw, SW_SHOWNORMAL);
    UpdateWindow(hw);
    SetEvent(ready);

    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    // 消息泵退出：句柄即将失效，先让所有 Set() 停手
    EnterCriticalSection(&g_cs);
    g_alive = false;
    g_hwnd = nullptr;
    LeaveCriticalSection(&g_cs);
}

void Open() {
    EnsureCs();
    // ready 事件由窗口线程 SetEvent 后自行关闭：本线程若在超时/返回时抢先
    // CloseHandle，窗口线程随后的 SetEvent 就是对已释放句柄操作。
    HANDLE ready = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!ready) return;
    std::thread([ready] {
        ThreadProc(ready);
        CloseHandle(ready);
    }).detach();
    // 等窗口真正创建完再继续，避免第一批状态更新落到空句柄上（超时则照常继续，
    // 只是前几条进度文字可能丢，不影响安装）
    WaitForSingleObject(ready, 5000);
}

void Set(const std::wstring& text, int percent = -1) {
    EnsureCs();
    EnterCriticalSection(&g_cs);
    g_status = text;
    g_percent = percent;
    bool canPost = g_alive;
    HWND hw = g_hwnd;
    LeaveCriticalSection(&g_cs);
    // 只标脏、不等重绘：下载回调每 64KB 触发一次（180MB 约 2800 次），
    // 用 UpdateWindow 跨线程同步重绘会把下载速度拖垮。窗口跑在独立消息泵里，
    // 安装线程阻塞时它照样能重绘。
    if (canPost && hw) InvalidateRect(hw, nullptr, FALSE);
}

void Close() {
    EnsureCs();
    EnterCriticalSection(&g_cs);
    g_alive = false;
    HWND hw = g_hwnd;
    LeaveCriticalSection(&g_cs);
    if (hw) PostMessageW(hw, kMsgForceClose, 0, 0);
}

/// RAII：无论从哪条路径返回（成功 / 校验失败 / 抛异常），进度窗都会关掉。
struct Guard {
    Guard() { Open(); }
    ~Guard() { Close(); }
    Guard(const Guard&) = delete;
    Guard& operator=(const Guard&) = delete;
};

}  // namespace progress

// ---------------- 最小 JSON 解析（清单结构固定，够用即可） ----------------
//
// 只实现：对象/数组/字符串/数字/bool/null 的解析，按 key 取子值。
// 不做完整 JSON 校验——清单与微软 metadata 都是可信来源，解析失败即按缺失处理。
struct JVal {
    enum Kind { Null, Bool, Num, Str, Obj, Arr } kind = Null;
    std::string str;                 // Str 的值
    double num = 0;                  // Num 的值
    std::vector<std::pair<std::string, JVal>> obj;  // Obj 的成员
    std::vector<JVal> arr;           // Arr 的元素

    const JVal* Get(const std::string& key) const {
        if (kind != Obj) return nullptr;
        for (auto& kv : obj) if (kv.first == key) return &kv.second;
        return nullptr;
    }
    std::string AsStr(const std::string& def = "") const { return kind == Str ? str : def; }
    long long AsInt(long long def = 0) const { return kind == Num ? (long long)num : def; }
    bool AsBool(bool def = false) const { return kind == Bool ? num != 0 : def; }
};

class JsonParser {
public:
    explicit JsonParser(const std::string& text) : s_(text) {}

    JVal Parse() {
        SkipSpace();
        JVal v = ParseValue();
        return v;
    }

private:
    const std::string& s_;
    size_t i_ = 0;

    void SkipSpace() {
        while (i_ < s_.size() && std::isspace((unsigned char)s_[i_])) ++i_;
    }
    bool Eat(char c) { SkipSpace(); if (i_ < s_.size() && s_[i_] == c) { ++i_; return true; } return false; }

    JVal ParseValue() {
        SkipSpace();
        if (i_ >= s_.size()) return {};
        char c = s_[i_];
        if (c == '{') return ParseObject();
        if (c == '[') return ParseArray();
        if (c == '"') { JVal v; v.kind = JVal::Str; v.str = ParseString(); return v; }
        if (c == 't' || c == 'f') return ParseBool();
        if (c == 'n') { i_ += 4; return {}; }
        return ParseNumber();
    }

    JVal ParseObject() {
        JVal v; v.kind = JVal::Obj;
        ++i_;  // {
        SkipSpace();
        if (i_ < s_.size() && s_[i_] == '}') { ++i_; return v; }
        while (i_ < s_.size()) {
            SkipSpace();
            std::string key = ParseString();
            Eat(':');
            JVal val = ParseValue();
            v.obj.emplace_back(key, std::move(val));
            SkipSpace();
            if (i_ < s_.size() && s_[i_] == ',') { ++i_; continue; }
            if (i_ < s_.size() && s_[i_] == '}') { ++i_; break; }
            break;
        }
        return v;
    }

    JVal ParseArray() {
        JVal v; v.kind = JVal::Arr;
        ++i_;  // [
        SkipSpace();
        if (i_ < s_.size() && s_[i_] == ']') { ++i_; return v; }
        while (i_ < s_.size()) {
            v.arr.push_back(ParseValue());
            SkipSpace();
            if (i_ < s_.size() && s_[i_] == ',') { ++i_; continue; }
            if (i_ < s_.size() && s_[i_] == ']') { ++i_; break; }
            break;
        }
        return v;
    }

    std::string ParseString() {
        SkipSpace();
        std::string out;
        if (i_ >= s_.size() || s_[i_] != '"') return out;
        ++i_;
        while (i_ < s_.size()) {
            char c = s_[i_++];
            if (c == '"') break;
            if (c == '\\' && i_ < s_.size()) {
                char e = s_[i_++];
                switch (e) {
                    case '"': out += '"'; break;
                    case '\\': out += '\\'; break;
                    case '/': out += '/'; break;
                    case 'b': out += '\b'; break;
                    case 'f': out += '\f'; break;
                    case 'n': out += '\n'; break;
                    case 'r': out += '\r'; break;
                    case 't': out += '\t'; break;
                    case 'u': {  // \uXXXX -> UTF-8（只处理 BMP，够用）
                        if (i_ + 4 <= s_.size()) {
                            unsigned cp = 0;
                            for (int k = 0; k < 4; ++k) {
                                char h = s_[i_++];
                                cp <<= 4;
                                cp += (h >= '0' && h <= '9') ? (unsigned)(h - '0')
                                      : (h >= 'a' && h <= 'f') ? (unsigned)(h - 'a' + 10)
                                      : (h >= 'A' && h <= 'F') ? (unsigned)(h - 'A' + 10) : 0;
                            }
                            if (cp < 0x80) out += (char)cp;
                            else if (cp < 0x800) { out += (char)(0xC0 | (cp >> 6)); out += (char)(0x80 | (cp & 0x3F)); }
                            else { out += (char)(0xE0 | (cp >> 12)); out += (char)(0x80 | ((cp >> 6) & 0x3F)); out += (char)(0x80 | (cp & 0x3F)); }
                        }
                        break;
                    }
                    default: out += e; break;
                }
            } else {
                out += c;
            }
        }
        return out;
    }

    JVal ParseBool() {
        JVal v; v.kind = JVal::Bool;
        if (i_ + 4 <= s_.size() && s_.compare(i_, 4, "true") == 0) { v.num = 1; i_ += 4; }
        else { v.num = 0; i_ += std::min<size_t>(5, s_.size() - i_); }
        return v;
    }

    JVal ParseNumber() {
        JVal v; v.kind = JVal::Num;
        size_t start = i_;
        while (i_ < s_.size() && (std::isdigit((unsigned char)s_[i_]) || s_[i_] == '.' ||
               s_[i_] == '-' || s_[i_] == '+' || s_[i_] == 'e' || s_[i_] == 'E')) ++i_;
        v.num = std::strtod(s_.substr(start, i_ - start).c_str(), nullptr);
        return v;
    }
};

// ---------------- 文件读取（去 UTF-8 BOM） ----------------

bool ReadFileUtf8(const std::wstring& path, std::string& out) {
    // MSVC 的 basic_ifstream 有 wchar_t* 重载，但传 .c_str() 更明确、可移植。
    std::ifstream f(path.c_str(), std::ios::binary);
    if (!f) return false;
    std::ostringstream ss;
    ss << f.rdbuf();
    out = ss.str();
    if (out.size() >= 3 && (unsigned char)out[0] == 0xEF &&
        (unsigned char)out[1] == 0xBB && (unsigned char)out[2] == 0xBF) {
        out.erase(0, 3);
    }
    return true;
}

// ---------------- 版本比较 ----------------
// 把 "8.0.20" / "2.5.1.0" 解析成最多 4 段，解析失败返回 false。
bool ParseVersion(const std::string& text, int out[4]) {
    out[0] = out[1] = out[2] = out[3] = 0;
    if (text.empty()) return false;
    size_t start = 0; int part = 0;
    while (start < text.size() && part < 4) {
        size_t p = text.find('.', start);
        std::string seg = text.substr(start, p == std::string::npos ? std::string::npos : p - start);
        if (seg.empty() || !std::all_of(seg.begin(), seg.end(), [](unsigned char c) { return std::isdigit(c); }))
            return false;
        out[part++] = std::atoi(seg.c_str());
        if (p == std::string::npos) break;
        start = p + 1;
    }
    return true;
}
int CmpVersion(const int a[4], const int b[4]) {
    for (int i = 0; i < 4; ++i) if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
    return 0;
}

// ---------------- 检测 .NET Desktop Runtime ----------------
//
// 三条证据任一成立即通过，避免单一来源误判（曾出现「装完仍报未检测到」）：
//   1. 注册表：官方 windowsdesktop-runtime 安装器会写
//      HKLM\SOFTWARE\WOW6432Node\dotnet\Setup\InstalledVersions\x64\sharedhost
//      与 ...\x64\sdk 下的 Version 值；这是「装上了」最直接的证据，不依赖 PATH。
//      用 32 位视图（KEY_WOW64_32KEY）读，否则 64 位进程读不到 WOW6432Node 下的项。
//   2. 目录探测：标准安装位置（系统级 Program Files\dotnet、用户级
//      %LOCALAPPDATA%\Microsoft\dotnet）下的 shared\Microsoft.WindowsDesktop.App\<版本>。
//   3. `dotnet --list-runtimes` 输出里的 Microsoft.WindowsDesktop.App <x.y.z>。
// 前两条是新增的兜底：用户级安装或 PATH 未生效时，旧实现只看第 3 条会漏判。
namespace {

// 把版本名（如 8.0.20 / 8.0.20-preview.1）与最低要求比较。
// 只取开头的「数字.数字.数字[.数字]」部分——注册表值或目录名可能带后缀，
// ParseVersion 遇到非数字段会整段判失败，这里先截断再解析。
bool VersionDirMeets(const std::wstring& dirName, const int minV[4]) {
    std::string s = WideToUtf8(dirName);
    size_t end = 0;
    while (end < s.size() && (std::isdigit((unsigned char)s[end]) || s[end] == '.')) ++end;
    std::string numeric = s.substr(0, end);
    while (!numeric.empty() && numeric.back() == '.') numeric.pop_back();
    int v[4];
    if (!ParseVersion(numeric, v)) return false;
    return CmpVersion(v, minV) >= 0;
}

// 注册表：读 HKLM\SOFTWARE\dotnet\Setup\InstalledVersions\x64\{sharedhost,sdk}
// 的 Version 值（REG_SZ，形如 8.0.20）。任一项 >= 最低要求即返回 true。
// 提权子进程能读；非提权进程读 HKLM 的读取权限通常也有。
bool DotnetFromRegistry(const int minV[4]) {
    struct { const wchar_t* sub; } keys[] = {
        { L"SOFTWARE\\dotnet\\Setup\\InstalledVersions\\x64\\sharedhost" },
        { L"SOFTWARE\\dotnet\\Setup\\InstalledVersions\\x64\\sdk" },
    };
    for (auto& k : keys) {
        HKEY hKey = nullptr;
        // KEY_WOW64_32KEY：32 位视图能读到 WOW6432Node 下的项（64 位进程默认读 64 位视图）
        if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, k.sub, 0,
                          KEY_READ | KEY_WOW64_32KEY, &hKey) != ERROR_SUCCESS) {
            // 再试 64 位视图（某些机器/安装方式写在 64 位视图下）
            if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, k.sub, 0, KEY_READ, &hKey) != ERROR_SUCCESS)
                continue;
        }
        wchar_t buf[256] = {};
        DWORD size = sizeof(buf) - sizeof(wchar_t);
        DWORD type = 0;
        LONG rc = RegQueryValueExW(hKey, L"Version", nullptr, &type,
                                   reinterpret_cast<LPBYTE>(buf), &size);
        RegCloseKey(hKey);
        if (rc != ERROR_SUCCESS || (type != REG_SZ && type != REG_EXPAND_SZ)) continue;
        // size 含结尾 NUL，按实际字符数构造（去掉 NUL），否则版本解析会被尾字符干扰
        std::wstring ver(buf, size / sizeof(wchar_t));
        while (!ver.empty() && ver.back() == L'\0') ver.pop_back();
        if (VersionDirMeets(ver, minV)) return true;
    }
    return false;
}

// 目录探测：在候选 dotnet 根下找 shared\Microsoft.WindowsDesktop.App\<版本>。
// 版本目录名 >= 最低要求即通过。候选根：
//   %ProgramFiles%\dotnet（系统级）、%ProgramFiles(x86)%\dotnet（32 位安装）、
//   %LOCALAPPDATA%\Microsoft\dotnet（用户级安装）。
bool DotnetFromInstallDir(const int minV[4]) {
    std::vector<std::wstring> roots;
    for (const wchar_t* env : { L"ProgramFiles", L"ProgramFiles(x86)" }) {
        wchar_t buf[MAX_PATH] = {};
        DWORD n = GetEnvironmentVariableW(env, buf, MAX_PATH);
        if (n > 0 && n < MAX_PATH) roots.push_back(std::wstring(buf) + L"\\dotnet");
    }
    wchar_t localApp[MAX_PATH] = {};
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH);
    if (n > 0 && n < MAX_PATH) roots.push_back(std::wstring(localApp) + L"\\Microsoft\\dotnet");

    for (auto& root : roots) {
        std::wstring shared = root + L"\\shared\\Microsoft.WindowsDesktop.App";
        if (GetFileAttributesW(shared.c_str()) == INVALID_FILE_ATTRIBUTES) continue;
        WIN32_FIND_DATAW fd{};
        std::wstring pattern = shared + L"\\*";
        HANDLE h = FindFirstFileW(pattern.c_str(), &fd);
        if (h == INVALID_HANDLE_VALUE) continue;
        bool found = false;
        do {
            if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
            if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
            if (VersionDirMeets(fd.cFileName, minV)) { found = true; break; }
        } while (FindNextFileW(h, &fd));
        FindClose(h);
        if (found) return true;
    }
    return false;
}

}  // namespace

// 失败时把诊断信息（各来源的结论）带出去，方便定位「装完仍报未检测到」。
bool HasDotnetDesktop(const std::string& minimum) {
    int minV[4]; if (!ParseVersion(minimum, minV)) return false;

    // 1. 注册表（最直接：安装器写入的记录）
    if (DotnetFromRegistry(minV)) return true;
    // 2. 标准安装目录下的 shared\Microsoft.WindowsDesktop.App\<版本>
    if (DotnetFromInstallDir(minV)) return true;

    // 3. dotnet --list-runtimes 输出
    // 优先用标准安装位置的绝对路径 dotnet.exe，找不到再回退裸名搜索。
    // 直接用裸名会让 CreateProcessW 先搜当前目录——提权后的子进程若被解压到
    // 含恶意 dotnet.exe 的目录，就会以管理员身份执行它。
    std::wstring dotnetPath;
    for (const wchar_t* env : { L"ProgramFiles", L"ProgramFiles(x86)" }) {
        wchar_t root[MAX_PATH] = {};
        DWORD n = GetEnvironmentVariableW(env, root, MAX_PATH);
        if (n > 0 && n < MAX_PATH) {
            std::wstring cand = std::wstring(root) + L"\\dotnet\\dotnet.exe";
            if (GetFileAttributesW(cand.c_str()) != INVALID_FILE_ATTRIBUTES) { dotnetPath = cand; break; }
        }
    }
    if (dotnetPath.empty()) {
        // 用户级安装位置兜底（%LOCALAPPDATA%\Microsoft\dotnet\dotnet.exe）
        wchar_t localApp[MAX_PATH] = {};
        DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH);
        if (n > 0 && n < MAX_PATH) {
            std::wstring cand = std::wstring(localApp) + L"\\Microsoft\\dotnet\\dotnet.exe";
            if (GetFileAttributesW(cand.c_str()) != INVALID_FILE_ATTRIBUTES) dotnetPath = cand;
        }
    }
    std::wstring cmd = dotnetPath.empty() ? L"dotnet.exe --list-runtimes"
                                          : L"\"" + dotnetPath + L"\" --list-runtimes";

    // CreateProcess 管道接 stdout；stderr 指向 NUL；CREATE_NO_WINDOW 避免黑窗。
    HANDLE hOutR = nullptr, hOutW = nullptr;
    SECURITY_ATTRIBUTES sa{}; sa.nLength = sizeof(sa); sa.bInheritHandle = TRUE;
    if (!CreatePipe(&hOutR, &hOutW, &sa, 0)) return false;
    SetHandleInformation(hOutR, HANDLE_FLAG_INHERIT, 0);

    STARTUPINFOW si{}; si.cb = sizeof(si);
    si.dwFlags = STARTF_USESTDHANDLES | STARTF_USESHOWWINDOW;
    si.hStdOutput = hOutW;
    si.wShowWindow = SW_HIDE;
    HANDLE nul = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                             &sa, OPEN_EXISTING, 0, nullptr);
    si.hStdError = nul; si.hStdInput = nul;

    PROCESS_INFORMATION pi{};
    std::vector<wchar_t> buf(cmd.begin(), cmd.end()); buf.push_back(L'\0');
    BOOL ok = CreateProcessW(dotnetPath.empty() ? nullptr : dotnetPath.c_str(), buf.data(),
                             nullptr, nullptr, TRUE, CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi);
    CloseHandle(hOutW);
    if (!ok) { CloseHandle(hOutR); if (nul) CloseHandle(nul); return false; }

    std::string output;
    char chunk[4096]; DWORD read = 0;
    while (ReadFile(hOutR, chunk, sizeof(chunk), &read, nullptr) && read > 0)
        output.append(chunk, read);
    WaitForSingleObject(pi.hProcess, 15000);  // 防 dotnet 卡死
    CloseHandle(pi.hProcess); CloseHandle(pi.hThread);
    CloseHandle(hOutR); if (nul) CloseHandle(nul);

    // 逐行匹配 Microsoft.WindowsDesktop.App <3段版本>
    std::istringstream lines(output);
    std::string line;
    const std::string key = "Microsoft.WindowsDesktop.App";
    while (std::getline(lines, line)) {
        size_t pos = line.find(key);
        if (pos == std::string::npos) continue;
        size_t p = pos + key.size();
        while (p < line.size() && std::isspace((unsigned char)line[p])) ++p;
        size_t vs = p;
        int dots = 0;
        while (p < line.size() && (std::isdigit((unsigned char)line[p]) || line[p] == '.')) {
            if (line[p] == '.') ++dots;
            ++p;
        }
        if (dots != 2) continue;  // 恰好 3 段（复刻原正则 \d+\.\d+\.\d+）
        int v[4];
        if (!ParseVersion(line.substr(vs, p - vs), v)) continue;
        if (CmpVersion(v, minV) >= 0) return true;
    }
    return false;
}

// ---------------- 检测 WASDK Framework 包（C++/WinRT PackageManager） ----------------
//
// 遍历当前用户已注册的 Appx/MSIX 包（与 PowerShell 版 Get-AppxPackage 语义等价），
// 找 Name 等于前缀或前缀+"-..." 的包，要求版本 major.minor 与最低要求一致且 >= 最低值。
// 用 C++/WinRT 头（Windows SDK 自带，无需 NuGet 包）；链接 windowsapp.lib。
//
// 关键：必须用 FindPackagesForUser(L"")（userSecurityId 空串 = 当前用户），
// 不能用无参 FindPackages()——后者查所有用户的包，API 要求管理员权限，非提权会
// 抛 AccessDeniedException，导致检测恒 false、每次启动都误弹 UAC。
//
// 兜底：提权子进程以管理员身份运行，若包装在「另一个用户」名下（常见于
// 用户自己装、UAC 提权到管理员账户），FindPackagesForUser("") 会漏掉。
// 此时改查机器级注册表 HKLM\SOFTWARE\Microsoft\WindowsAppRuntime\InstalledVersions
// 下安装器写入的版本记录，任一命中即通过。
//
// 顺序很关键：先查 MSIX 包（真实可用的证据），包查不到才查注册表。
// 反过来会让「注册表有残留、包实际不可用」被误判为就绪。
namespace {

// 从 HKLM 的 WindowsAppRuntime 注册表项里找 >= minimum 的框架版本。
// 安装器（WindowsAppRuntimeInstall）在
//   HKLM\SOFTWARE\Microsoft\WindowsAppRuntime\InstalledVersions\<版本>
// 下写子键，子键名即版本号（也可能再下钻一层 major\minor\build）。
bool WasdkFromRegistry(const int minV[4]) {
    HKEY hKey = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\WindowsAppRuntime\\InstalledVersions",
                      0, KEY_READ, &hKey) != ERROR_SUCCESS) {
        return false;
    }
    bool found = false;
    wchar_t sub[256] = {};
    DWORD idx = 0;
    for (;;) {
        // lpcchName 是「字符数」（不含结尾 NUL），留 1 位给 NUL
        DWORD subLen = (DWORD)(sizeof(sub) / sizeof(wchar_t) - 1);
        if (RegEnumKeyExW(hKey, idx++, sub, &subLen, nullptr, nullptr, nullptr, nullptr) != ERROR_SUCCESS) break;
        if (VersionDirMeets(sub, minV)) { found = true; break; }
        // 再下钻一层（major\minor\build 布局）
        HKEY hSub = nullptr;
        if (RegOpenKeyExW(hKey, sub, 0, KEY_READ, &hSub) != ERROR_SUCCESS) continue;
        wchar_t sub2[256] = {};
        DWORD idx2 = 0;
        for (;;) {
            DWORD subLen2 = (DWORD)(sizeof(sub2) / sizeof(wchar_t) - 1);
            if (RegEnumKeyExW(hSub, idx2++, sub2, &subLen2, nullptr, nullptr, nullptr, nullptr) != ERROR_SUCCESS) break;
            std::wstring joined = std::wstring(sub) + L"." + sub2;
            if (VersionDirMeets(joined, minV)) { found = true; break; }
        }
        RegCloseKey(hSub);
        if (found) break;
    }
    RegCloseKey(hKey);
    return found;
}

}  // namespace

bool HasWasdkRuntime(const std::string& prefix, const std::string& minimum) {
    int minV[4]; if (!ParseVersion(minimum, minV)) return false;

    // 包名匹配：前缀命中，或「是 WindowsAppRuntime 框架包但名字形态不同」。
    //
    // 前缀来自清单（frameworkPackagePrefix，如 Microsoft.WindowsAppRuntime.2），
    // 但实际包名不止这一种形态：
    //   - 稳定版：Microsoft.WindowsAppRuntime.2
    //   - 实验版：Microsoft.WindowsAppRuntime.2-experimental10
    //   - 旧版本：Microsoft.WindowsAppRuntime.1.5
    // 所以除了前缀匹配，再兜一层「名字里含 WindowsAppRuntime、但不是 Main /
    // Singleton / DDLM 那几个非框架包」。后者是运行时套装里的其它组件，
    // 装不全时不该被当成框架包已就绪。
    auto nameMatches = [&](const std::wstring& name) {
        std::string n = Lower(WideToUtf8(name));
        std::string prefixLower = Lower(prefix);
        if ((n == prefixLower) ||
            (n.size() > prefixLower.size() &&
             n.compare(0, prefixLower.size(), prefixLower) == 0 &&
             (n[prefixLower.size()] == '-' || n[prefixLower.size()] == '.'))) {
            return true;
        }
        // 兜底：含 WindowsAppRuntime 的框架包，排除非框架组件
        if (n.find("windowsappruntime") == std::string::npos) return false;
        if (n.find("windowsappruntime.main") != std::string::npos) return false;      // Main
        if (n.find("windowsappruntime.singleton") != std::string::npos) return false; // Singleton
        if (n.find("winappruntime.ddlm") != std::string::npos) return false;          // DDLM
        if (n.find("windowsappruntime.insights") != std::string::npos) return false;  // Insights
        if (n.find("windowsappruntimeinstall") != std::string::npos) return false;    // 安装器自身
        return true;
    };
    auto versionOk = [&](const winrt::Windows::ApplicationModel::PackageVersion& v) {
        int ver[4] = { (int)v.Major, (int)v.Minor, (int)v.Build, (int)v.Revision };
        // 只要求「同 major 且 >= 最低版本」，不要求 minor 精确相等。
        //
        // 原因：Windows App SDK 的框架包版本号与发布线不是一一对应的。
        // 包名里的数字是「发布主版本」（如 Microsoft.WindowsAppRuntime.2），
        // 而包版本可以是 2.3.x / 2.5.x 等。硬要求 minor == 5 会在装了
        // 合法 2.x 框架包的机器上误判为未安装（实测踩到）。
        // bootstrapper 按 major.minor 匹配是它自己的事；这里只要确认「有可用的
        // 2.x 框架包且不低于最低要求」，把判断权交给 bootstrapper 的初始化结果。
        return ver[0] == minV[0] && CmpVersion(ver, minV) >= 0;
    };

    using namespace winrt;
    using namespace winrt::Windows::ApplicationModel;
    using namespace winrt::Windows::Management::Deployment;

    // 1. 当前用户已注册的包（主证据：包真实可加载）
    try {
        PackageManager pm;
        for (auto const& pkg : pm.FindPackagesForUser(winrt::hstring(L""))) {
            if (nameMatches(pkg.Id().Name().c_str()) && versionOk(pkg.Id().Version())) return true;
        }
    } catch (...) {
        // 枚举失败（权限/COM 异常）不算结论，继续走后续来源
    }

    // 2. 所有用户的包（含系统级 provision 的结果）。这一步需要管理员权限，
    //    非提权会抛 AccessDeniedException——catch 掉即可，非提权时第 1 步已覆盖。
    //
    //    为什么需要它：WindowsAppRuntimeInstall 提权运行时走的是
    //    ProvisionPackageForAllUsersAsync（系统级 provision）。provision 只保证
    //    包对「今后登录的用户」生效，对**安装前就已登录**的当前用户不一定立刻
    //    注册到其名下，此时第 1 步的 FindPackagesForUser("") 查不到，而包里确实
    //    已经装好了。提权子进程正好有权限查全用户，用它兜住这种情况。
    try {
        PackageManager pm;
        for (auto const& pkg : pm.FindPackages()) {
            if (nameMatches(pkg.Id().Name().c_str()) && versionOk(pkg.Id().Version())) return true;
        }
    } catch (...) {
        // 非提权（或系统策略限制）时查不了全用户，继续走注册表兜底
    }

    // 3. 机器级注册表兜底（跨用户可见）
    return WasdkFromRegistry(minV);
}

// 把 WASDK 检测的每条来源结果写进诊断日志，便于真机定位「装完仍检测不到」。
// 只在失败路径调用：正常启动不该为诊断付 IO 代价。
std::wstring WasdkDiagnostics(const std::string& prefix, const std::string& minimum) {
    int minV[4] = { 0, 0, 0, 0 };
    ParseVersion(minimum, minV);
    std::ostringstream out;
    out << "=== WASDK 检测诊断 ===\r\n";
    out << "要求: prefix=" << prefix << " minimum=" << minimum << "\r\n";

    using namespace winrt;
    using namespace winrt::Windows::ApplicationModel;
    using namespace winrt::Windows::Management::Deployment;

    // 当前用户的所有 Appx 包（不限前缀），供人工核对实际包名
    try {
        PackageManager pm;
        out << "\r\n[当前用户 Appx 包]\r\n";
        int n = 0;
        for (auto const& pkg : pm.FindPackagesForUser(winrt::hstring(L""))) {
            auto id = pkg.Id();
            std::wstring name = id.Name().c_str();
            std::string nameLower = Lower(WideToUtf8(name));
            // 只列可能相关的（含 WindowsAppRuntime / WinAppRuntime），避免刷屏
            if (nameLower.find("windowsappruntime") == std::string::npos &&
                nameLower.find("winappruntime") == std::string::npos) continue;
            auto v = id.Version();
            out << "  " << WideToUtf8(name) << "  "
                << v.Major << "." << v.Minor << "." << v.Build << "." << v.Revision
                << "\r\n";
            ++n;
        }
        out << "  合计 " << n << " 个相关包\r\n";
    } catch (const winrt::hresult_error& e) {
        // C++/WinRT 的异常不继承 std::exception，必须单独 catch
        out << "  枚举失败: HRESULT 0x" << std::hex << (uint32_t)e.code() << std::dec
            << " " << WideToUtf8(std::wstring(e.message())) << "\r\n";
    } catch (...) {
        out << "  枚举失败: 未知异常\r\n";
    }

    // 全用户包（提权时才拿得到）
    try {
        PackageManager pm;
        out << "\r\n[全用户 Appx 包]\r\n";
        int n = 0;
        for (auto const& pkg : pm.FindPackages()) {
            auto id = pkg.Id();
            std::wstring name = id.Name().c_str();
            std::string nameLower = Lower(WideToUtf8(name));
            if (nameLower.find("windowsappruntime") == std::string::npos &&
                nameLower.find("winappruntime") == std::string::npos) continue;
            auto v = id.Version();
            out << "  " << WideToUtf8(name) << "  "
                << v.Major << "." << v.Minor << "." << v.Build << "." << v.Revision
                << "\r\n";
            ++n;
        }
        out << "  合计 " << n << " 个相关包\r\n";
    } catch (...) {
        out << "  枚举失败（多半是没提权）\r\n";
    }

    // 注册表
    out << "\r\n[注册表 HKLM\\SOFTWARE\\Microsoft\\WindowsAppRuntime\\InstalledVersions]\r\n";
    HKEY hKey = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE,
                      L"SOFTWARE\\Microsoft\\WindowsAppRuntime\\InstalledVersions",
                      0, KEY_READ, &hKey) == ERROR_SUCCESS) {
        wchar_t sub[256] = {};
        DWORD idx = 0;
        int n = 0;
        for (;;) {
            DWORD subLen = (DWORD)(sizeof(sub) / sizeof(wchar_t) - 1);
            if (RegEnumKeyExW(hKey, idx++, sub, &subLen, nullptr, nullptr, nullptr, nullptr) != ERROR_SUCCESS) break;
            out << "  " << WideToUtf8(sub) << "\r\n";
            ++n;
        }
        RegCloseKey(hKey);
        if (n == 0) out << "  （空）\r\n";
    } else {
        out << "  打不开该键\r\n";
    }

    return NarrowToWide(out.str());
}

// ---------------- HTTP 下载（WinHTTP，跟随重定向，TLS1.2+） ----------------

struct HttpResult { bool ok = false; std::string body; std::wstring error; };

// 下载进度回调（下载到文件时可选）。参数为已收字节与总字节（总字节未知时为 0）。
// 用 std::function 而非函数指针：调用方需要捕获运行时名称来拼进度文字。
using DownloadProgressFn = std::function<void(long long received, long long total)>;

HttpResult HttpGet(const std::wstring& url, bool toFile, const std::wstring& file,
                   DownloadProgressFn onProgress = nullptr) {
    HttpResult res;
    // 用足够的 buffer 让 WinHttpCrackUrl 填出 host + path（path 不能为 null，
    // 否则 WinHttpOpenRequest 拿不到请求路径）。
    wchar_t hostBuf[512] = {}, pathBuf[4096] = {};
    URL_COMPONENTS uc{}; uc.dwStructSize = sizeof(uc);
    uc.lpszHostName = hostBuf; uc.dwHostNameLength = _countof(hostBuf);
    uc.lpszUrlPath = pathBuf;  uc.dwUrlPathLength = _countof(pathBuf);
    if (!WinHttpCrackUrl(url.c_str(), (DWORD)url.size(), 0, &uc)) {
        res.error = L"无法解析下载地址";
        return res;
    }
    std::wstring host(hostBuf, uc.dwHostNameLength);
    HINTERNET session = WinHttpOpen(L"X-iTrader-Setup/1.0",
                                    WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
                                    WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0);
    if (!session) { res.error = L"网络初始化失败"; return res; }
    // 自动跟随重定向（aka.ms 等会 301 到微软 CDN）
    DWORD policy = WINHTTP_OPTION_REDIRECT_POLICY_ALWAYS;
    WinHttpSetOption(session, WINHTTP_OPTION_REDIRECT_POLICY, &policy, sizeof(policy));
    // TLS 1.2（0x800）/ TLS 1.3（0x2000）
    // TLS 1.2 必有；TLS 1.3 宏只在较新 SDK 的 winhttp.h 里，老 SDK 编译会找不到，
    // 用 #ifdef 保护（Windows 10 不支持 TLS1.3，设了也没用，但保留无害）。
    DWORD tls = WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_2;
#ifdef WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3
    tls |= WINHTTP_FLAG_SECURE_PROTOCOL_TLS1_3;
#endif
    // 设置失败不致命（系统默认协议仍含 TLS 1.2）；忽略返回值但不影响后续连接。
    WinHttpSetOption(session, WINHTTP_OPTION_SECURE_PROTOCOLS, &tls, sizeof(tls));
    WinHttpSetTimeouts(session, 15000, 15000, 30000, 120000);

    HINTERNET connect = WinHttpConnect(session, host.c_str(), uc.nPort, 0);
    if (!connect) { res.error = L"无法连接下载服务器"; WinHttpCloseHandle(session); return res; }
    HINTERNET request = WinHttpOpenRequest(connect, L"GET", uc.lpszUrlPath, nullptr,
                                           WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES,
                                           (uc.nScheme == INTERNET_SCHEME_HTTPS) ? WINHTTP_FLAG_SECURE : 0);
    if (!request) { res.error = L"无法创建下载请求"; WinHttpCloseHandle(connect); WinHttpCloseHandle(session); return res; }
    if (!WinHttpSendRequest(request, WINHTTP_NO_ADDITIONAL_HEADERS, 0,
                            WINHTTP_NO_REQUEST_DATA, 0, 0, 0) ||
        !WinHttpReceiveResponse(request, nullptr)) {
        res.error = L"下载请求失败"; WinHttpCloseHandle(request); WinHttpCloseHandle(connect); WinHttpCloseHandle(session); return res;
    }
    DWORD status = 0, len = sizeof(status);
    WinHttpQueryHeaders(request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
                        WINHTTP_HEADER_NAME_BY_INDEX, &status, &len, WINHTTP_NO_HEADER_INDEX);
    if (status != 200) {
        res.error = L"下载失败，HTTP 状态码 " + std::to_wstring(status);
        WinHttpCloseHandle(request); WinHttpCloseHandle(connect); WinHttpCloseHandle(session); return res;
    }

    HANDLE hFile = INVALID_HANDLE_VALUE;
    if (toFile) {
        hFile = CreateFileW(file.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS,
                            FILE_ATTRIBUTE_NORMAL, nullptr);
        if (hFile == INVALID_HANDLE_VALUE) {
            res.error = L"无法写入临时文件"; WinHttpCloseHandle(request); WinHttpCloseHandle(connect); WinHttpCloseHandle(session); return res;
        }
    }
    BYTE buf[65536]; DWORD read = 0;
    // 总字节数：优先 Content-Length；缺失时回退到清单声明的大小（由调用方填 0 表示未知）
    long long total = 0;
    {
        DWORD cl = 0, clLen = sizeof(cl);
        if (WinHttpQueryHeaders(request, WINHTTP_QUERY_CONTENT_LENGTH | WINHTTP_QUERY_FLAG_NUMBER,
                                WINHTTP_HEADER_NAME_BY_INDEX, &cl, &clLen, WINHTTP_NO_HEADER_INDEX)) {
            total = cl;
        }
    }
    long long received = 0;
    while (WinHttpReadData(request, buf, sizeof(buf), &read) && read > 0) {
        if (toFile) { DWORD written = 0; WriteFile(hFile, buf, read, &written, nullptr); }
        else res.body.append((char*)buf, read);
        received += read;
        if (toFile && onProgress) onProgress(received, total);
    }
    if (toFile) CloseHandle(hFile);
    WinHttpCloseHandle(request); WinHttpCloseHandle(connect); WinHttpCloseHandle(session);
    res.ok = true;
    return res;
}

// ---------------- 哈希与大小校验 ----------------
// algorithm: "SHA256" 或 "SHA512"（大小写不敏感），expected 为 hex 字符串。
bool VerifyHash(const std::wstring& file, const std::string& algorithm,
                const std::string& expected, long long expectedBytes) {
    if (expectedBytes > 0) {
        WIN32_FILE_ATTRIBUTE_DATA attrs{};
        if (!GetFileAttributesExW(file.c_str(), GetFileExInfoStandard, &attrs)) return false;
        LARGE_INTEGER size{}; size.HighPart = attrs.nFileSizeHigh; size.LowPart = attrs.nFileSizeLow;
        if (size.QuadPart != expectedBytes) return false;
    }
    LPCWSTR alg = EqualsNoCase(algorithm, "SHA512") ? BCRYPT_SHA512_ALGORITHM : BCRYPT_SHA256_ALGORITHM;
    BCRYPT_ALG_HANDLE hAlg = nullptr;
    if (BCRYPT_SUCCESS(BCryptOpenAlgorithmProvider(&hAlg, alg, nullptr, 0)) == false) return false;
    BCRYPT_HASH_HANDLE hHash = nullptr;
    DWORD hashLen = 0, len = sizeof(hashLen);
    bool ok = false;
    do {
        if (!BCRYPT_SUCCESS(BCryptGetProperty(hAlg, BCRYPT_HASH_LENGTH, (PUCHAR)&hashLen, len, &len, 0))) break;
        if (!BCRYPT_SUCCESS(BCryptCreateHash(hAlg, &hHash, nullptr, 0, nullptr, 0, 0))) break;
        HANDLE f = CreateFileW(file.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
        if (f == INVALID_HANDLE_VALUE) break;
        BYTE buf[65536]; DWORD read = 0;
        while (ReadFile(f, buf, sizeof(buf), &read, nullptr) && read > 0)
            BCryptHashData(hHash, buf, read, 0);
        CloseHandle(f);
        std::vector<BYTE> digest(hashLen);
        if (!BCRYPT_SUCCESS(BCryptFinishHash(hHash, digest.data(), hashLen, 0))) break;
        std::string hex; char tmp[3];
        for (BYTE b : digest) { std::snprintf(tmp, sizeof(tmp), "%02x", b); hex += tmp; }
        ok = (Lower(hex) == Lower(expected));
    } while (false);
    if (hHash) BCryptDestroyHash(hHash);
    BCryptCloseAlgorithmProvider(hAlg, 0);
    return ok;
}

// ---------------- 运行安装器（静默，等待退出） ----------------
struct RunResult { bool started = false; DWORD exitCode = 0; };
RunResult RunInstaller(const std::wstring& exe, const std::string& args) {
    RunResult r;
    std::wstring cmd = L"\"" + exe + L"\" " + NarrowToWide(args);
    STARTUPINFOW si{}; si.cb = sizeof(si); si.dwFlags = STARTF_USESHOWWINDOW; si.wShowWindow = SW_HIDE;
    PROCESS_INFORMATION pi{};
    std::vector<wchar_t> buf(cmd.begin(), cmd.end()); buf.push_back(L'\0');
    if (!CreateProcessW(exe.c_str(), buf.data(), nullptr, nullptr, FALSE,
                        CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) return r;
    r.started = true;
    WaitForSingleObject(pi.hProcess, INFINITE);
    GetExitCodeProcess(pi.hProcess, &r.exitCode);
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    return r;
}

// ---------------- 提权自举 ----------------
// 检测出缺失后，用 ShellExecuteEx("runas") 以管理员身份重启自身并带 --elevated 标记；
// "已就绪则零下载零 UAC"——非提权父进程只做检测，缺东西才提权。
bool RelaunchElevated(const std::wstring& resultPath) {
    wchar_t self[MAX_PATH]; GetModuleFileNameW(nullptr, self, MAX_PATH);
    DWORD parentPid = GetCurrentProcessId();
    std::wstring params = L"--elevated --result \"" + resultPath + L"\" --parent-pid " +
                          std::to_wstring(parentPid);
    SHELLEXECUTEINFOW sei{}; sei.cbSize = sizeof(sei);
    sei.lpVerb = L"runas";            // 触发 UAC
    sei.lpFile = self;
    sei.lpParameters = params.c_str();
    sei.nShow = SW_HIDE;
    sei.fMask = SEE_MASK_NOCLOSEPROCESS;
    if (!ShellExecuteExW(&sei)) return false;
    if (sei.hProcess) { WaitForSingleObject(sei.hProcess, INFINITE); CloseHandle(sei.hProcess); }
    return true;
}

// 写结果 JSON（供非提权父进程读取）；先写 .tmp 再原子替换。
void WriteResult(const std::wstring& path, bool ok, const std::wstring& message) {
    std::string msg = WideToUtf8(message);
    // 极简 JSON 转义
    std::string esc;
    for (char c : msg) {
        if (c == '"') esc += "\\\"";
        else if (c == '\\') esc += "\\\\";
        else if (c == '\n') esc += "\\n";
        else if (c == '\r') esc += "\\r";
        else esc += c;
    }
    std::string json = std::string("{\"ok\":") + (ok ? "true" : "false") +
                       ",\"message\":\"" + esc + "\"}";
    std::wstring tmp = path + L".tmp";
    std::ofstream f(tmp.c_str(), std::ios::binary);
    f.write(json.data(), (std::streamsize)json.size());
    f.close();
    MoveFileExW(tmp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING);
}

// 读取结果文件：返回 ok 值，同时把 message 带出（无论成功失败）。
bool ReadResult(const std::wstring& path, bool& ok, std::wstring& message) {
    ok = false; message.clear();
    std::string text;
    if (!ReadFileUtf8(path, text)) return false;
    JVal v = JsonParser(text).Parse();
    const JVal* o = v.Get("ok");
    const JVal* msg = v.Get("message");
    if (msg) message = NarrowToWide(msg->AsStr());
    ok = o && o->AsBool(false);
    return true;
}

// ---------------- 安装主流程（提权子进程执行） ----------------

struct Plan {
    std::string dotnetMin, dotnetChannel, releasesIndexUrl;
    bool discover = false;
    std::string fbUrl, fbSha, fbArgs; long long fbBytes = 0;
    std::string wasdkPrefix, wasdkMin, wasdkUrl, wasdkSha, wasdkArgs; long long wasdkBytes = 0;
};

// 从微软 releases metadata 动态发现最新 .NET Desktop Runtime x64 installer。
// 返回 true 表示填好了 url/hash（SHA512）；任何环节失败返回 false 触发 fallback。
bool DiscoverDotnet(const Plan& p, std::string& url, std::string& hash) {
    if (!p.discover) return false;
    HttpResult idx = HttpGet(NarrowToWide(p.releasesIndexUrl), false, L"");
    if (!idx.ok) return false;
    JVal root = JsonParser(idx.body).Parse();
    const JVal* list = nullptr;
    if (root.kind == JVal::Obj) list = root.Get("releases-index");
    if (!list || list->kind != JVal::Arr) return false;
    std::string releasesUrl;
    for (auto& e : list->arr) {
        const JVal* ch = e.Get("channel-version");
        if (ch && ch->AsStr() == p.dotnetChannel) {
            const JVal* ru = e.Get("releases.json");
            if (ru) releasesUrl = ru->AsStr();
            break;
        }
    }
    if (releasesUrl.empty()) return false;
    HttpResult det = HttpGet(NarrowToWide(releasesUrl), false, L"");
    if (!det.ok) return false;
    JVal droot = JsonParser(det.body).Parse();
    const JVal* releases = droot.Get("releases");
    if (!releases || releases->kind != JVal::Arr || releases->arr.empty()) return false;
    const JVal& latest = releases->arr[0];
    const JVal* wd = latest.Get("windowsdesktop");
    if (!wd) return false;
    const JVal* files = wd->Get("files");
    if (!files || files->kind != JVal::Arr) return false;
    for (auto& f : files->arr) {
        const JVal* name = f.Get("name");
        if (name && name->AsStr() == "windowsdesktop-runtime-win-x64.exe") {
            const JVal* u = f.Get("url"); const JVal* h = f.Get("hash");
            if (u && h && !u->AsStr().empty() && !h->AsStr().empty()) {
                url = u->AsStr(); hash = h->AsStr(); return true;
            }
        }
    }
    return false;
}

// 下载校验安装一个运行时；失败抛 std::wstring（错误消息）。
// name 是进度窗里显示的运行时名称（如「.NET 8 桌面运行时」）。
void InstallOne(const std::wstring& tmpDir, const std::wstring& fileName,
                const std::string& url, const std::string& sha, const std::string& alg,
                long long bytes, const std::string& args, DWORD acceptExtra,
                const std::wstring& name) {
    std::wstring target = JoinPath(tmpDir, fileName);
    progress::Set(L"正在下载" + name + L"…", -1);
    HttpResult dl = HttpGet(NarrowToWide(url), true, target, [&name](long long received, long long total) {
        wchar_t buf[192];
        if (total > 0) {
            int pct = (int)(received * 100 / total);
            std::swprintf(buf, 192, L"正在下载%ls %d%%（%.0f / %.0f MB）",
                          name.c_str(), pct, received / 1048576.0, total / 1048576.0);
            progress::Set(buf, pct);
        } else {
            std::swprintf(buf, 192, L"正在下载%ls %.0f MB", name.c_str(), received / 1048576.0);
            progress::Set(buf, -1);
        }
    });
    if (!dl.ok) throw dl.error;
    progress::Set(L"正在校验" + name + L"…", -1);
    if (!VerifyHash(target, alg, sha, bytes)) throw std::wstring(L"安装件校验失败（哈希或大小不匹配），请检查网络后重试。");
    progress::Set(L"正在安装" + name + L"，请稍候…", -1);
    RunResult r = RunInstaller(target, args);
    if (!r.started) throw std::wstring(L"无法启动安装程序。");
    if (r.exitCode != 0 && r.exitCode != acceptExtra) {
        wchar_t msg[256];
        std::swprintf(msg, 256, L"安装程序失败（退出码 %u）。请检查权限或被企业策略禁止。", r.exitCode);
        throw std::wstring(msg);
    }
}

bool RunElevatedInstall(const std::wstring& planPath, DWORD parentPid, std::wstring& error) {
    Plan p;
    std::string text;
    if (!ReadFileUtf8(planPath, text)) { error = L"包内缺少运行时清单"; return false; }
    JVal root = JsonParser(text).Parse();

    const JVal* dn = root.Get("dotnet");
    if (dn) {
        const JVal* v = dn->Get("minimumVersion"); if (v) p.dotnetMin = v->AsStr();
        const JVal* c = dn->Get("channel"); if (c) p.dotnetChannel = c->AsStr();
        const JVal* d = dn->Get("discover");
        if (d && d->Get("enabled") && d->Get("enabled")->AsBool(false)) {
            p.discover = true;
            const JVal* u = d->Get("releasesIndexUrl"); if (u) p.releasesIndexUrl = u->AsStr();
        }
        const JVal* fb = dn->Get("fallbackInstaller");
        if (fb) {
            const JVal* u = fb->Get("url"); if (u) p.fbUrl = u->AsStr();
            const JVal* s = fb->Get("sha256"); if (s) p.fbSha = s->AsStr();
            const JVal* b = fb->Get("bytes"); if (b) p.fbBytes = b->AsInt();
            const JVal* a = fb->Get("arguments"); if (a) p.fbArgs = a->AsStr();
        }
    }
    const JVal* wk = root.Get("wasdk");
    if (wk) {
        const JVal* pre = wk->Get("frameworkPackagePrefix"); if (pre) p.wasdkPrefix = pre->AsStr();
        const JVal* min = wk->Get("minimumFrameworkVersion"); if (min) p.wasdkMin = min->AsStr();
        const JVal* ins = wk->Get("installer");
        if (ins) {
            const JVal* u = ins->Get("url"); if (u) p.wasdkUrl = u->AsStr();
            const JVal* s = ins->Get("sha256"); if (s) p.wasdkSha = s->AsStr();
            const JVal* b = ins->Get("bytes"); if (b) p.wasdkBytes = b->AsInt();
            const JVal* a = ins->Get("arguments"); if (a) p.wasdkArgs = a->AsStr();
        }
    }

    bool needDotnet = !HasDotnetDesktop(p.dotnetMin);
    bool needWasdk = !HasWasdkRuntime(p.wasdkPrefix, p.wasdkMin);

    // 有下载/安装动作才开进度窗：本进程是提权子进程，全程无窗口时用户
    // 只见一次 UAC 后几分钟没反应，容易误以为卡死而强杀。
    // RAII 保证任何返回路径（成功 / 失败 / 异常）都会关闭进度窗。
    std::unique_ptr<progress::Guard> progressGuard;
    if (needDotnet || needWasdk) progressGuard = std::make_unique<progress::Guard>();

    // 临时目录：%TEMP%\xtrader-runtime-<GUID>
    wchar_t tmpRoot[MAX_PATH]; GetTempPathW(MAX_PATH, tmpRoot);
    GUID guid; CoCreateGuid(&guid);
    wchar_t guidStr[64];
    std::swprintf(guidStr, 64, L"%08x%04x%04x%02x%02x%02x%02x%02x%02x%02x%02x",
                  guid.Data1, guid.Data2, guid.Data3,
                  guid.Data4[0], guid.Data4[1], guid.Data4[2], guid.Data4[3],
                  guid.Data4[4], guid.Data4[5], guid.Data4[6], guid.Data4[7]);
    std::wstring tmpDir = JoinPath(tmpRoot, std::wstring(L"xtrader-runtime-") + guidStr);
    CreateDirectoryW(tmpDir.c_str(), nullptr);

    try {
        if (needDotnet) {
            std::string url, hash, args = "/install /quiet /norestart";
            if (DiscoverDotnet(p, url, hash)) {
                InstallOne(tmpDir, L"windowsdesktop-runtime.exe", url, hash, "SHA512", 0, args, 3010,
                           L".NET 8 桌面运行时");
            } else {
                InstallOne(tmpDir, L"windowsdesktop-runtime.exe", p.fbUrl, p.fbSha, "SHA256", p.fbBytes,
                           p.fbArgs.empty() ? args : p.fbArgs, 3010, L".NET 8 桌面运行时");
            }
        }
        if (needWasdk) {
            InstallOne(tmpDir, L"WindowsAppRuntimeInstall.exe", p.wasdkUrl, p.wasdkSha, "SHA256",
                       p.wasdkBytes, p.wasdkArgs, 0, L"Windows App SDK 运行时");
        }
    } catch (const std::wstring& e) {
        error = e;
        RemoveDirTree(tmpDir);
        return false;
    }

    // 复检：不通过不给"假成功"。检测已含注册表 / 安装目录 / --list-runtimes 三路，
    // 仍失败时把提示写得更具体（区分「没装上」与「检测不到」），并给出下一步。
    progress::Set(L"正在确认安装结果…", -1);
    if (!HasDotnetDesktop(p.dotnetMin)) {
        error = L"运行环境安装后仍未检测到 .NET 桌面运行时（" + NarrowToWide(p.dotnetMin) +
                L" 或更高）。\n\n"
                L"安装程序可能被安全软件拦截、被企业策略禁止，或安装未真正完成。\n"
                L"请重启电脑后重新双击 X-iTrader.exe 重试；若仍失败，可手动安装 .NET 8 "
                L"Desktop Runtime（Windows x64）后再启动。";
        RemoveDirTree(tmpDir); return false;
    }
    if (!HasWasdkRuntime(p.wasdkPrefix, p.wasdkMin)) {
        // 诊断落盘：真机上 WASDK 检测的每条来源结果都写出来，便于定位
        // 「装了但查不到」。路径用 %LOCALAPPDATA%\X-iTrader-Client\runtime-check.log，
        // 与业务数据根一致，用户可直接发给我们。
        std::wstring diagPath;
        {
            wchar_t localApp[MAX_PATH] = {};
            DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH);
            if (n > 0 && n < MAX_PATH) {
                std::wstring dir = std::wstring(localApp) + L"\\X-iTrader-Client";
                CreateDirectoryW(dir.c_str(), nullptr);
                diagPath = dir + L"\\runtime-check.log";
                std::ofstream f(diagPath.c_str(), std::ios::binary | std::ios::trunc);
                if (f) {
                    std::string text = WideToUtf8(WasdkDiagnostics(p.wasdkPrefix, p.wasdkMin));
                    f.write(text.data(), (std::streamsize)text.size());
                }
            }
        }
        error = L"运行环境安装后仍未检测到 Windows App SDK（" + NarrowToWide(p.wasdkMin) +
                L" 或更高）。\n\n"
                L"请重启电脑后重新双击 X-iTrader.exe 重试；若仍失败，可手动安装 "
                L"Windows App Runtime 2.5.1 后再启动。";
        if (!diagPath.empty()) error += L"\n\n诊断信息已写入：\n" + diagPath;
        RemoveDirTree(tmpDir); return false;
    }
    // 在关闭置顶进度窗之前（此时提权子进程仍持有前台窗口）把前台激活权交还给
    // 非提权父进程，再由父进程 LaunchShell 转交给壳，避免安装完拉起后落在后台。
    if (parentPid != 0) AllowSetForegroundWindow(parentPid);
    RemoveDirTree(tmpDir);
    return true;
}

// ---------------- 全量更新替换（--apply） ----------------
//
// 由壳把引导器 X-iTrader.exe 复制到 %TEMP% 后以临时副本启动，执行替换的进程因此
// 不在安装目录内运行——这是绕开「运行中的 exe 被系统锁定」这一 Windows 全量更新
// 失败根因的关键。安装根由壳经 --root 显式传入（临时副本的自身位置已不在安装
// 目录内）。

// 等待旧客户端进程退出，直到 timeoutMs 内没有匹配的映像名。超时返回 false（不阻塞替换）。
//
// 要等的映像名有两个：
//   - X-iTrader-Shell.exe：WinUI 壳（正常要等它退出）；
//   - X-iTrader.exe：另一个引导器实例——用户手动双击根级入口时它正在检测环境、
//     准备拉起壳，这时不该立刻替换目录。必须排除当前进程自身（--apply 临时副本
//     就叫 X-iTrader.exe），否则等于等自己、必然死等到超时。
bool WaitForShellExit(DWORD timeoutMs) {
    const DWORD self = GetCurrentProcessId();
    const DWORD start = GetTickCount();
    while (GetTickCount() - start < timeoutMs) {
        bool found = false;
        HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
        if (snap != INVALID_HANDLE_VALUE) {
            PROCESSENTRY32W pe{};
            pe.dwSize = sizeof(pe);
            if (Process32FirstW(snap, &pe)) {
                do {
                    if (pe.th32ProcessID == self) continue;
                    if (_wcsicmp(pe.szExeFile, kShellExeName) == 0 ||
                        _wcsicmp(pe.szExeFile, L"X-iTrader.exe") == 0) {
                        found = true;
                        break;
                    }
                } while (Process32NextW(snap, &pe));
            }
            CloseHandle(snap);
        }
        if (!found) return true;
        Sleep(200);
    }
    return false;
}

// 递归复制目录（用于 staging 与安装根跨卷时的移动；MoveFileExW 不能跨卷）。
bool CopyDirTree(const std::wstring& src, const std::wstring& dst) {
    CreateDirectoryW(dst.c_str(), nullptr);
    WIN32_FIND_DATAW fd{};
    std::wstring pattern = src + L"\\*";
    HANDLE h = FindFirstFileW(pattern.c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return false;
    bool ok = true;
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
        std::wstring s = src + L"\\" + fd.cFileName;
        std::wstring d = dst + L"\\" + fd.cFileName;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            if (!CopyDirTree(s, d)) { ok = false; break; }
        } else {
            if (!CopyFileW(s.c_str(), d.c_str(), FALSE)) { ok = false; break; }
            SetFileAttributesW(d.c_str(), fd.dwFileAttributes);
        }
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return ok;
}

// 把目录移动到目标：同卷直接 rename，跨卷（或 rename 失败）退回复制+删除。
bool MoveDirTree(const std::wstring& src, const std::wstring& dst) {
    if (MoveFileExW(src.c_str(), dst.c_str(), MOVEFILE_REPLACE_EXISTING)) return true;
    if (!CopyDirTree(src, dst)) return false;
    RemoveDirTree(src);
    return true;
}

// 拉起新壳（脱离当前进程树，正常窗口显示）。
bool LaunchShell(const std::wstring& exe, const std::wstring& workdir) {
    STARTUPINFOW si{}; si.cb = sizeof(si);
    si.dwFlags = STARTF_USESHOWWINDOW;
    si.wShowWindow = SW_SHOWNORMAL;
    PROCESS_INFORMATION pi{};
    std::wstring cmd = L"\"" + exe + L"\"";
    std::vector<wchar_t> buf(cmd.begin(), cmd.end()); buf.push_back(L'\0');
    if (!CreateProcessW(exe.c_str(), buf.data(), nullptr, nullptr, FALSE,
                        DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP, nullptr,
                        workdir.c_str(), &si, &pi)) return false;
    // 引导器自身无窗口、拉起子进程后即退出，且这里用了 DETACHED_PROCESS；
    // Windows 不会把前台激活许可自动传给分离的子进程，必须显式转交。
    // 须在 CloseHandle 之前调用，避免 PID 被复用。
    AllowSetForegroundWindow(pi.dwProcessId);
    CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
    return true;
}

// ---------------- 让位：占用重试 + 逐条目退路 ----------------
//
// Windows 改名目录要求整棵子树里没有未带 FILE_SHARE_DELETE 的句柄，否则
// MoveFileExW 直接回「拒绝访问」。能占住安装目录的外部程序很多：资源管理器正停在
// 目录里、以它为当前目录的命令行、杀毒 / 搜索索引扫描、壳刚退出时还没来得及
// 释放的句柄。原来整目录只试一次，撞上就更新失败。

// 整目录让位 / 单个条目让位各自的占用重试窗口（毫秒）。两段都只有「当前被占的
// 那一个」会等满，其余条目一次就过。
const DWORD kDirRetryMs = 5000;
const DWORD kEntryRetryMs = 5000;

// --apply 诊断日志：%LOCALAPPDATA%\X-iTrader-Client\update-apply.log（UTF-8，追加）。
// 全量替换全程无界面、只在失败时弹一个框；「让位被拒」到底是谁占着、重试了多少
// 次、卡在哪个条目，没有日志就无从查起（同 runtime-check.log 的取舍）。
// 写日志失败一律忽略，不能反过来影响替换本身。
std::wstring ApplyLogPath() {
    wchar_t localApp[MAX_PATH] = {};
    DWORD n = GetEnvironmentVariableW(L"LOCALAPPDATA", localApp, MAX_PATH);
    if (n == 0 || n >= MAX_PATH) return {};
    return std::wstring(localApp) + L"\\X-iTrader-Client\\update-apply.log";
}

void ApplyLog(const std::wstring& line) {
    const std::wstring path = ApplyLogPath();
    if (path.empty()) return;
    CreateDirectoryW(DirName(path).c_str(), nullptr);
    SYSTEMTIME st{};
    GetLocalTime(&st);
    wchar_t ts[40];
    std::swprintf(ts, 40, L"%04d-%02d-%02d %02d:%02d:%02d ", st.wYear, st.wMonth, st.wDay,
                  st.wHour, st.wMinute, st.wSecond);
    std::ofstream f(path.c_str(), std::ios::binary | std::ios::app);
    if (!f) return;
    const std::string text = WideToUtf8(ts + line) + "\n";
    f.write(text.data(), (std::streamsize)text.size());
}

// FormatMessage 给的系统错误文本以 \r\n 结尾，直接拼进多行提示会多出空行。
std::wstring ErrorLine(DWORD code) {
    std::wstring r = ErrorText(code);
    while (!r.empty() && (r.back() == L'\r' || r.back() == L'\n' || r.back() == L' ')) r.pop_back();
    return r;
}

// 改名让位，遇到占用（拒绝访问 / 共享冲突）时在 retryMs 内重试，其它错误立即放弃。
// 一次不成不代表真被占死：壳刚退出时句柄释放有延迟，杀毒 / 索引也只是扫一下。
bool RenameWithRetry(const std::wstring& from, const std::wstring& to, DWORD retryMs,
                     DWORD& lastError, int& attempts) {
    const DWORD start = GetTickCount();
    attempts = 0;
    for (;;) {
        ++attempts;
        if (MoveFileExW(from.c_str(), to.c_str(), 0)) return true;
        lastError = GetLastError();
        if (lastError != ERROR_ACCESS_DENIED && lastError != ERROR_SHARING_VIOLATION) return false;
        if (GetTickCount() - start >= retryMs) return false;
        Sleep(300);
    }
}

// 逐级建目录（已存在视为成功）。
void EnsureDir(const std::wstring& dir) {
    if (dir.empty() || GetFileAttributesW(dir.c_str()) != INVALID_FILE_ATTRIBUTES) return;
    EnsureDir(DirName(dir));
    CreateDirectoryW(dir.c_str(), nullptr);
}

// 清空目录内容但保留目录本身（RemoveDirTree 会连目录一起删）。
void ClearDirContents(const std::wstring& dir) {
    WIN32_FIND_DATAW fd{};
    HANDLE h = FindFirstFileW((dir + L"\\*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
        const std::wstring child = dir + L"\\" + fd.cFileName;
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)) ClearDirContents(child);
            RemoveDirectoryW(child.c_str());
        } else {
            SetFileAttributesW(child.c_str(), FILE_ATTRIBUTE_NORMAL);
            DeleteFileW(child.c_str());
        }
    } while (FindNextFileW(h, &fd));
    FindClose(h);
}

// 整目录让位被拒时的退路：安装根目录名不动，把里面的条目逐个挪进备份目录。
//
// 占住目录本身的句柄——资源管理器停在目录里、以它为当前目录的进程——只锁目录名、
// 不锁内容，逐条目改名就能过；子目录自己被占（用户点进了子目录）时再下钻一层。
// moved 按挪走顺序记条目的相对路径（回滚时据此挪回）；stuck / stuckError 带出
// 挪不动的那一个。
bool MoveOutTree(const std::wstring& src, const std::wstring& dst, const std::wstring& rel,
                 std::vector<std::wstring>& moved, std::wstring& stuck, DWORD& stuckError) {
    WIN32_FIND_DATAW fd{};
    HANDLE h = FindFirstFileW((src + L"\\*").c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) { stuckError = GetLastError(); return false; }
    bool ok = true;
    do {
        if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) continue;
        const std::wstring name = fd.cFileName;
        const std::wstring childRel = rel.empty() ? name : rel + L"\\" + name;
        DWORD err = 0; int attempts = 0;
        if (RenameWithRetry(src + L"\\" + name, dst + L"\\" + name, kEntryRetryMs, err, attempts)) {
            moved.push_back(childRel);
            continue;
        }
        const bool plainDir = (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) &&
                              !(fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT);
        if (plainDir) {
            // 子目录自己被占：备份里建同名目录，下钻挪它的内容
            CreateDirectoryW((dst + L"\\" + name).c_str(), nullptr);
            if (MoveOutTree(src + L"\\" + name, dst + L"\\" + name, childRel, moved, stuck, stuckError)) {
                // 原处只剩空目录：删得掉就删，删不掉（仍被占）留着也不碍事
                RemoveDirectoryW((src + L"\\" + name).c_str());
                continue;
            }
            if (stuck.empty()) { stuck = childRel; stuckError = err; }
        } else {
            stuck = childRel; stuckError = err;
        }
        ok = false;
        break;
    } while (FindNextFileW(h, &fd));
    FindClose(h);
    return ok;
}

// 把 MoveOutTree 挪走的条目按原相对路径逆序挪回安装根。深层条目的父目录在下钻时
// 可能已删掉，挪回前补建。挪不动只记日志并返回 false（调用方据此保留备份目录）。
bool MoveBackTree(const std::wstring& backup, const std::wstring& installRoot,
                  const std::vector<std::wstring>& moved) {
    bool ok = true;
    for (auto it = moved.rbegin(); it != moved.rend(); ++it) {
        const std::wstring target = installRoot + L"\\" + *it;
        EnsureDir(DirName(target));
        if (MoveFileExW((backup + L"\\" + *it).c_str(), target.c_str(), 0)) continue;
        ok = false;
        ApplyLog(L"  回滚失败（" + *it + L"）：" + ErrorLine(GetLastError()));
    }
    return ok;
}

// 让位失败的统一建议：--apply 的临时副本不在安装目录内，能占住目录的只有外部程序。
const wchar_t* const kOccupiedHint =
    L"\n\n请关闭打开了程序目录的资源管理器窗口、命令行窗口，或等安全软件扫描结束后，"
    L"重新打开 X-iTrader.exe 再检查更新。";

// --apply 主流程：等旧壳退出 → 旧安装根让位 → staging 移入 → 拉起新引导器（由引导器再拉起壳）→ 清备份。
bool RunApply(const std::wstring& stagingDirRaw, const std::wstring& installRootRaw, std::wstring& error) {
    // 旧版壳传的安装根带尾分隔符（AppContext.BaseDirectory 以 '\' 结尾），这里统一归一：
    // 带尾分隔符会让 backup 落到安装根内部，让位必然失败。
    const std::wstring stagingDir = TrimTrailingSeparators(stagingDirRaw);
    const std::wstring installRoot = TrimTrailingSeparators(installRootRaw);
    // 校验 staging 与安装根
    if (GetFileAttributesW(stagingDir.c_str()) == INVALID_FILE_ATTRIBUTES) {
        error = L"更新暂存目录不存在";
        return false;
    }
    // staging 是完整新包：根级必须有引导器与壳，两个都缺就判为无效包
    std::wstring stagedLauncher = JoinPath(stagingDir, L"X-iTrader.exe");
    if (GetFileAttributesW(stagedLauncher.c_str()) == INVALID_FILE_ATTRIBUTES) {
        error = L"更新包中未找到 X-iTrader.exe";
        return false;
    }
    if (GetFileAttributesW(JoinPath(stagingDir, kShellExeName).c_str()) == INVALID_FILE_ATTRIBUTES) {
        error = L"更新包中未找到 X-iTrader-Shell.exe";
        return false;
    }
    if (installRoot.empty() || GetFileAttributesW(installRoot.c_str()) == INVALID_FILE_ATTRIBUTES) {
        error = L"无法定位当前安装目录";
        return false;
    }

    ApplyLog(L"--apply 开始：staging=" + stagingDir + L"，installRoot=" + installRoot);

    // 等旧客户端退出（超时也继续：让位带重试，仍不行就回滚）
    const DWORD waitStart = GetTickCount();
    const bool shellGone = WaitForShellExit(30000);
    ApplyLog(std::wstring(L"等待旧壳退出：") + (shellGone ? L"已退出" : L"30 秒超时") +
             L"，耗时 " + std::to_wstring(GetTickCount() - waitStart) + L" ms");

    const std::wstring backup = installRoot + L".old-" + std::to_wstring(GetCurrentProcessId());
    RemoveDirTree(backup);

    // 让位优先整目录改名：同卷 rename，一步到位，也能整体回滚。
    DWORD lastError = 0; int attempts = 0;
    const bool wholeDir = RenameWithRetry(installRoot, backup, kDirRetryMs, lastError, attempts);
    std::vector<std::wstring> moved;
    if (wholeDir) {
        ApplyLog(L"整目录让位成功（第 " + std::to_wstring(attempts) + L" 次）");
    } else {
        ApplyLog(L"整目录让位失败（第 " + std::to_wstring(attempts) + L" 次）：" + ErrorLine(lastError) +
                 L"；改逐条目让位");
        std::wstring stuck; DWORD stuckError = 0;
        if (!MoveOutTree(installRoot, backup, L"", moved, stuck, stuckError)) {
            ApplyLog(L"逐条目让位失败：卡在「" + stuck + L"」：" + ErrorLine(stuckError) + L"；已挪走 " +
                     std::to_wstring(moved.size()) + L" 项，回滚");
            // 没挪走的旧条目原样还在：这里只把已挪走的挪回去，绝不能清空目录
            if (!MoveBackTree(backup, installRoot, moved)) {
                error = L"旧版本目录让位失败（可能仍有进程占用），且自动回滚不完整。" +
                        std::wstring(kOccupiedHint) + L"\n\n未挪回的旧文件保留在：" + backup;
                return false;
            }
            RemoveDirTree(backup);
            ApplyLog(L"回滚完成，安装目录未改动");
            if (!shellGone) {
                error = L"旧版本目录让位失败：客户端未在 30 秒内退出。\n\n旧版本未被改动。"
                        L"请在任务管理器结束 X-iTrader-Shell.exe 后，重新打开 X-iTrader.exe 再检查更新。";
            } else {
                error = L"旧版本目录让位失败（可能仍有进程占用）：" +
                        (stuck.empty() ? std::wstring() : stuck + L"：") + ErrorLine(stuckError) + L"。";
                error += L"\n\n旧版本未被改动。" + std::wstring(kOccupiedHint);
            }
            return false;
        }
        ApplyLog(L"逐条目让位成功：" + std::to_wstring(moved.size()) + L" 项");
    }

    const bool movedIn = MoveDirTree(stagingDir, installRoot);
    // 错误码必须在回滚前取：回滚里的调用会把它冲掉
    const DWORD moveError = GetLastError();
    const bool complete = movedIn &&
        GetFileAttributesW(JoinPath(installRoot, L"X-iTrader.exe").c_str()) != INVALID_FILE_ATTRIBUTES &&
        GetFileAttributesW(JoinPath(installRoot, kShellExeName).c_str()) != INVALID_FILE_ATTRIBUTES;
    if (!complete) {
        if (movedIn) {
            ApplyLog(L"新包移入后不完整，回滚");
        } else {
            ApplyLog(L"新版本移入失败：" + ErrorLine(moveError) + L"，回滚");
        }
        // 回滚到替换前：整目录路径把备份改回原名；逐条目路径先清掉已移入的新内容，
        // 再把旧条目挪回。回滚本身失败时备份就是唯一的旧版本，绝不能删。
        bool restored;
        if (wholeDir) {
            RemoveDirTree(installRoot);
            restored = MoveFileExW(backup.c_str(), installRoot.c_str(), 0) != 0;
        } else {
            ClearDirContents(installRoot);
            restored = MoveBackTree(backup, installRoot, moved);
            if (restored) RemoveDirTree(backup);
        }
        if (!restored) ApplyLog(L"回滚不完整，备份保留在 " + backup);
        if (movedIn) {
            error = L"新版本不完整，已回滚";
        } else {
            error = L"新版本移入失败（可能仍有进程占用）：" + ErrorLine(moveError);
        }
        // 回滚没做完整时用户得知道旧版本还留在哪
        if (!restored) error += L"\n\n旧版本备份保留在：" + backup;
        return false;
    }

    // 拉起新引导器（新版本根级 X-iTrader.exe）：引导器会过一遍环境检测
    // （运行时在更新中不会变，正常是本地快检）再静默拉起新版壳。
    LaunchShell(JoinPath(installRoot, L"X-iTrader.exe"), installRoot);
    ApplyLog(wholeDir ? L"替换成功（整目录让位），已拉起新引导器"
                      : L"替换成功（逐条目让位），已拉起新引导器");

    // 旧备份尽力删除（失败会留在安装目录旁，不影响运行）
    RemoveDirTree(backup);
    return true;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    // 初始化 WinRT（内部会做 RoInitialize，同时满足 CoCreateGuid 的 COM 要求）。
    bool comInit = false;
    try { winrt::init_apartment(winrt::apartment_type::multi_threaded); comInit = true; } catch (...) {}

    wchar_t exePath[MAX_PATH]; GetModuleFileNameW(nullptr, exePath, MAX_PATH);
    std::wstring dir = DirName(exePath);
    std::wstring planPath = JoinPath(dir, L"shell-runtime-plan.json");

    int argc = 0; LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    bool elevated = false; std::wstring resultPath;
    DWORD parentPid = 0;
    bool apply = false; std::wstring applyStaging, applyRoot;
    for (int i = 1; i < argc; ++i) {
        std::wstring a = argv[i];
        if (a == L"--elevated") elevated = true;
        else if (a == L"--result" && i + 1 < argc) resultPath = argv[++i];
        else if (a == L"--parent-pid" && i + 1 < argc) {
            wchar_t* endPtr = nullptr;
            unsigned long parsed = std::wcstoul(argv[++i], &endPtr, 10);
            if (endPtr && *endPtr == L'\0') parentPid = (DWORD)parsed;
        }
        else if (a == L"--apply" && i + 1 < argc) { apply = true; applyStaging = argv[++i]; }
        else if (a == L"--root" && i + 1 < argc) applyRoot = argv[++i];
    }
    LocalFree(argv);

    // 全量更新替换分支（由壳启动的临时副本执行，不需要 UAC）：先于运行环境检测。
    if (apply) {
        std::wstring err;
        const bool ok = RunApply(applyStaging, applyRoot, err);
        if (!ok) {
            ApplyLog(L"失败：" + err);
            std::wstring msg = L"安装更新失败：\n" + err;
            const std::wstring log = ApplyLogPath();
            if (!log.empty()) msg += L"\n\n诊断信息已写入：\n" + log;
            ShowError(msg);
        }
        if (comInit) winrt::uninit_apartment();
        return ok ? 0 : 1;
    }

    if (!elevated) {
        // 先确认包内壳程序在（缺壳说明安装包不完整）。
        std::wstring shellExe = JoinPath(dir, kShellExeName);
        if (GetFileAttributesW(shellExe.c_str()) == INVALID_FILE_ATTRIBUTES) {
            ShowError(L"包内缺少壳程序 X-iTrader-Shell.exe（安装包可能不完整），请重新解压。");
            if (comInit) winrt::uninit_apartment();
            return 1;
        }
        // 非提权父进程：只做检测。已就绪则零下载零 UAC，静默拉起壳后退出。
        // 清单读取失败也走"检测缺失"路径（提权子进程会给出明确错误）。
        std::string text;
        bool gotPlan = ReadFileUtf8(planPath, text);
        bool need = true;
        if (gotPlan) {
            JVal root = JsonParser(text).Parse();
            const JVal* dn = root.Get("dotnet");
            const JVal* wk = root.Get("wasdk");
            std::string dnMin = dn && dn->Get("minimumVersion") ? dn->Get("minimumVersion")->AsStr() : "8.0.0";
            std::string wkPrefix = wk && wk->Get("frameworkPackagePrefix") ? wk->Get("frameworkPackagePrefix")->AsStr() : "Microsoft.WindowsAppRuntime.2";
            std::string wkMin = wk && wk->Get("minimumFrameworkVersion") ? wk->Get("minimumFrameworkVersion")->AsStr() : "2.5.1.0";
            need = !HasDotnetDesktop(dnMin) || !HasWasdkRuntime(wkPrefix, wkMin);
        }
        if (!need) {
            // 运行环境就绪：静默拉起壳，不弹任何提示（用户双击 X-iTrader.exe 即启动）。
            LaunchShell(shellExe, dir);
            if (comInit) winrt::uninit_apartment();
            return 0;
        }

        // 缺失：提权重启自身。结果经临时文件回传（同用户提权时 %TEMP% 一致）。
        wchar_t tmpRoot[MAX_PATH]; GetTempPathW(MAX_PATH, tmpRoot);
        GUID guid; CoCreateGuid(&guid);
        wchar_t g[64];
        std::swprintf(g, 64, L"%08x%04x%04x", guid.Data1, guid.Data2, guid.Data3);
        resultPath = JoinPath(tmpRoot, std::wstring(L"xtrader-setup-result-") + g + L".json");
        DeleteFileW(resultPath.c_str());
        if (!RelaunchElevated(resultPath)) {
            ShowError(L"安装运行环境需要管理员权限。请在 UAC 弹窗中点「是」，或手动安装 .NET 8 与 Windows App SDK 后重试。");
            if (comInit) winrt::uninit_apartment();
            return 1;
        }
        bool ok = false; std::wstring msg;
        bool gotResult = ReadResult(resultPath, ok, msg);
        bool success = gotResult && ok;
        DeleteFileW(resultPath.c_str());
        if (!success) {
            if (!msg.empty()) ShowError(L"运行环境准备失败：\n" + msg);
            else ShowError(L"运行环境安装未完成。请重试或检查安全软件是否拦截。");
            if (comInit) winrt::uninit_apartment();
            return 1;
        }
        // 安装完成：同样静默拉起壳。
        LaunchShell(shellExe, dir);
        if (comInit) winrt::uninit_apartment();
        return 0;
    }

    // 提权子进程：执行安装，写结果文件后退出。
    std::wstring error;
    bool ok = RunElevatedInstall(planPath, parentPid, error);
    if (!resultPath.empty()) WriteResult(resultPath, ok, ok ? L"运行环境已就绪" : error);
    if (comInit) winrt::uninit_apartment();
    return ok ? 0 : 1;
}
