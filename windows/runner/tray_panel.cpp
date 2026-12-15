#include "tray_panel.h"

#include <flutter_windows.h>
#include <shellapi.h>

#include <string>

#include "resource.h"

namespace {

// 面板逻辑尺寸；实际像素按所在显示器的 DPI 缩放。
constexpr int kPanelWidth = 260;
constexpr int kPanelHeight = 196;
constexpr wchar_t kPanelClass[] = L"CROON_TRAY_PANEL";

// 托盘图标：通知区回调消息和承载它的消息窗口。
constexpr wchar_t kTrayHostClass[] = L"CROON_TRAY_HOST";
constexpr UINT kTrayCallbackMessage = WM_APP + 71;
constexpr UINT kTrayIconId = 1;

int ReadInt(const flutter::EncodableMap& map, const char* key, int fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* value = std::get_if<int32_t>(&it->second)) return *value;
  if (auto* value = std::get_if<int64_t>(&it->second)) {
    return static_cast<int>(*value);
  }
  return fallback;
}

std::string Utf8FromWide(const std::wstring& text) {
  if (text.empty()) return std::string();
  const int size = WideCharToMultiByte(CP_UTF8, 0, text.c_str(),
                                       static_cast<int>(text.size()), nullptr, 0,
                                       nullptr, nullptr);
  std::string result(static_cast<size_t>(size), '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                      result.data(), size, nullptr, nullptr);
  return result;
}

std::wstring WideFromUtf8(const std::string& text) {
  if (text.empty()) return std::wstring();
  const int size = MultiByteToWideChar(CP_UTF8, 0, text.c_str(),
                                       static_cast<int>(text.size()), nullptr, 0);
  std::wstring result(static_cast<size_t>(size), L'\0');
  MultiByteToWideChar(CP_UTF8, 0, text.c_str(), static_cast<int>(text.size()),
                      result.data(), size);
  return result;
}

std::string ReadString(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return std::string();
  if (auto* value = std::get_if<std::string>(&it->second)) return *value;
  return std::string();
}

LRESULT CALLBACK TrayHostProc(HWND window, UINT message, WPARAM wparam,
                              LPARAM lparam) {
  if (message == kTrayCallbackMessage) {
    TrayPanel::GetInstance()->HandleTrayMessage(wparam, lparam);
    return 0;
  }
  return DefWindowProc(window, message, wparam, lparam);
}

}  // namespace

// static
TrayPanel* TrayPanel::GetInstance() {
  static TrayPanel instance;
  return &instance;
}

void TrayPanel::AttachMainEngine(flutter::FlutterEngine* engine,
                                 HWND main_window) {
  main_window_ = main_window;
  main_channel_ = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      engine->messenger(), "croon/tray",
      &flutter::StandardMethodCodec::GetInstance());
  main_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto* args =
            std::get_if<flutter::EncodableMap>(call.arguments());
        if (call.method_name() == "show") {
          flutter::EncodableMap state;
          if (args != nullptr) {
            auto it = args->find(flutter::EncodableValue("state"));
            if (it != args->end()) {
              if (auto* map = std::get_if<flutter::EncodableMap>(&it->second)) {
                state = *map;
              }
            }
          }
          Show(state);
          result->Success();
          return;
        }
        if (call.method_name() == "enable") {
          std::wstring tooltip = L"沐声";
          if (args != nullptr) {
            const auto text = ReadString(*args, "tooltip");
            if (!text.empty()) tooltip = WideFromUtf8(text);
          }
          result->Success(flutter::EncodableValue(InstallTrayIcon(tooltip)));
          return;
        }
        if (call.method_name() == "disable") {
          RemoveTrayIcon();
          result->Success();
          return;
        }
        if (call.method_name() == "state") {
          if (args != nullptr) UpdateState(*args);
          result->Success();
          return;
        }
        if (call.method_name() == "hide") {
          Hide();
          result->Success();
          return;
        }
        result->NotImplemented();
      });
}

