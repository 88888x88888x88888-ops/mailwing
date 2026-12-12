#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>

#include <algorithm>
#include <cstdint>

#include "resource.h"

namespace {

constexpr const wchar_t kWindowStateRegKey[] = L"Software\\DiM-SoTiS\\MailWing";

bool ReadRegDword(HKEY hkey, const wchar_t* name, DWORD* out_value) {
  DWORD type = 0;
  DWORD size = sizeof(DWORD);
  DWORD val = 0;
  if (::RegQueryValueExW(hkey, name, nullptr, &type,
                         reinterpret_cast<LPBYTE>(&val), &size) !=
      ERROR_SUCCESS) {
    return false;
  }
  if (type != REG_DWORD || size != sizeof(DWORD)) {
    return false;
  }
  *out_value = val;
  return true;
}

bool LoadSavedWindowBounds(RECT* out_rect, bool* out_maximized) {
  HKEY hkey = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, KEY_READ,
                      &hkey) != ERROR_SUCCESS) {
    return false;
  }
  DWORD raw_left = 0, raw_top = 0, raw_right = 0, raw_bottom = 0, raw_max = 0;
  const bool ok = ReadRegDword(hkey, L"WinLeft", &raw_left) &&
                  ReadRegDword(hkey, L"WinTop", &raw_top) &&
                  ReadRegDword(hkey, L"WinRight", &raw_right) &&
                  ReadRegDword(hkey, L"WinBottom", &raw_bottom);
  ReadRegDword(hkey, L"WinMaximized", &raw_max);
  ::RegCloseKey(hkey);
  if (!ok) {
    return false;
  }

  RECT rc{};
  rc.left = static_cast<LONG>(static_cast<int32_t>(raw_left));
  rc.top = static_cast<LONG>(static_cast<int32_t>(raw_top));
  rc.right = static_cast<LONG>(static_cast<int32_t>(raw_right));
  rc.bottom = static_cast<LONG>(static_cast<int32_t>(raw_bottom));

  const LONG w = rc.right - rc.left;
  const LONG h = rc.bottom - rc.top;
  if (w < 640 || h < 480 || w > 8192 || h > 4320) {
    return false;
  }

  // Ensure the saved titlebar strip is still visible on a connected monitor
  RECT title_strip = {rc.left + 40, rc.top + 8, rc.right - 40, rc.top + 48};
  if (title_strip.right <= title_strip.left) {
    title_strip = rc;
  }
  HMONITOR mon = ::MonitorFromRect(&title_strip, MONITOR_DEFAULTTONULL);
  if (mon == nullptr) {
    HMONITOR primary =
        ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (::GetMonitorInfoW(primary, &mi)) {
      const LONG work_w = mi.rcWork.right - mi.rcWork.left;
      const LONG work_h = mi.rcWork.bottom - mi.rcWork.top;
      const LONG clamped_w = (std::min)(w, work_w);
      const LONG clamped_h = (std::min)(h, work_h);
      rc.left = mi.rcWork.left + (work_w - clamped_w) / 2;
      rc.top = mi.rcWork.top + (work_h - clamped_h) / 2;
      rc.right = rc.left + clamped_w;
      rc.bottom = rc.top + clamped_h;
    }
  }

  *out_rect = rc;
  *out_maximized = (raw_max != 0);
  return true;
}

void WriteSavedWindowBounds(const RECT& rc, bool maximized) noexcept {
  const LONG w = rc.right - rc.left;
  const LONG h = rc.bottom - rc.top;
  if (w < 640 || h < 480) {
    return;
  }
  HKEY hkey = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, nullptr, 0,
                        KEY_WRITE, nullptr, &hkey, nullptr) != ERROR_SUCCESS) {
    return;
  }
  const DWORD left = static_cast<DWORD>(static_cast<int32_t>(rc.left));
  const DWORD top = static_cast<DWORD>(static_cast<int32_t>(rc.top));
  const DWORD right = static_cast<DWORD>(static_cast<int32_t>(rc.right));
  const DWORD bottom = static_cast<DWORD>(static_cast<int32_t>(rc.bottom));
  const DWORD max_flag = maximized ? 1u : 0u;
  ::RegSetValueExW(hkey, L"WinLeft", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&left), sizeof(left));
  ::RegSetValueExW(hkey, L"WinTop", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&top), sizeof(top));
  ::RegSetValueExW(hkey, L"WinRight", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&right), sizeof(right));
  ::RegSetValueExW(hkey, L"WinBottom", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&bottom), sizeof(bottom));
  ::RegSetValueExW(hkey, L"WinMaximized", 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&max_flag), sizeof(max_flag));
  ::RegCloseKey(hkey);
}

