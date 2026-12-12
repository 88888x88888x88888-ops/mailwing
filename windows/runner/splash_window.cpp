#include "splash_window.h"

#include <dwmapi.h>

#include <algorithm>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>

// Microsoft's <gdiplus.h> uses unqualified min/max while CMake defines NOMINMAX.
using std::max;
using std::min;

#include <objidl.h>
#include <gdiplus.h>

#include "resource.h"

namespace {

constexpr const wchar_t kSplashClassName[] = L"MailWingSplashWindow";
constexpr const wchar_t kWindowStateRegKey[] = L"Software\\DiM-SoTiS\\MailWing";
constexpr UINT kMsgCloseSplash = WM_APP + 1;
constexpr UINT_PTR kAnimTimerId = 1;
constexpr long long kMinSplashDwellMs = 400;

std::mutex g_log_mutex;
bool g_log_initialized = false;
const auto g_process_start = std::chrono::steady_clock::now();

struct ReadySignal {
  std::mutex mutex;
  std::condition_variable cv;
  bool done = false;

  void Notify() {
    {
      std::lock_guard<std::mutex> lock(mutex);
      done = true;
    }
    cv.notify_all();
  }
};

struct SplashRenderState {
  int px = 268;
  HDC card_dc = nullptr;
  HBITMAP card_bmp = nullptr;
  HGDIOBJ old_card_bmp = nullptr;
  HDC back_dc = nullptr;
  HBITMAP back_bmp = nullptr;
  HGDIOBJ old_back_bmp = nullptr;
  float phase = 0.0f;
};

struct TargetPlacement {
  HMONITOR monitor = nullptr;
  RECT anchor_rect{};
  bool has_saved_bounds = false;
};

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

TargetPlacement ResolveTargetPlacement() {
  TargetPlacement out;
  HKEY hkey = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, KEY_READ,
                      &hkey) == ERROR_SUCCESS) {
    DWORD raw_left = 0, raw_top = 0, raw_right = 0, raw_bottom = 0;
    const bool ok = ReadRegDword(hkey, L"WinLeft", &raw_left) &&
                    ReadRegDword(hkey, L"WinTop", &raw_top) &&
                    ReadRegDword(hkey, L"WinRight", &raw_right) &&
                    ReadRegDword(hkey, L"WinBottom", &raw_bottom);
    ::RegCloseKey(hkey);
    if (ok) {
      RECT rc{static_cast<LONG>(static_cast<int32_t>(raw_left)),
              static_cast<LONG>(static_cast<int32_t>(raw_top)),
              static_cast<LONG>(static_cast<int32_t>(raw_right)),
              static_cast<LONG>(static_cast<int32_t>(raw_bottom))};
      const LONG w = rc.right - rc.left;
      const LONG h = rc.bottom - rc.top;
      if (w >= 320 && h >= 240) {
        HMONITOR saved_mon = ::MonitorFromRect(&rc, MONITOR_DEFAULTTONULL);
        if (saved_mon != nullptr) {
          out.monitor = saved_mon;
          out.anchor_rect = rc;
          out.has_saved_bounds = true;
          return out;
        }
      }
    }
  }

  POINT cursor{};
  if (::GetCursorPos(&cursor)) {
    out.monitor = ::MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
    return out;
  }
  out.monitor = ::MonitorFromPoint(POINT{0, 0}, MONITOR_DEFAULTTOPRIMARY);
  return out;
}

int GetMonitorDpi(HMONITOR mon) {
  if (mon != nullptr) {
    if (HMODULE shcore = ::LoadLibraryW(L"shcore.dll")) {
      using GetDpiForMonitorFn = HRESULT(WINAPI*)(HMONITOR, int, UINT*, UINT*);
      if (auto fn = reinterpret_cast<GetDpiForMonitorFn>(
              ::GetProcAddress(shcore, "GetDpiForMonitor"))) {
        UINT dpi_x = 0, dpi_y = 0;
        if (SUCCEEDED(fn(mon, 0 /* MDT_EFFECTIVE_DPI */, &dpi_x, &dpi_y)) &&
            dpi_x >= 96) {
          ::FreeLibrary(shcore);
          return static_cast<int>(dpi_x);
        }
      }
      ::FreeLibrary(shcore);
    }
  }
  if (HMODULE user32 = ::GetModuleHandleW(L"user32.dll")) {
    using GetDpiForSystemFn = UINT(WINAPI*)();
    if (auto fn = reinterpret_cast<GetDpiForSystemFn>(
            ::GetProcAddress(user32, "GetDpiForSystem"))) {
      UINT dpi = fn();
      if (dpi >= 96) {
        return static_cast<int>(dpi);
      }
    }
  }
  return 96;
}

