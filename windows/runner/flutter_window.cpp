#include "flutter_window.h"

#include <commdlg.h>
#include <dwmapi.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <wincrypt.h>
#include <windowsx.h>

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "flutter/generated_plugin_registrant.h"
#include "splash_window.h"
#include <webview_flutter_windows/webview_windows_plugin.h>

namespace {

struct ACCENT_POLICY {
  int AccentState;
  int AccentFlags;
  unsigned int GradientColor;
  int AnimationId;
};

struct WINDOWCOMPOSITIONATTRIBDATA {
  int Attrib;
  void* pvData;
  size_t cbData;
};

void EnableFrostedGlassBackdrop(HWND hwnd) {
  MARGINS margins = {-1, -1, -1, -1};
  ::DwmExtendFrameIntoClientArea(hwnd, &margins);

  bool acrylicApplied = false;
  if (HMODULE dwm = ::LoadLibraryW(L"dwmapi.dll")) {
    using DwmSetAttrFn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
    if (auto fn = reinterpret_cast<DwmSetAttrFn>(
            ::GetProcAddress(dwm, "DwmSetWindowAttribute"))) {
      BOOL dark = TRUE;
      fn(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark, sizeof(dark));

      DWORD corner = 2 /* DWMWCP_ROUND */;
      fn(hwnd, 33 /* DWMWA_WINDOW_CORNER_PREFERENCE */, &corner, sizeof(corner));

      DWORD backdrop = 3 /* DWMSBT_TRANSIENTWINDOW (Acrylic) */;
      HRESULT hr =
          fn(hwnd, 38 /* DWMWA_SYSTEMBACKDROP_TYPE */, &backdrop, sizeof(backdrop));
      acrylicApplied = SUCCEEDED(hr);
    }
    ::FreeLibrary(dwm);
  }

  if (!acrylicApplied) {
    if (HMODULE user32 = ::GetModuleHandleW(L"user32.dll")) {
      using SetCompFn = BOOL(WINAPI*)(HWND, WINDOWCOMPOSITIONATTRIBDATA*);
      if (auto setComp = reinterpret_cast<SetCompFn>(
              ::GetProcAddress(user32, "SetWindowCompositionAttribute"))) {
        ACCENT_POLICY accent = {4 /* ACCENT_ENABLE_ACRYLICBLURBEHIND */, 0,
                                0xD01A110C, 0};
        WINDOWCOMPOSITIONATTRIBDATA data = {19 /* WCA_ACCENT_POLICY */, &accent,
                                            sizeof(accent)};
        setComp(hwnd, &data);
      }
    }
  }
}

std::string WideToUtf8(const wchar_t* wide) {
  if (!wide || wide[0] == L'\0') {
    return {};
  }
  int bytes_needed = ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, nullptr, 0,
                                           nullptr, nullptr);
  if (bytes_needed <= 1) {
    return {};
  }
  std::string utf8(static_cast<size_t>(bytes_needed - 1), '\0');
  ::WideCharToMultiByte(CP_UTF8, 0, wide, -1, &utf8[0], bytes_needed, nullptr,
                        nullptr);
  return utf8;
}

std::wstring Utf8ToWide(const std::string& utf8) {
  if (utf8.empty()) {
    return {};
  }
  int chars_needed = ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1,
                                           nullptr, 0);
  if (chars_needed <= 1) {
    return {};
  }
  std::wstring wide(static_cast<size_t>(chars_needed - 1), L'\0');
  ::MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), -1, &wide[0], chars_needed);
  return wide;
}

std::string Base64Encode(const BYTE* data, DWORD len) {
  if (!data || len == 0) {
    return {};
  }
  DWORD needed = 0;
  if (!::CryptBinaryToStringA(data, len,
                              CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF,
                              nullptr, &needed)) {
    return {};
  }
  std::string out(static_cast<size_t>(needed), '\0');
  if (!::CryptBinaryToStringA(data, len,
                              CRYPT_STRING_BASE64 | CRYPT_STRING_NOCRLF,
                              &out[0], &needed)) {
    return {};
  }
  while (!out.empty() && out.back() == '\0') {
    out.pop_back();
  }
  return out;
}