bool TrayPanel::InstallTrayIcon(const std::wstring& tooltip) {
  if (tray_window_ != nullptr) {
    tooltip_ = tooltip;
    NOTIFYICONDATAW data = {};
    data.cbSize = sizeof(NOTIFYICONDATAW);
    data.hWnd = tray_window_;
    data.uID = kTrayIconId;
    data.uFlags = NIF_TIP | NIF_SHOWTIP;
    lstrcpynW(data.szTip, tooltip_.c_str(),
              static_cast<int>(std::size(data.szTip)));
    Shell_NotifyIconW(NIM_MODIFY, &data);
    return true;
  }

  WNDCLASSEXW window_class = {};
  window_class.cbSize = sizeof(WNDCLASSEXW);
  window_class.lpfnWndProc = TrayHostProc;
  window_class.hInstance = GetModuleHandle(nullptr);
  window_class.lpszClassName = kTrayHostClass;
  RegisterClassExW(&window_class);  // 已经注册过时返回 0，可以忽略。

  // 只收消息的窗口，不参与布局也不出现在任务栏。
  tray_window_ = CreateWindowExW(0, kTrayHostClass, L"", 0, 0, 0, 0, 0,
                                 HWND_MESSAGE, nullptr, GetModuleHandle(nullptr),
                                 nullptr);
  if (tray_window_ == nullptr) return false;

  tooltip_ = tooltip;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(NOTIFYICONDATAW);
  data.hWnd = tray_window_;
  data.uID = kTrayIconId;
  data.uFlags = NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP;
  data.uCallbackMessage = kTrayCallbackMessage;
  data.hIcon = static_cast<HICON>(
      LoadImageW(GetModuleHandle(nullptr), MAKEINTRESOURCEW(IDI_APP_ICON),
                 IMAGE_ICON, GetSystemMetrics(SM_CXSMICON),
                 GetSystemMetrics(SM_CYSMICON), LR_DEFAULTCOLOR));
  if (data.hIcon == nullptr) {
    data.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
  }
  lstrcpynW(data.szTip, tooltip_.c_str(),
            static_cast<int>(std::size(data.szTip)));
  if (!Shell_NotifyIconW(NIM_ADD, &data)) {
    DestroyWindow(tray_window_);
    tray_window_ = nullptr;
    return false;
  }
  data.uVersion = NOTIFYICON_VERSION_4;
  Shell_NotifyIconW(NIM_SETVERSION, &data);
  return true;
}

void TrayPanel::RemoveTrayIcon() {
  if (tray_window_ == nullptr) return;
  NOTIFYICONDATAW data = {};
  data.cbSize = sizeof(NOTIFYICONDATAW);
  data.hWnd = tray_window_;
  data.uID = kTrayIconId;
  Shell_NotifyIconW(NIM_DELETE, &data);
  DestroyWindow(tray_window_);
  tray_window_ = nullptr;
}

void TrayPanel::HandleTrayMessage(WPARAM wparam, LPARAM lparam) {
  // 通知图标版本 4 下，鼠标事件在 LOWORD(lparam)，坐标在 wparam。
  const UINT event = LOWORD(lparam);
  switch (event) {
    case WM_LBUTTONUP:
    case NIN_SELECT:
    case NIN_KEYSELECT:
      ShowMainWindow();
      break;
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      // 让 Dart 侧带一份最新状态再弹面板。
      if (main_channel_ != nullptr) {
        main_channel_->InvokeMethod("showPanel", nullptr);
      }
      break;
    default:
      break;
  }
}

bool TrayPanel::EnsureWindow() {
  if (window_ != nullptr) return true;

  WNDCLASSEXW window_class = {};
  window_class.cbSize = sizeof(WNDCLASSEXW);
  window_class.style = CS_HREDRAW | CS_VREDRAW;
  window_class.lpfnWndProc = WindowProcThunk;
  window_class.hInstance = GetModuleHandle(nullptr);
  window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
  window_class.hbrBackground = nullptr;
  window_class.lpszClassName = kPanelClass;
  RegisterClassExW(&window_class);  // 已经注册过时返回 0，可以忽略。

  window_ = CreateWindowExW(
      WS_EX_TOOLWINDOW | WS_EX_TOPMOST, kPanelClass, L"", WS_POPUP, 0, 0,
      kPanelWidth, kPanelHeight, nullptr, nullptr, GetModuleHandle(nullptr),
      this);
  if (window_ == nullptr) return false;

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments({"tray-panel"});
  controller_ = std::make_unique<flutter::FlutterViewController>(
      kPanelWidth, kPanelHeight, project);
  if (!controller_->engine() || !controller_->view()) {
    DestroyWindow(window_);
    window_ = nullptr;
    return false;
  }

  panel_channel_ = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      controller_->engine()->messenger(), "croon/tray_panel",
      &flutter::StandardMethodCodec::GetInstance());
  panel_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const auto& method = call.method_name();
        if (method == "ready") {
          SendStateToPanel();
          result->Success();
          return;
        }
        if (method == "hide") {
          Hide();
          result->Success();
          return;
        }
        // 其余都是播放操作，原样转给主窗口的 Dart 侧。
        if (main_channel_ != nullptr && call.arguments() != nullptr) {
          main_channel_->InvokeMethod(
              method, std::make_unique<flutter::EncodableValue>(
                          *call.arguments()));
        }
        result->Success();
      });

  HWND view = controller_->view()->GetNativeWindow();
  SetParent(view, window_);
  ResizeFlutterView(kPanelWidth, kPanelHeight);
  return true;
}