bool IsRussianSystemUi() {
  const LANGID lang_id = ::GetUserDefaultUILanguage();
  return PRIMARYLANGID(lang_id) == LANG_RUSSIAN;
}

void AddRoundedRect(Gdiplus::GraphicsPath& path, Gdiplus::REAL x,
                    Gdiplus::REAL y, Gdiplus::REAL w, Gdiplus::REAL h,
                    Gdiplus::REAL r) {
  const Gdiplus::REAL d = (std::min)(r * 2.0f, (std::min)(w, h));
  if (d <= 0.5f) {
    path.AddRectangle(Gdiplus::RectF(x, y, w, h));
    return;
  }
  path.AddArc(x, y, d, d, 180.0f, 90.0f);
  path.AddArc(x + w - d, y, d, d, 270.0f, 90.0f);
  path.AddArc(x + w - d, y + h - d, d, d, 0.0f, 90.0f);
  path.AddArc(x, y + h - d, d, d, 90.0f, 90.0f);
  path.CloseFigure();
}

IStream* OpenPngResourceStream(HINSTANCE instance) {
  HRSRC res =
      ::FindResourceW(instance, MAKEINTRESOURCEW(IDB_SPLASH_LOGO), RT_RCDATA);
  if (res == nullptr) {
    return nullptr;
  }
  HGLOBAL loaded = ::LoadResource(instance, res);
  DWORD res_size = ::SizeofResource(instance, res);
  const void* res_bytes = loaded ? ::LockResource(loaded) : nullptr;
  if (res_bytes == nullptr || res_size == 0) {
    return nullptr;
  }
  HGLOBAL hmem = ::GlobalAlloc(GMEM_MOVEABLE, res_size);
  if (hmem == nullptr) {
    return nullptr;
  }
  void* mem_ptr = ::GlobalLock(hmem);
  if (mem_ptr == nullptr) {
    ::GlobalFree(hmem);
    return nullptr;
  }
  std::memcpy(mem_ptr, res_bytes, res_size);
  ::GlobalUnlock(hmem);

  IStream* stream = nullptr;
  if (FAILED(::CreateStreamOnHGlobal(hmem, TRUE, &stream)) ||
      stream == nullptr) {
    ::GlobalFree(hmem);
    return nullptr;
  }
  return stream;
}

void DrawFallbackEnvelope(Gdiplus::Graphics& g, Gdiplus::REAL cx,
                          Gdiplus::REAL cy, Gdiplus::REAL size) {
  const Gdiplus::REAL w = size;
  const Gdiplus::REAL h = size * 0.68f;
  const Gdiplus::REAL x = cx - w * 0.5f;
  const Gdiplus::REAL y = cy - h * 0.5f;

  Gdiplus::GraphicsPath env_path;
  AddRoundedRect(env_path, x, y, w, h, w * 0.14f);
  Gdiplus::SolidBrush fill(Gdiplus::Color(40, 56, 189, 248));
  Gdiplus::Pen stroke(Gdiplus::Color(235, 56, 189, 248), 2.5f);
  g.FillPath(&fill, &env_path);
  g.DrawPath(&stroke, &env_path);
  g.DrawLine(&stroke, x + w * 0.08f, y + h * 0.16f, cx, cy + h * 0.06f);
  g.DrawLine(&stroke, x + w * 0.92f, y + h * 0.16f, cx, cy + h * 0.06f);
}

void ApplySplashWindowFrame(HWND hwnd, int px) {
  bool rounded_by_dwm = false;
  if (HMODULE dwm = ::LoadLibraryW(L"dwmapi.dll")) {
    using DwmSetAttrFn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
    if (auto fn = reinterpret_cast<DwmSetAttrFn>(
            ::GetProcAddress(dwm, "DwmSetWindowAttribute"))) {
      BOOL dark = TRUE;
      fn(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));

      DWORD corner = 2 /* DWMWCP_ROUND */;
      if (SUCCEEDED(fn(hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corner,
                       sizeof(corner)))) {
        rounded_by_dwm = true;
      }

      COLORREF border_color = 0x00F8BD38;  // #38BDF8 sky-cyan in COLORREF
      fn(hwnd, 34 /* DWMWA_BORDER_COLOR */, &border_color,
         sizeof(border_color));
    }
    ::FreeLibrary(dwm);
  }

  if (!rounded_by_dwm) {
    const int radius = (std::max)(18, static_cast<int>(px * 0.14f));
    HRGN rgn = ::CreateRoundRectRgn(0, 0, px + 1, px + 1, radius, radius);
    if (rgn != nullptr) {
      if (::SetWindowRgn(hwnd, rgn, TRUE) == 0) {
        ::DeleteObject(rgn);
      }
    }
  }
}