std::vector<BYTE> Base64Decode(const std::string& b64) {
  if (b64.empty()) {
    return {};
  }
  DWORD needed = 0;
  if (!::CryptStringToBinaryA(b64.c_str(), static_cast<DWORD>(b64.size()),
                              CRYPT_STRING_BASE64, nullptr, &needed, nullptr,
                              nullptr)) {
    return {};
  }
  std::vector<BYTE> out(needed);
  if (!::CryptStringToBinaryA(b64.c_str(), static_cast<DWORD>(b64.size()),
                              CRYPT_STRING_BASE64, out.data(), &needed, nullptr,
                              nullptr)) {
    return {};
  }
  out.resize(needed);
  return out;
}

std::optional<std::string> DpapiProtect(const std::string& plaintext) {
  if (plaintext.empty()) {
    return std::string();
  }
  DATA_BLOB in_blob{};
  in_blob.pbData =
      reinterpret_cast<BYTE*>(const_cast<char*>(plaintext.data()));
  in_blob.cbData = static_cast<DWORD>(plaintext.size());
  DATA_BLOB out_blob{};
  if (!::CryptProtectData(&in_blob, L"MailWingSecret", nullptr, nullptr,
                          nullptr, CRYPTPROTECT_UI_FORBIDDEN, &out_blob)) {
    return std::nullopt;
  }
  std::string encoded = Base64Encode(out_blob.pbData, out_blob.cbData);
  ::LocalFree(out_blob.pbData);
  if (encoded.empty()) {
    return std::nullopt;
  }
  return "dpapi:" + encoded;
}

std::optional<std::string> DpapiUnprotect(const std::string& token) {
  if (token.empty()) {
    return std::string();
  }
  const std::string prefix = "dpapi:";
  if (token.rfind(prefix, 0) != 0) {
    return std::nullopt;
  }
  auto raw = Base64Decode(token.substr(prefix.size()));
  if (raw.empty()) {
    return std::nullopt;
  }
  DATA_BLOB in_blob{};
  in_blob.pbData = raw.data();
  in_blob.cbData = static_cast<DWORD>(raw.size());
  DATA_BLOB out_blob{};
  if (!::CryptUnprotectData(&in_blob, nullptr, nullptr, nullptr, nullptr,
                            CRYPTPROTECT_UI_FORBIDDEN, &out_blob)) {
    return std::nullopt;
  }
  std::string plain(reinterpret_cast<const char*>(out_blob.pbData),
                    static_cast<size_t>(out_blob.cbData));
  ::SecureZeroMemory(out_blob.pbData, out_blob.cbData);
  ::LocalFree(out_blob.pbData);
  return plain;
}

constexpr const wchar_t kRunRegKey[] =
    L"Software\\Microsoft\\Windows\\CurrentVersion\\Run";
constexpr const wchar_t kRunValueName[] = L"MailWing";

bool GetAutostartEnabled() {
  HKEY hkey = nullptr;
  if (::RegOpenKeyExW(HKEY_CURRENT_USER, kRunRegKey, 0, KEY_READ, &hkey) !=
      ERROR_SUCCESS) {
    return false;
  }
  DWORD type = 0;
  DWORD size = 0;
  LONG status =
      ::RegQueryValueExW(hkey, kRunValueName, nullptr, &type, nullptr, &size);
  ::RegCloseKey(hkey);
  return status == ERROR_SUCCESS && type == REG_SZ && size > sizeof(wchar_t);
}