void TrayPanel::ResizeFlutterView(int width, int height) {
  if (controller_ == nullptr) return;
  HWND view = controller_->view()->GetNativeWindow();
  if (view == nullptr) return;
  MoveWindow(view, 0, 0, width, height, TRUE);
}

void TrayPanel::Show(const flutter::EncodableMap& state) {
  state_ = state;
  if (!EnsureWindow()) return;

  POINT cursor;
  GetCursorPos(&cursor);

  HMONITOR monitor = MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST);
  const UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  const double scale = dpi / 96.0;
  const int width = static_cast<int>(kPanelWidth * scale);
  const int height = static_cast<int>(kPanelHeight * scale);

  MONITORINFO info = {sizeof(MONITORINFO)};
  GetMonitorInfo(monitor, &info);

  // 以图标为中心水平对齐，向上展开；贴边时再收进工作区。
  int left = cursor.x - width / 2;
  int top = cursor.y - height - static_cast<int>(8 * scale);
  if (left < info.rcWork.left) left = info.rcWork.left;
  if (top < info.rcWork.top) top = info.rcWork.top;
  if (left + width > info.rcWork.right) left = info.rcWork.right - width;
  if (top + height > info.rcWork.bottom) top = info.rcWork.bottom - height;

  SetWindowPos(window_, HWND_TOPMOST, left, top, width, height,
               SWP_NOACTIVATE | SWP_SHOWWINDOW);
  ResizeFlutterView(width, height);
  ShowWindow(window_, SW_SHOWNORMAL);
  SetForegroundWindow(window_);
  visible_ = true;
  SendStateToPanel();
}

void TrayPanel::Hide() {
  if (window_ == nullptr) return;
  ShowWindow(window_, SW_HIDE);
  visible_ = false;
}

void TrayPanel::UpdateState(const flutter::EncodableMap& state) {
  state_ = state;
  if (visible_) SendStateToPanel();
}

void TrayPanel::SendStateToPanel() {
  if (panel_channel_ == nullptr) return;
  panel_channel_->InvokeMethod(
      "state", std::make_unique<flutter::EncodableValue>(state_));
}

void TrayPanel::ShowMainWindow() {
  if (main_channel_ != nullptr) {
    main_channel_->InvokeMethod("showMain", nullptr);
  }
}

// static
LRESULT CALLBACK TrayPanel::WindowProcThunk(HWND window, UINT message,
                                            WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    auto* create = reinterpret_cast<CREATESTRUCT*>(lparam);
    auto* that = static_cast<TrayPanel*>(create->lpCreateParams);
    SetWindowLongPtr(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(that));
    return TRUE;
  }
  auto* that =
      reinterpret_cast<TrayPanel*>(GetWindowLongPtr(window, GWLP_USERDATA));
  if (that != nullptr) return that->WindowProc(window, message, wparam, lparam);
  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT TrayPanel::WindowProc(HWND window, UINT message, WPARAM wparam,
                              LPARAM lparam) {
  switch (message) {
    case WM_ACTIVATE:
      // 点到面板以外的地方就收起，行为跟系统托盘菜单一致。
      if (LOWORD(wparam) == WA_INACTIVE) {
        Hide();
        // 激活的是主窗口时，让它的 Flutter 视图正常收到消息。
        return 0;
      }
      break;
    case WM_SIZE:
      ResizeFlutterView(LOWORD(lparam), HIWORD(lparam));
      return 0;
    case WM_MOUSEACTIVATE:
      return MA_ACTIVATE;
    case WM_ERASEBKGND:
      return 1;
    case WM_CLOSE:
      Hide();
      return 0;
    case WM_DESTROY:
      window_ = nullptr;
      controller_.reset();
      return 0;
    default:
      break;
  }
  return DefWindowProc(window, message, wparam, lparam);
}