bool RenderStaticSplashCard(SplashRenderState* state, HINSTANCE instance) {
  const int px = state->px;
  Gdiplus::Graphics g(state->card_dc);
  g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);
  g.SetInterpolationMode(Gdiplus::InterpolationModeHighQualityBicubic);
  g.SetCompositingQuality(Gdiplus::CompositingQualityHighQuality);
  g.SetTextRenderingHint(Gdiplus::TextRenderingHintAntiAliasGridFit);

  const Gdiplus::REAL size_f = static_cast<Gdiplus::REAL>(px);
  g.Clear(Gdiplus::Color(255, 12, 17, 26));

  // Soft ambient cyan halo centered behind the emblem
  const Gdiplus::REAL halo_w = size_f * 0.90f;
  const Gdiplus::REAL halo_x = (size_f - halo_w) * 0.5f;
  const Gdiplus::REAL halo_y = -size_f * 0.04f;
  Gdiplus::GraphicsPath glow_path;
  glow_path.AddEllipse(halo_x, halo_y, halo_w, halo_w);
  Gdiplus::PathGradientBrush glow_brush(&glow_path);
  glow_brush.SetCenterColor(Gdiplus::Color(72, 56, 189, 248));
  Gdiplus::Color glow_edge[1] = {Gdiplus::Color(0, 12, 17, 26)};
  int glow_count = 1;
  glow_brush.SetSurroundColors(glow_edge, &glow_count);
  g.FillPath(&glow_brush, &glow_path);

  // Crisp subtle inner hairline frame
  Gdiplus::GraphicsPath inner_border;
  AddRoundedRect(inner_border, 1.0f, 1.0f, size_f - 2.0f, size_f - 2.0f,
                 size_f * 0.09f);
  Gdiplus::Pen border_pen(Gdiplus::Color(70, 56, 189, 248), 1.2f);
  g.DrawPath(&border_pen, &inner_border);

  // Embedded PNG logo in the upper half of the card
  bool logo_drawn = false;
  IStream* stream = OpenPngResourceStream(instance);
  if (stream != nullptr) {
    Gdiplus::Bitmap logo(stream);
    if (logo.GetLastStatus() == Gdiplus::Ok && logo.GetWidth() > 0 &&
        logo.GetHeight() > 0) {
      const Gdiplus::REAL avail = size_f * 0.48f;
      const Gdiplus::REAL img_w = static_cast<Gdiplus::REAL>(logo.GetWidth());
      const Gdiplus::REAL img_h = static_cast<Gdiplus::REAL>(logo.GetHeight());
      const Gdiplus::REAL scale = (std::min)(avail / img_w, avail / img_h);
      const Gdiplus::REAL draw_w = img_w * scale;
      const Gdiplus::REAL draw_h = img_h * scale;
      const Gdiplus::RectF draw_rect(
          (size_f - draw_w) * 0.5f,
          size_f * 0.12f + (avail - draw_h) * 0.5f, draw_w, draw_h);
      if (g.DrawImage(&logo, draw_rect) == Gdiplus::Ok) {
        logo_drawn = true;
      }
    }
    stream->Release();
  }
  if (!logo_drawn) {
    DrawFallbackEnvelope(g, size_f * 0.5f, size_f * 0.36f, size_f * 0.42f);
  }

  // Title "MailWing"
  Gdiplus::FontFamily font_family(L"Segoe UI");
  Gdiplus::Font title_font(&font_family, size_f * 0.086f,
                           Gdiplus::FontStyleBold, Gdiplus::UnitPixel);
  Gdiplus::StringFormat fmt;
  fmt.SetAlignment(Gdiplus::StringAlignmentCenter);
  fmt.SetLineAlignment(Gdiplus::StringAlignmentCenter);
  Gdiplus::SolidBrush title_brush(Gdiplus::Color(255, 248, 250, 252));
  const Gdiplus::RectF title_rect(0.0f, size_f * 0.64f, size_f, size_f * 0.12f);
  g.DrawString(L"MailWing", -1, &title_font, title_rect, &fmt, &title_brush);

  // Subtle localized status subtitle
  Gdiplus::Font sub_font(&font_family, size_f * 0.048f,
                         Gdiplus::FontStyleRegular, Gdiplus::UnitPixel);
  Gdiplus::SolidBrush sub_brush(Gdiplus::Color(255, 148, 163, 184));
  const wchar_t* subtitle = IsRussianSystemUi() ? L"Запуск…" : L"Starting…";
  const Gdiplus::RectF sub_rect(0.0f, size_f * 0.755f, size_f, size_f * 0.08f);
  g.DrawString(subtitle, -1, &sub_font, sub_rect, &fmt, &sub_brush);
  return logo_drawn;
}