bool SetAutostartEnabled(bool enabled) {
  HKEY hkey = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, kRunRegKey, 0, nullptr, 0, KEY_WRITE,
                        nullptr, &hkey, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  LONG status = ERROR_SUCCESS;
  if (enabled) {
    wchar_t exe_path[MAX_PATH] = {};
    DWORD len = ::GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
    if (len == 0 || len >= MAX_PATH) {
      ::RegCloseKey(hkey);
      return false;
    }
    std::wstring quoted = std::wstring(L"\"") + exe_path + L"\"";
    status = ::RegSetValueExW(
        hkey, kRunValueName, 0, REG_SZ,
        reinterpret_cast<const BYTE*>(quoted.c_str()),
        static_cast<DWORD>((quoted.size() + 1) * sizeof(wchar_t)));
  } else {
    status = ::RegDeleteValueW(hkey, kRunValueName);
    if (status == ERROR_FILE_NOT_FOUND) {
      status = ERROR_SUCCESS;
    }
  }
  ::RegCloseKey(hkey);
  return status == ERROR_SUCCESS;
}

std::optional<std::string> PickFileDialogUtf8(HWND owner) {
  wchar_t file_buf[MAX_PATH] = {};
  OPENFILENAMEW ofn = {};
  ofn.lStructSize = sizeof(ofn);
  ofn.hwndOwner = owner;
  ofn.lpstrFilter = L"All Files (*.*)\0*.*\0";
  ofn.lpstrFile = file_buf;
  ofn.nMaxFile = MAX_PATH;
  ofn.Flags = OFN_PATHMUSTEXIST | OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
  if (!::GetOpenFileNameW(&ofn)) {
    return std::nullopt;
  }
  std::string utf8 = WideToUtf8(file_buf);
  return utf8.empty() ? std::nullopt : std::optional<std::string>(utf8);
}

constexpr UINT kMsgDeferredForceRedraw = WM_APP + 101;
constexpr UINT_PTR kSplashFallbackTimerId = 7001;

std::string SanitizeFilenameUtf8(const std::string& raw) {
  std::string out;
  out.reserve(raw.size());
  for (unsigned char c : raw) {
    if (c < 0x20 || c == ':' || c == '/' || c == '\\' || c == '*' ||
        c == '?' || c == '"' || c == '<' || c == '>' || c == '|') {
      out.push_back('_');
    } else {
      out.push_back(static_cast<char>(c));
    }
  }
  return out.empty() ? "attachment.bin" : out;
}

std::optional<std::string> SaveFileDialogUtf8(
    HWND owner, const std::string& suggested_name) {
  wchar_t file_buf[MAX_PATH] = {};
  std::wstring wide_name = Utf8ToWide(SanitizeFilenameUtf8(suggested_name));
  if (!wide_name.empty()) {
    wcsncpy_s(file_buf, MAX_PATH, wide_name.c_str(), _TRUNCATE);
  }
  OPENFILENAMEW ofn = {};
  ofn.lStructSize = sizeof(ofn);
  ofn.hwndOwner = owner;
  ofn.lpstrFilter = L"All Files (*.*)\0*.*\0";
  ofn.lpstrFile = file_buf;
  ofn.nMaxFile = MAX_PATH;
  ofn.Flags = OFN_OVERWRITEPROMPT | OFN_NOCHANGEDIR;
  if (!::GetSaveFileNameW(&ofn)) {
    return std::nullopt;
  }
  std::string utf8 = WideToUtf8(file_buf);
  return utf8.empty() ? std::nullopt : std::optional<std::string>(utf8);
}

std::string ReadStringArg(const flutter::MethodCall<flutter::EncodableValue>& call,
                          const char* key) {
  if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<std::string>(&it->second)) {
        return *val;
      }
    }
  }
  return {};
}

bool ReadBoolArg(const flutter::MethodCall<flutter::EncodableValue>& call,
                 const char* key) {
  if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
    auto it = args->find(flutter::EncodableValue(key));
    if (it != args->end()) {
      if (const auto* val = std::get_if<bool>(&it->second)) {
        return *val;
      }
    }
  }
  return false;
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void FlutterWindow::SetOnWindowShownCallback(std::function<void()> callback) {
  on_window_shown_ = std::move(callback);
}