#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  const wchar_t* GetWindowClass();
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;
  static WindowClassRegistrar* instance_;
  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  RECT saved_rect{};
  bool saved_max = false;
  int create_x = 0;
  int create_y = 0;
  int create_w = 0;
  int create_h = 0;

  if (LoadSavedWindowBounds(&saved_rect, &saved_max)) {
    create_x = saved_rect.left;
    create_y = saved_rect.top;
    create_w = saved_rect.right - saved_rect.left;
    create_h = saved_rect.bottom - saved_rect.top;
    last_normal_rect_ = saved_rect;
    has_normal_rect_ = true;
    start_maximized_ = saved_max;
  } else {
    const POINT target_point = {static_cast<LONG>(origin.x),
                                static_cast<LONG>(origin.y)};
    HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
    UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    double scale_factor = dpi / 96.0;
    create_x = Scale(origin.x, scale_factor);
    create_y = Scale(origin.y, scale_factor);
    create_w = Scale(size.width, scale_factor);
    create_h = Scale(size.height, scale_factor);
    start_maximized_ = false;
  }

  HWND window = CreateWindow(
      window_class, title.c_str(),
      WS_POPUP | WS_THICKFRAME | WS_MINIMIZEBOX | WS_MAXIMIZEBOX | WS_SYSMENU,
      create_x, create_y, create_w, create_h,
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  if (!has_normal_rect_) {
    ::GetWindowRect(window, &last_normal_rect_);
    has_normal_rect_ = true;
  }

  UpdateTheme(window);
  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_,
                    start_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL) !=
         FALSE;
}

void Win32Window::SaveWindowBounds(HWND hwnd) noexcept {
  if (!hwnd || !::IsWindow(hwnd)) {
    return;
  }
  const bool zoomed = ::IsZoomed(hwnd) != FALSE;
  const bool iconic = ::IsIconic(hwnd) != FALSE;
  bool save_max = zoomed;

  if (!zoomed && !iconic) {
    RECT cur{};
    if (::GetWindowRect(hwnd, &cur)) {
      last_normal_rect_ = cur;
      has_normal_rect_ = true;
    }
  } else if (iconic) {
    WINDOWPLACEMENT wp{};
    wp.length = sizeof(wp);
    if (::GetWindowPlacement(hwnd, &wp)) {
      save_max = (wp.flags & WPF_RESTORETOMAXIMIZED) != 0;
      if (!has_normal_rect_) {
        last_normal_rect_ = wp.rcNormalPosition;
        has_normal_rect_ = true;
      }
    }
  }

  if (has_normal_rect_) {
    WriteSavedWindowBounds(last_normal_rect_, save_max);
  }
}

LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT Win32Window::MessageHandler(HWND hwnd,
                                    UINT const message,
                                    WPARAM const wparam,
                                    LPARAM const lparam) noexcept {
  switch (message) {
    case WM_ERASEBKGND:
      return 1;

    case WM_NCCALCSIZE:
      if (wparam == TRUE && lparam != 0 && ::IsZoomed(hwnd)) {
        auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
        HMONITOR mon = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO mi{};
        mi.cbSize = sizeof(mi);
        if (::GetMonitorInfoW(mon, &mi)) {
          params->rgrc[0] = mi.rcWork;
          if (::EqualRect(&mi.rcWork, &mi.rcMonitor)) {
            params->rgrc[0].bottom -= 1;
          }
        }
      }
      return 0;

    case WM_NCHITTEST: {
      if (!::IsZoomed(hwnd)) {
        RECT rect{};
        ::GetWindowRect(hwnd, &rect);
        const LONG x = GET_X_LPARAM(lparam);
        const LONG y = GET_Y_LPARAM(lparam);
        const LONG border = 6;
        const bool left = x >= rect.left && x < rect.left + border;
        const bool right = x <= rect.right && x > rect.right - border;
        const bool top = y >= rect.top && y < rect.top + border;
        const bool bottom = y <= rect.bottom && y > rect.bottom - border;
        if (top && left) return HTTOPLEFT;
        if (top && right) return HTTOPRIGHT;
        if (bottom && left) return HTBOTTOMLEFT;
        if (bottom && right) return HTBOTTOMRIGHT;
        if (left) return HTLEFT;
        if (right) return HTRIGHT;
        if (top) return HTTOP;
        if (bottom) return HTBOTTOM;
      }
      break;
    }

    case WM_GETMINMAXINFO: {
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      HMONITOR mon = ::MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      MONITORINFO mi{};
      mi.cbSize = sizeof(mi);
      if (::GetMonitorInfoW(mon, &mi)) {
        mmi->ptMaxPosition.x = mi.rcWork.left - mi.rcMonitor.left;
        mmi->ptMaxPosition.y = mi.rcWork.top - mi.rcMonitor.top;
        mmi->ptMaxSize.x = mi.rcWork.right - mi.rcWork.left;
        mmi->ptMaxSize.y = mi.rcWork.bottom - mi.rcWork.top;
        if (::EqualRect(&mi.rcWork, &mi.rcMonitor)) {
          mmi->ptMaxSize.y -= 1;
        }
      }
      const UINT dpi = FlutterDesktopGetDpiForMonitor(mon);
      const double scale = dpi / 96.0;
      mmi->ptMinTrackSize.x = Scale(940, scale);
      mmi->ptMinTrackSize.y = Scale(620, scale);
      return 0;
    }

    case WM_CLOSE:
    case WM_ENDSESSION:
      SaveWindowBounds(hwnd);
      break;

    case WM_MOVE:
      if (!::IsZoomed(hwnd) && !::IsIconic(hwnd)) {
        RECT cur{};
        if (::GetWindowRect(hwnd, &cur)) {
          last_normal_rect_ = cur;
          has_normal_rect_ = true;
        }
      }
      return 0;

    case WM_EXITSIZEMOVE:
      SaveWindowBounds(hwnd);
      return 0;

    case WM_DESTROY:
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;
      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);
      return 0;
    }

    case WM_SIZE: {
      static DWORD last_corner = 0;
      const DWORD corner = (wparam == SIZE_MAXIMIZED) ? 1 : 2;
      if (corner != last_corner) {
        last_corner = corner;
        ::DwmSetWindowAttribute(hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner,
                                sizeof(corner));
      }
      RECT rect = GetClientArea();
      const int inset = (wparam == SIZE_MAXIMIZED) ? 0 : 3;
      const int w = (rect.right - rect.left) - inset * 2;
      const int h = (rect.bottom - rect.top) - inset * 2;
      if (child_content_ != nullptr && w > 0 && h > 0) {
        ::MoveWindow(child_content_, rect.left + inset, rect.top + inset, w, h,
                     TRUE);
      }
      if (wparam == SIZE_RESTORED && !::IsZoomed(hwnd) && !::IsIconic(hwnd)) {
        RECT cur{};
        if (::GetWindowRect(hwnd, &cur)) {
          last_normal_rect_ = cur;
          has_normal_rect_ = true;
        }
      }
      if (::IsWindowVisible(hwnd) &&
          (wparam == SIZE_MAXIMIZED || wparam == SIZE_RESTORED)) {
        SaveWindowBounds(hwnd);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();
  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();
  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);
  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  return true;
}

void Win32Window::OnDestroy() {}

void Win32Window::UpdateTheme(HWND const window) {
  BOOL enable_dark_mode = TRUE;
  DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                        &enable_dark_mode, sizeof(enable_dark_mode));
}