void PaintAnimatedFrame(HDC dest_dc, SplashRenderState* state) {
  const int px = state->px;
  ::BitBlt(state->back_dc, 0, 0, px, px, state->card_dc, 0, 0, SRCCOPY);

  {
    Gdiplus::Graphics g(state->back_dc);
    g.SetSmoothingMode(Gdiplus::SmoothingModeHighQuality);

    const Gdiplus::REAL size_f = static_cast<Gdiplus::REAL>(px);
    const Gdiplus::REAL track_w = size_f * 0.56f;
    const Gdiplus::REAL track_h = (std::max)(4.0f, size_f * 0.018f);
    const Gdiplus::REAL track_x = (size_f - track_w) * 0.5f;
    const Gdiplus::REAL track_y = size_f * 0.875f;
    const Gdiplus::REAL track_r = track_h * 0.5f;

    Gdiplus::GraphicsPath track_path;
    AddRoundedRect(track_path, track_x, track_y, track_w, track_h, track_r);
    Gdiplus::SolidBrush track_brush(Gdiplus::Color(48, 148, 163, 184));
    g.FillPath(&track_brush, &track_path);

    // Smooth ease-in-out sweep across the track
    const float t = state->phase - std::floor(state->phase);
    const float eased = 0.5f - 0.5f * std::cos(t * 6.2831853f);
    const Gdiplus::REAL pill_w = track_w * 0.36f;
    const Gdiplus::REAL pill_x = track_x + (track_w - pill_w) * eased;

    Gdiplus::GraphicsPath pill_path;
    AddRoundedRect(pill_path, pill_x, track_y, pill_w, track_h, track_r);
    Gdiplus::LinearGradientBrush pill_brush(
        Gdiplus::PointF(pill_x, track_y),
        Gdiplus::PointF(pill_x + pill_w, track_y),
        Gdiplus::Color(255, 56, 189, 248),
        Gdiplus::Color(255, 125, 211, 252));
    g.FillPath(&pill_brush, &pill_path);
  }

  ::BitBlt(dest_dc, 0, 0, px, px, state->back_dc, 0, 0, SRCCOPY);
}