void FlutterWindow::RevealMainWindow() {
  if (main_window_shown_) {
    return;
  }
  main_window_shown_ = true;
  SplashWindow::LogStartupEvent("reveal_main_window");
  if (GetHandle() != nullptr) {
    ::KillTimer(GetHandle(), kSplashFallbackTimerId);
  }
  this->Show();
  if (GetHandle() != nullptr) {
    ::BringWindowToTop(GetHandle());
    ::SetForegroundWindow(GetHandle());
    ::PostMessageW(GetHandle(), kMsgDeferredForceRedraw, 0, 0);
    ::UpdateWindow(GetHandle());
    ::DwmFlush();
  }
  if (on_window_shown_) {
    auto cb = std::move(on_window_shown_);
    cb();
  }
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  WebviewWindowsPluginRegisterWithRegistrar(
      flutter_controller_->engine()->GetRegistrarForPlugin(
          "WebviewWindowsPlugin"));

  platform_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "ru.dimsotis.mailwing/platform",
          &flutter::StandardMethodCodec::GetInstance());

  platform_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& m = call.method_name();
        if (m == "windowStartDrag") {
          ::ReleaseCapture();
          ::SendMessageW(GetHandle(), WM_NCLBUTTONDOWN, HTCAPTION, 0);
          result->Success();
        } else if (m == "windowMinimize") {
          ::PostMessageW(GetHandle(), WM_SYSCOMMAND, SC_MINIMIZE, 0);
          result->Success();
        } else if (m == "windowToggleMaximize") {
          const WPARAM cmd =
              ::IsZoomed(GetHandle()) ? SC_RESTORE : SC_MAXIMIZE;
          ::PostMessageW(GetHandle(), WM_SYSCOMMAND, cmd, 0);
          result->Success();
        } else if (m == "windowClose") {
          ::PostMessageW(GetHandle(), WM_CLOSE, 0, 0);
          result->Success();
        } else if (m == "setWindowDarkMode") {
          BOOL dark = ReadBoolArg(call, "isDark") ? TRUE : FALSE;
          if (HMODULE dwm = ::LoadLibraryW(L"dwmapi.dll")) {
            using DwmSetAttrFn = HRESULT(WINAPI*)(HWND, DWORD, LPCVOID, DWORD);
            if (auto fn = reinterpret_cast<DwmSetAttrFn>(
                    ::GetProcAddress(dwm, "DwmSetWindowAttribute"))) {
              fn(GetHandle(), 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &dark,
                 sizeof(dark));
            }
            ::FreeLibrary(dwm);
          }
          result->Success();
        } else if (m == "notifyAppReady") {
          app_ready_notified_ = true;
          SplashWindow::LogStartupEvent("notify_app_ready");
          if (!main_window_shown_ && flutter_controller_ &&
              flutter_controller_->engine()) {
            flutter_controller_->engine()->SetNextFrameCallback([this]() {
              first_frame_rendered_ = true;
              RevealMainWindow();
            });
            flutter_controller_->ForceRedraw();
          }
          result->Success();
        } else if (m == "protectSecret") {
          auto plain = ReadStringArg(call, "value");
          auto enc = DpapiProtect(plain);
          if (enc.has_value()) {
            result->Success(flutter::EncodableValue(*enc));
          } else {
            result->Error("DPAPI_ERROR", "CryptProtectData failed");
          }
        } else if (m == "unprotectSecret") {
          auto token = ReadStringArg(call, "value");
          auto plain = DpapiUnprotect(token);
          if (plain.has_value()) {
            result->Success(flutter::EncodableValue(*plain));
          } else {
            result->Error("DPAPI_ERROR", "CryptUnprotectData failed");
          }
        } else if (m == "getAutostart") {
          result->Success(flutter::EncodableValue(GetAutostartEnabled()));
        } else if (m == "setAutostart") {
          bool ok = SetAutostartEnabled(ReadBoolArg(call, "enabled"));
          result->Success(flutter::EncodableValue(ok));
        } else if (m == "pickAttachment") {
          auto picked = PickFileDialogUtf8(GetHandle());
          if (picked.has_value()) {
            result->Success(flutter::EncodableValue(*picked));
          } else {
            result->Success();
          }
        } else if (m == "saveAttachment") {
          auto suggested = ReadStringArg(call, "suggestedName");
          auto saved = SaveFileDialogUtf8(GetHandle(), suggested);
          if (saved.has_value()) {
            result->Success(flutter::EncodableValue(*saved));
          } else {
            result->Success();
          }
        } else if (m == "openUrl") {
          auto url = ReadStringArg(call, "url");
          if (url.rfind("https://", 0) == 0 || url.rfind("http://", 0) == 0 ||
              url.rfind("mailto:", 0) == 0) {
            std::wstring wide_url = Utf8ToWide(url);
            ::ShellExecuteW(GetHandle(), L"open", wide_url.c_str(), nullptr,
                            nullptr, SW_SHOWNORMAL);
            result->Success(flutter::EncodableValue(true));
          } else {
            result->Success(flutter::EncodableValue(false));
          }
        } else {
          result->NotImplemented();
        }
      });

  HWND child_hwnd = flutter_controller_->view()->GetNativeWindow();
  SetChildContent(child_hwnd);
  EnableFrostedGlassBackdrop(GetHandle());
  ::SetWindowPos(GetHandle(), nullptr, 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                     SWP_FRAMECHANGED);
  RECT updated_area = GetClientArea();
  const int inset = ::IsZoomed(GetHandle()) ? 0 : 3;
  ::MoveWindow(child_hwnd, updated_area.left + inset, updated_area.top + inset,
               (updated_area.right - updated_area.left) - inset * 2,
               (updated_area.bottom - updated_area.top) - inset * 2, TRUE);

  flutter_controller_->engine()->SetNextFrameCallback([this]() {
    first_frame_rendered_ = true;
    SplashWindow::LogStartupEvent("first_frame_cb");
    if (app_ready_notified_) {
      RevealMainWindow();
    } else if (GetHandle() != nullptr) {
      ::SetTimer(GetHandle(), kSplashFallbackTimerId, 15000, nullptr);
    }
  });

  flutter_controller_->ForceRedraw();
  SplashWindow::LogStartupEvent("on_create_done");
  return true;
}

void FlutterWindow::OnDestroy() {
  if (GetHandle() != nullptr) {
    ::KillTimer(GetHandle(), kSplashFallbackTimerId);
  }
  platform_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }
  Win32Window::OnDestroy();
}

LRESULT FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_TIMER:
      if (wparam == kSplashFallbackTimerId) {
        RevealMainWindow();
        return 0;
      }
      break;
    case kMsgDeferredForceRedraw:
      if (flutter_controller_ && flutter_controller_->view()) {
        HWND child = flutter_controller_->view()->GetNativeWindow();
        RECT rect = GetClientArea();
        const int inset = ::IsZoomed(hwnd) ? 0 : 3;
        const int w = (rect.right - rect.left) - inset * 2;
        const int h = (rect.bottom - rect.top) - inset * 2;
        if (child != nullptr && w > 0 && h > 0) {
          ::SetWindowPos(child, nullptr, rect.left + inset, rect.top + inset,
                         w, h, SWP_NOZORDER | SWP_NOACTIVATE | SWP_FRAMECHANGED);
          ::InvalidateRect(child, nullptr, FALSE);
        }
        flutter_controller_->ForceRedraw();
      }
      return 0;
  }

  LRESULT lr = Win32Window::MessageHandler(hwnd, message, wparam, lparam);

  if ((message == WM_SIZE && wparam != SIZE_MINIMIZED) ||
      message == WM_EXITSIZEMOVE ||
      (message == WM_ACTIVATE && LOWORD(wparam) != WA_INACTIVE)) {
    if (flutter_controller_) {
      flutter_controller_->ForceRedraw();
      ::PostMessageW(hwnd, kMsgDeferredForceRedraw, 0, 0);
    }
  }
  return lr;
}