LRESULT CALLBACK SplashWndProc(HWND hwnd, UINT msg, WPARAM wparam,
                               LPARAM lparam) noexcept {
  if (msg == WM_NCCREATE) {
    const auto* cs = reinterpret_cast<const CREATESTRUCTW*>(lparam);
    ::SetWindowLongPtrW(hwnd, GWLP_USERDATA,
                        reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
    return TRUE;
  }

  auto* state = reinterpret_cast<SplashRenderState*>(
      ::GetWindowLongPtrW(hwnd, GWLP_USERDATA));

  switch (msg) {
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT: {
      PAINTSTRUCT ps{};
      HDC hdc = ::BeginPaint(hwnd, &ps);
      if (hdc != nullptr && state != nullptr && state->card_dc != nullptr &&
          state->back_dc != nullptr) {
        PaintAnimatedFrame(hdc, state);
      }
      ::EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_TIMER:
      if (wparam == kAnimTimerId && state != nullptr) {
        state->phase += 0.028f;
        if (state->phase >= 1.0f) {
          state->phase -= 1.0f;
        }
        ::InvalidateRect(hwnd, nullptr, FALSE);
        return 0;
      }
      break;
    case kMsgCloseSplash:
      ::KillTimer(hwnd, kAnimTimerId);
      ::DestroyWindow(hwnd);
      return 0;
    case WM_DESTROY:
      ::KillTimer(hwnd, kAnimTimerId);
      ::PostQuitMessage(0);
      return 0;
  }

  return ::DefWindowProcW(hwnd, msg, wparam, lparam);
}

}  // namespace

void SplashWindow::LogStartupEvent(const char* event, const char* detail) {
  if (!event) {
    return;
  }
  wchar_t temp_dir[MAX_PATH] = {};
  const DWORD n = ::GetTempPathW(MAX_PATH, temp_dir);
  if (n == 0 || n >= MAX_PATH - 24) {
    return;
  }
  wchar_t log_path[MAX_PATH] = {};
  std::swprintf(log_path, MAX_PATH, L"%smailwing_startup.log", temp_dir);

  const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(
                      std::chrono::steady_clock::now() - g_process_start)
                      .count();
  char line[256] = {};
  const int len =
      (detail && detail[0] != '\0')
          ? std::snprintf(line, sizeof(line), "[%lldms] %s (%s)\r\n", ms, event,
                          detail)
          : std::snprintf(line, sizeof(line), "[%lldms] %s\r\n", ms, event);
  if (len <= 0) {
    return;
  }

  std::lock_guard<std::mutex> lock(g_log_mutex);
  const DWORD disposition = g_log_initialized ? OPEN_ALWAYS : CREATE_ALWAYS;
  g_log_initialized = true;
  HANDLE h = ::CreateFileW(log_path, GENERIC_WRITE,
                           FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                           disposition, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (h == INVALID_HANDLE_VALUE) {
    return;
  }
  ::SetFilePointerEx(h, LARGE_INTEGER{}, nullptr, FILE_END);
  DWORD written = 0;
  ::WriteFile(h, line, static_cast<DWORD>(len), &written, nullptr);
  ::CloseHandle(h);
}

SplashWindow::~SplashWindow() {
  Close();
}

void SplashWindow::Show(HINSTANCE instance) {
  if (worker_.joinable()) {
    return;
  }

  close_requested_.store(false, std::memory_order_release);
  has_shown_at_.store(false, std::memory_order_release);
  hwnd_.store(nullptr, std::memory_order_release);
  auto ready = std::make_shared<ReadySignal>();

  worker_ = std::thread([this, instance, ready]() {
    const HRESULT com_hr =
        ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    Gdiplus::GdiplusStartupInput gdip_input;
    ULONG_PTR gdip_token = 0;
    const bool gdip_ok =
        Gdiplus::GdiplusStartup(&gdip_token, &gdip_input, nullptr) ==
        Gdiplus::Ok;
    if (!gdip_ok) {
      LogStartupEvent("splash_gdip_failed");
      ready->Notify();
      if (SUCCEEDED(com_hr)) {
        ::CoUninitialize();
      }
      return;
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = SplashWndProc;
    wc.hInstance = instance;
    wc.hCursor = ::LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = nullptr;
    wc.lpszClassName = kSplashClassName;
    ::RegisterClassExW(&wc);

    const TargetPlacement placement = ResolveTargetPlacement();
    const int dpi = GetMonitorDpi(placement.monitor);
    const int px = static_cast<int>(268.0 * dpi / 96.0);

    RECT work_area{0, 0, ::GetSystemMetrics(SM_CXSCREEN),
                   ::GetSystemMetrics(SM_CYSCREEN)};
    MONITORINFO mi{};
    mi.cbSize = sizeof(mi);
    if (::GetMonitorInfoW(placement.monitor, &mi)) {
      work_area = mi.rcWork;
    }

    const RECT target =
        placement.has_saved_bounds ? placement.anchor_rect : work_area;
    int x = target.left + ((target.right - target.left) - px) / 2;
    int y = target.top + ((target.bottom - target.top) - px) / 2;
    const int max_x = (std::max)(work_area.left, work_area.right - px);
    const int max_y = (std::max)(work_area.top, work_area.bottom - px);
    x = (std::max)(static_cast<int>(work_area.left), (std::min)(x, max_x));
    y = (std::max)(static_cast<int>(work_area.top), (std::min)(y, max_y));

    SplashRenderState state{};
    state.px = px;

    HDC screen_dc = ::GetDC(nullptr);
    state.card_dc = ::CreateCompatibleDC(screen_dc);
    state.back_dc = ::CreateCompatibleDC(screen_dc);

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = px;
    bmi.bmiHeader.biHeight = -px;
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    void* card_bits = nullptr;
    void* back_bits = nullptr;
    state.card_bmp = ::CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS,
                                        &card_bits, nullptr, 0);
    state.back_bmp = ::CreateDIBSection(screen_dc, &bmi, DIB_RGB_COLORS,
                                        &back_bits, nullptr, 0);
    if (screen_dc != nullptr) {
      ::ReleaseDC(nullptr, screen_dc);
    }

    if (state.card_dc != nullptr && state.back_dc != nullptr &&
        state.card_bmp != nullptr && state.back_bmp != nullptr) {
      state.old_card_bmp = ::SelectObject(state.card_dc, state.card_bmp);
      state.old_back_bmp = ::SelectObject(state.back_dc, state.back_bmp);
      const bool logo_drawn = RenderStaticSplashCard(&state, instance);

      // Create without WS_VISIBLE so Win11 rounding/border apply before display.
      HWND hwnd = ::CreateWindowExW(
          WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE,
          kSplashClassName, L"MailWing", WS_POPUP, x, y, px, px, nullptr,
          nullptr, instance, &state);
      if (hwnd != nullptr) {
        ApplySplashWindowFrame(hwnd, px);
        hwnd_.store(hwnd, std::memory_order_release);

        ::ShowWindow(hwnd, SW_SHOWNOACTIVATE);
        ::SetWindowPos(hwnd, HWND_TOPMOST, x, y, px, px,
                       SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE |
                           SWP_SHOWWINDOW);
        ::InvalidateRect(hwnd, nullptr, FALSE);
        ::UpdateWindow(hwnd);
        ::DwmFlush();

        shown_at_ = std::chrono::steady_clock::now();
        has_shown_at_.store(true, std::memory_order_release);
        ::SetTimer(hwnd, kAnimTimerId, 33, nullptr);

        char detail[128] = {};
        std::snprintf(detail, sizeof(detail),
                      "x=%d,y=%d,px=%d,dpi=%d,logo=%d,saved=%d", x, y, px, dpi,
                      logo_drawn ? 1 : 0, placement.has_saved_bounds ? 1 : 0);
        LogStartupEvent("splash_shown", detail);

        if (close_requested_.load(std::memory_order_acquire)) {
          ::PostMessageW(hwnd, kMsgCloseSplash, 0, 0);
        }
        ready->Notify();

        MSG msg{};
        while (::GetMessageW(&msg, nullptr, 0, 0) > 0) {
          ::TranslateMessage(&msg);
          ::DispatchMessageW(&msg);
        }
        hwnd_.store(nullptr, std::memory_order_release);
      } else {
        LogStartupEvent("splash_createwindow_failed");
        ready->Notify();
      }
    } else {
      LogStartupEvent("splash_gdi_alloc_failed");
      ready->Notify();
    }

    if (state.card_dc != nullptr) {
      if (state.old_card_bmp != nullptr) {
        ::SelectObject(state.card_dc, state.old_card_bmp);
      }
      ::DeleteDC(state.card_dc);
    }
    if (state.back_dc != nullptr) {
      if (state.old_back_bmp != nullptr) {
        ::SelectObject(state.back_dc, state.old_back_bmp);
      }
      ::DeleteDC(state.back_dc);
    }
    if (state.card_bmp != nullptr) {
      ::DeleteObject(state.card_bmp);
    }
    if (state.back_bmp != nullptr) {
      ::DeleteObject(state.back_bmp);
    }

    Gdiplus::GdiplusShutdown(gdip_token);
    if (SUCCEEDED(com_hr)) {
      ::CoUninitialize();
    }
  });

  std::unique_lock<std::mutex> lock(ready->mutex);
  ready->cv.wait_for(lock, std::chrono::milliseconds(600),
                     [&ready]() { return ready->done; });
}

void SplashWindow::Close() {
  const bool already_requested =
      close_requested_.exchange(true, std::memory_order_acq_rel);
  if (already_requested) {
    if (worker_.joinable()) {
      worker_.join();
    }
    return;
  }

  if (has_shown_at_.load(std::memory_order_acquire)) {
    const auto elapsed = std::chrono::duration_cast<std::chrono::milliseconds>(
                             std::chrono::steady_clock::now() - shown_at_)
                             .count();
    if (elapsed >= 0 && elapsed < kMinSplashDwellMs) {
      std::this_thread::sleep_for(
          std::chrono::milliseconds(kMinSplashDwellMs - elapsed));
    }
  }

  if (HWND h = hwnd_.load(std::memory_order_acquire)) {
    ::PostMessageW(h, kMsgCloseSplash, 0, 0);
  }
  if (worker_.joinable()) {
    worker_.join();
  }
  LogStartupEvent("splash_closed");
}
