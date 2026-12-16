#include "tray_panel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>
#include <shellapi.h>
#include <windowsx.h>

#include <algorithm>
#include <cmath>
#include <string>

#include "resource.h"

namespace {

constexpr wchar_t kTrayHostClass[] = L"CROON_TRAY_HOST";
constexpr wchar_t kMenuClass[] = L"CROON_TRAY_MENU";
constexpr UINT kTrayCallbackMessage = WM_APP + 71;
constexpr UINT kTrayIconId = 1;
constexpr UINT_PTR kOutsideClickTimer = 1;
constexpr UINT kOutsideClickDelayMs = 60;
constexpr ULONGLONG kOutsideClickGraceMs = 250;

// 逻辑尺寸（再按 DPI 缩放）。宽高和原来 Flutter 面板一致。
constexpr float kPanelWidth = 260.0f;
constexpr float kPad = 8.0f;
constexpr float kTitleHeight = 36.0f;
constexpr float kControlsHeight = 46.0f;
constexpr float kVolumeHeight = 38.0f;
constexpr float kDividerHeight = 1.0f;
constexpr float kRowHeight = 30.0f;
constexpr float kPanelHeight = kPad * 2 + kTitleHeight + kControlsHeight +
                                kVolumeHeight + kDividerHeight +
                                kRowHeight * 2;

// 图标来自系统自带的 Segoe MDL2 Assets。
constexpr wchar_t kGlyphHeart[] = L"";
constexpr wchar_t kGlyphHeartFilled[] = L"";
constexpr wchar_t kGlyphPlay[] = L"";
constexpr wchar_t kGlyphPause[] = L"";
constexpr wchar_t kGlyphPrevious[] = L"";
constexpr wchar_t kGlyphNext[] = L"";
constexpr wchar_t kGlyphVolume[] = L"";
constexpr wchar_t kGlyphOpen[] = L"";
constexpr wchar_t kGlyphPower[] = L"";

std::string ReadString(const flutter::EncodableMap& map, const char* key) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return std::string();
  if (auto* value = std::get_if<std::string>(&it->second)) return *value;
  return std::string();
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

bool ReadBool(const flutter::EncodableMap& map, const char* key, bool fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* value = std::get_if<bool>(&it->second)) return *value;
  return fallback;
}

double ReadDouble(const flutter::EncodableMap& map, const char* key,
                  double fallback) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return fallback;
  if (auto* value = std::get_if<double>(&it->second)) return *value;
  if (auto* value = std::get_if<int32_t>(&it->second)) {
    return static_cast<double>(*value);
  }
  if (auto* value = std::get_if<int64_t>(&it->second)) {
    return static_cast<double>(*value);
  }
  return fallback;
}

bool TryReadColor(const flutter::EncodableMap& map, const char* key,
                  Gdiplus::Color* out) {
  auto it = map.find(flutter::EncodableValue(key));
  if (it == map.end()) return false;
  int64_t value = 0;
  if (auto* wide = std::get_if<int64_t>(&it->second)) {
    value = *wide;
  } else if (auto* narrow = std::get_if<int32_t>(&it->second)) {
    value = *narrow;
  } else {
    return false;
  }
  const BYTE a = static_cast<BYTE>((value >> 24) & 0xff);
  const BYTE r = static_cast<BYTE>((value >> 16) & 0xff);
  const BYTE g = static_cast<BYTE>((value >> 8) & 0xff);
  const BYTE b = static_cast<BYTE>(value & 0xff);
  *out = Gdiplus::Color(a == 0 ? 255 : a, r, g, b);
  return true;
}

void MakeRoundedRect(Gdiplus::GraphicsPath* path,
                     const Gdiplus::RectF& rect, float radius) {
  const float diameter = radius * 2;
  const float right = rect.X + rect.Width;
  const float bottom = rect.Y + rect.Height;
  path->AddArc(rect.X, rect.Y, diameter, diameter, 180, 90);
  path->AddArc(right - diameter, rect.Y, diameter, diameter, 270, 90);
  path->AddArc(right - diameter, bottom - diameter, diameter, diameter, 0, 90);
  path->AddArc(rect.X, bottom - diameter, diameter, diameter, 90, 90);
  path->CloseFigure();
}

void DrawGlyph(Gdiplus::Graphics& graphics, const wchar_t* glyph, float size,
               const Gdiplus::RectF& rect, const Gdiplus::Color& color) {
  Gdiplus::FontFamily family(L"Segoe MDL2 Assets");
  if (!family.IsAvailable()) return;
  Gdiplus::Font font(&family, size, Gdiplus::FontStyleRegular,
                     Gdiplus::UnitPixel);
  Gdiplus::StringFormat format;
  format.SetAlignment(Gdiplus::StringAlignmentCenter);
  format.SetLineAlignment(Gdiplus::StringAlignmentCenter);
  format.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
  Gdiplus::SolidBrush brush(color);
  graphics.DrawString(glyph, -1, &font, rect, &format, &brush);
}

void DrawText(Gdiplus::Graphics& graphics, const std::wstring& text, float size,
              const Gdiplus::RectF& rect, const Gdiplus::Color& color,
              Gdiplus::StringAlignment align = Gdiplus::StringAlignmentNear,
              bool semibold = false) {
  if (text.empty()) return;
  Gdiplus::FontFamily yahei(L"Microsoft YaHei UI");
  Gdiplus::FontFamily segoe(L"Segoe UI");
  Gdiplus::FontFamily* family = yahei.IsAvailable() ? &yahei : &segoe;
  Gdiplus::Font font(family, size,
                     semibold ? Gdiplus::FontStyleBold
                              : Gdiplus::FontStyleRegular,
                     Gdiplus::UnitPixel);
  Gdiplus::StringFormat format;
  format.SetAlignment(align);
  format.SetLineAlignment(Gdiplus::StringAlignmentCenter);
  format.SetFormatFlags(Gdiplus::StringFormatFlagsNoWrap);
  format.SetTrimming(Gdiplus::StringTrimmingEllipsisCharacter);
  Gdiplus::SolidBrush brush(color);
  graphics.DrawString(text.c_str(), -1, &font, rect, &format, &brush);
}

void FillCircle(Gdiplus::Graphics& graphics, float cx, float cy, float radius,
                const Gdiplus::Color& color) {
  Gdiplus::SolidBrush brush(color);
  graphics.FillEllipse(&brush, cx - radius, cy - radius, radius * 2,
                       radius * 2);
}

LRESULT CALLBACK TrayHostProc(HWND window, UINT message, WPARAM wparam,
                              LPARAM lparam) {
  if (message == kTrayCallbackMessage) {
    TrayPanel::GetInstance()->HandleTrayMessage(wparam, lparam);
    return 0;
  }
  return DefWindowProc(window, message, wparam, lparam);
}

Gdiplus::Color WithAlpha(const Gdiplus::Color& color, BYTE alpha) {
  return Gdiplus::Color(alpha, color.GetR(), color.GetG(), color.GetB());
}

}  // namespace

// static
TrayPanel* TrayPanel::GetInstance() {
  static TrayPanel instance;
  return &instance;
}

TrayPanel::~TrayPanel() { Shutdown(); }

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
      Hide();
      ShowMainWindow();
      break;
    case WM_RBUTTONUP:
    case WM_CONTEXTMENU:
      // 让 Dart 侧带一份最新状态再弹菜单。
      if (main_channel_ != nullptr) {
        main_channel_->InvokeMethod("showPanel", nullptr);
      }
      break;
    default:
      break;
  }
}

void TrayPanel::ApplyColors() {
  View& v = view_;
  if (v.hasColors) return;
  if (v.dark) {
    v.background = Gdiplus::Color(255, 30, 31, 34);
    v.foreground = Gdiplus::Color(255, 233, 233, 237);
    v.muted = Gdiplus::Color(255, 154, 160, 166);
    v.accent = Gdiplus::Color(255, 126, 180, 255);
    v.onAccent = Gdiplus::Color(255, 18, 20, 24);
    v.divider = Gdiplus::Color(255, 66, 68, 74);
  } else {
    v.background = Gdiplus::Color(255, 252, 252, 253);
    v.foreground = Gdiplus::Color(255, 28, 27, 31);
    v.muted = Gdiplus::Color(255, 108, 110, 118);
    v.accent = Gdiplus::Color(255, 46, 106, 200);
    v.onAccent = Gdiplus::Color(255, 255, 255, 255);
    v.divider = Gdiplus::Color(255, 222, 223, 228);
  }
}

void TrayPanel::ApplyState(const flutter::EncodableMap& state) {
  view_.playing = ReadBool(state, "playing", view_.playing);
  view_.dark = ReadBool(state, "dark", view_.dark);
  view_.favorite = ReadBool(state, "favorite", view_.favorite);
  view_.canFavorite = ReadBool(state, "canFavorite", view_.canFavorite);
  view_.volume = std::clamp(ReadDouble(state, "volume", view_.volume), 0.0, 1.0);

  const auto title = ReadString(state, "title");
  view_.title = WideFromUtf8(title);
  const auto subtitle = ReadString(state, "subtitle");
  view_.subtitle = WideFromUtf8(subtitle);
  const auto show = ReadString(state, "showLabel");
  if (!show.empty()) view_.showLabel = WideFromUtf8(show);
  const auto quit = ReadString(state, "quitLabel");
  if (!quit.empty()) view_.quitLabel = WideFromUtf8(quit);

  Gdiplus::Color color;
  bool any = false;
  if (TryReadColor(state, "surface", &color)) {
    view_.background = color;
    any = true;
  }
  if (TryReadColor(state, "text", &color)) {
    view_.foreground = color;
    any = true;
  }
  if (TryReadColor(state, "dim", &color)) {
    view_.muted = color;
    any = true;
  }
  if (TryReadColor(state, "accent", &color)) {
    view_.accent = color;
    any = true;
  }
  if (TryReadColor(state, "onAccent", &color)) {
    view_.onAccent = color;
    any = true;
  }
  if (TryReadColor(state, "divider", &color)) {
    view_.divider = color;
    any = true;
  }
  if (any) view_.hasColors = true;
  ApplyColors();
}

void TrayPanel::EnsureWindow() {
  if (panel_ != nullptr) return;

  if (!gdiplus_ready_) {
    Gdiplus::GdiplusStartupInput input;
    if (Gdiplus::GdiplusStartup(&gdiplus_token_, &input, nullptr) ==
        Gdiplus::Ok) {
      gdiplus_ready_ = true;
    }
  }

  WNDCLASSEXW window_class = {};
  window_class.cbSize = sizeof(WNDCLASSEXW);
  window_class.lpfnWndProc = PanelProc;
  window_class.hInstance = GetModuleHandle(nullptr);
  window_class.lpszClassName = kMenuClass;
  window_class.hCursor = LoadCursorW(nullptr, IDC_ARROW);
  window_class.style = CS_DROPSHADOW;
  RegisterClassExW(&window_class);

  panel_ = CreateWindowExW(WS_EX_TOOLWINDOW | WS_EX_TOPMOST, kMenuClass, L"",
                           WS_POPUP, 0, 0, view_.width, view_.height, nullptr,
                           nullptr, GetModuleHandle(nullptr), nullptr);
}

void TrayPanel::Layout() {
  View& v = view_;
  UINT dpi = 96;
  if (main_window_ != nullptr) dpi = GetDpiForWindow(main_window_);
  if (dpi == 0) dpi = 96;
  v.scale = static_cast<float>(dpi) / 96.0f;

  const auto px = [&](float value) {
    return static_cast<int>(std::lround(value * v.scale));
  };
  const auto rect = [&](int x, int y, int w, int h) {
    RECT r;
    r.left = x;
    r.top = y;
    r.right = x + w;
    r.bottom = y + h;
    return r;
  };

  v.width = px(kPanelWidth);
  v.height = px(kPanelHeight);

  const int pad = px(kPad);
  const int title_h = px(kTitleHeight);
  const int controls_h = px(kControlsHeight);
  const int volume_h = px(kVolumeHeight);
  const int row_h = px(kRowHeight);

  // 收藏按钮在标题行右侧。
  const int heart_size = px(26);
  v.heart = rect(v.width - pad - heart_size,
                 pad + (title_h - heart_size) / 2, heart_size, heart_size);

  const int center_x = v.width / 2;
  const int controls_top = pad + title_h;
  const int controls_center = controls_top + controls_h / 2;
  const int side = px(34);
  const int play_box = px(40);
  v.previous = rect(center_x - px(48) - side / 2, controls_center - side / 2,
                    side, side);
  v.play = rect(center_x - play_box / 2, controls_center - play_box / 2,
                play_box, play_box);
  v.next = rect(center_x + px(48) - side / 2, controls_center - side / 2, side,
                side);

  const int volume_top = controls_top + controls_h;
  const int track_left = pad + px(30);
  const int track_right = v.width - pad - px(4);
  const int track_height = px(22);
  v.track = rect(track_left, volume_top + (volume_h - track_height) / 2,
                 track_right - track_left, track_height);

  int y = volume_top + volume_h + px(kDividerHeight);
  v.actionShow = rect(pad, y + px(1), v.width - pad * 2, row_h);
  y += row_h;
  v.actionQuit = rect(pad, y + px(1), v.width - pad * 2, row_h);
}

TrayPanel::Hit TrayPanel::PointHit(POINT point) const {
  const auto inside = [&](const RECT& r) {
    return point.x >= r.left && point.x < r.right && point.y >= r.top &&
           point.y < r.bottom;
  };
  if (view_.canFavorite && inside(view_.heart)) return kHeart;
  if (inside(view_.previous)) return kPrev;
  if (inside(view_.play)) return kPlay;
  if (inside(view_.next)) return kNext;
  if (inside(view_.track)) return kTrack;
  if (inside(view_.actionShow)) return kShow;
  if (inside(view_.actionQuit)) return kQuit;
  return kNone;
}

void TrayPanel::SetVolumeFromX(int x) {
  const RECT& t = view_.track;
  const int width = std::max(1, static_cast<int>(t.right - t.left));
  const double volume =
      std::clamp(static_cast<double>(x - t.left) / width, 0.0, 1.0);
  if (std::abs(volume - view_.volume) < 0.001) return;
  view_.volume = volume;
  if (panel_ != nullptr) InvalidateRect(panel_, nullptr, FALSE);
}

void TrayPanel::Invoke(const char* method,
                       std::unique_ptr<flutter::EncodableValue> arguments) {
  if (main_channel_ == nullptr) return;
  main_channel_->InvokeMethod(method, std::move(arguments));
}

void TrayPanel::ShowMainWindow() {
  if (main_channel_ != nullptr) {
    main_channel_->InvokeMethod("showMain", nullptr);
    return;
  }
  if (main_window_ != nullptr) {
    ShowWindow(main_window_, SW_RESTORE);
    SetForegroundWindow(main_window_);
  }
}

void TrayPanel::Activate(Hit hit) {
  switch (hit) {
    case kHeart:
      Invoke("favorite", nullptr);
      break;
    case kPrev:
      Invoke("prev", nullptr);
      break;
    case kPlay:
      Invoke("toggle", nullptr);
      break;
    case kNext:
      Invoke("next", nullptr);
      break;
    case kShow:
      Hide();
      Invoke("showMain", nullptr);
      break;
    case kQuit:
      Hide();
      Invoke("quit", nullptr);
      break;
    default:
      break;
  }
}

void TrayPanel::Paint(HDC dc, const RECT& client) {
  View& v = view_;
  Gdiplus::Graphics graphics(dc);
  graphics.SetSmoothingMode(Gdiplus::SmoothingModeAntiAlias);
  graphics.SetTextRenderingHint(Gdiplus::TextRenderingHintClearTypeGridFit);
  graphics.SetPixelOffsetMode(Gdiplus::PixelOffsetModeHalf);

  Gdiplus::SolidBrush background(v.background);
  graphics.FillRectangle(&background, 0, 0, client.right, client.bottom);

  const float scale = v.scale;
  const float pad = kPad * scale;
  const float width = static_cast<float>(v.width);
  const float title_h = kTitleHeight * scale;

  // 标题 + 副标题。
  const float text_left = pad + 2 * scale;
  const float text_right = width - pad - 30 * scale;
  const bool has_subtitle = !v.subtitle.empty();
  const float title_box_h = has_subtitle ? 18 * scale : 22 * scale;
  const float title_top = pad + (title_h - (has_subtitle ? 32 * scale : 22 * scale)) / 2;
  DrawText(graphics, v.title.empty() ? L"沐声" : v.title, 13 * scale,
           Gdiplus::RectF(text_left, title_top, text_right - text_left,
                          title_box_h),
           v.foreground, Gdiplus::StringAlignmentNear, true);
  if (has_subtitle) {
    DrawText(graphics, v.subtitle, 11 * scale,
             Gdiplus::RectF(text_left, title_top + title_box_h,
                            text_right - text_left, 14 * scale),
             v.muted);
  }

  // 收藏按钮。
  if (v.canFavorite) {
    const auto r = v.heart;
    DrawGlyph(graphics, v.favorite ? kGlyphHeartFilled : kGlyphHeart, 16 * scale,
              Gdiplus::RectF(static_cast<float>(r.left),
                             static_cast<float>(r.top),
                             static_cast<float>(r.right - r.left),
                             static_cast<float>(r.bottom - r.top)),
              v.favorite ? v.accent : v.muted);
  }

  // 上一首 / 播放 / 下一首。
  const auto hover_ring = [&](const RECT& r) {
    FillCircle(graphics, (r.left + r.right) / 2.0f, (r.top + r.bottom) / 2.0f,
               (r.right - r.left) / 2.0f * 0.9f,
               WithAlpha(v.muted, 36));
  };
  if (v.hover == kPrev) hover_ring(v.previous);
  if (v.hover == kNext) hover_ring(v.next);
  DrawGlyph(graphics, kGlyphPrevious, 17 * scale,
            Gdiplus::RectF(static_cast<float>(v.previous.left),
                           static_cast<float>(v.previous.top),
                           static_cast<float>(v.previous.right -
                                              v.previous.left),
                           static_cast<float>(v.previous.bottom -
                                              v.previous.top)),
            v.foreground);
  DrawGlyph(graphics, kGlyphNext, 17 * scale,
            Gdiplus::RectF(static_cast<float>(v.next.left),
                           static_cast<float>(v.next.top),
                           static_cast<float>(v.next.right - v.next.left),
                           static_cast<float>(v.next.bottom - v.next.top)),
            v.foreground);

  const float play_cx = (v.play.left + v.play.right) / 2.0f;
  const float play_cy = (v.play.top + v.play.bottom) / 2.0f;
  FillCircle(graphics, play_cx, play_cy, 15 * scale,
             v.hover == kPlay ? WithAlpha(v.accent, 225) : v.accent);
  DrawGlyph(graphics, v.playing ? kGlyphPause : kGlyphPlay, 15 * scale,
            Gdiplus::RectF(static_cast<float>(v.play.left),
                           static_cast<float>(v.play.top),
                           static_cast<float>(v.play.right - v.play.left),
                           static_cast<float>(v.play.bottom - v.play.top)),
            v.onAccent);

  // 音量：喇叭图标 + 滑轨 + 圆点。
  const auto track = v.track;
  const float track_cy = (track.top + track.bottom) / 2.0f;
  DrawGlyph(graphics, kGlyphVolume, 14 * scale,
            Gdiplus::RectF(pad, track.top - 4 * scale, 26 * scale, 30 * scale),
            v.hover == kTrack ? v.foreground : v.muted);

  const float bar_h = 4 * scale;
  const Gdiplus::RectF bar(static_cast<float>(track.left),
                           track_cy - bar_h / 2,
                           static_cast<float>(track.right - track.left), bar_h);
  Gdiplus::SolidBrush inactive(WithAlpha(v.muted, 64));
  Gdiplus::GraphicsPath track_path;
  MakeRoundedRect(&track_path, bar, bar_h / 2);
  graphics.FillPath(&inactive, &track_path);
  const float filled_w = bar.Width * static_cast<float>(v.volume);
  if (filled_w > bar_h) {
    Gdiplus::SolidBrush active(v.accent);
    Gdiplus::GraphicsPath filled;
    MakeRoundedRect(&filled,
                    Gdiplus::RectF(bar.X, bar.Y, filled_w, bar.Height),
                    bar_h / 2);
    graphics.FillPath(&active, &filled);
  }
  FillCircle(graphics, bar.X + filled_w, track_cy, 5 * scale, v.foreground);

  // 分隔线。
  const float divider_y = pad + title_h + kControlsHeight * scale +
                          kVolumeHeight * scale;
  Gdiplus::Pen divider_pen(v.divider, std::max(1.0f, 1 * scale));
  graphics.DrawLine(&divider_pen, pad, divider_y, width - pad, divider_y);

  // 两个操作行。
  const auto draw_row = [&](const RECT& r, const wchar_t* glyph,
                            const std::wstring& label, bool danger) {
    if (v.hover == kShow && &r == &v.actionShow) {
      Gdiplus::SolidBrush hover(WithAlpha(v.muted, 34));
      Gdiplus::GraphicsPath path;
      MakeRoundedRect(
          &path,
          Gdiplus::RectF(static_cast<float>(r.left), static_cast<float>(r.top),
                         static_cast<float>(r.right - r.left),
                         static_cast<float>(r.bottom - r.top)),
          6 * scale);
      graphics.FillPath(&hover, &path);
    } else if (v.hover == kQuit && &r == &v.actionQuit) {
      Gdiplus::SolidBrush hover(WithAlpha(v.muted, 34));
      Gdiplus::GraphicsPath path;
      MakeRoundedRect(
          &path,
          Gdiplus::RectF(static_cast<float>(r.left), static_cast<float>(r.top),
                         static_cast<float>(r.right - r.left),
                         static_cast<float>(r.bottom - r.top)),
          6 * scale);
      graphics.FillPath(&hover, &path);
    }
    const float icon_size = 16 * scale;
    DrawGlyph(graphics, glyph, icon_size,
              Gdiplus::RectF(static_cast<float>(r.left) + 4 * scale,
                             static_cast<float>(r.top),
                             icon_size + 6 * scale,
                             static_cast<float>(r.bottom - r.top)),
              danger ? v.muted : v.muted);
    DrawText(graphics, label, 12.5f * scale,
             Gdiplus::RectF(static_cast<float>(r.left) + 30 * scale,
                            static_cast<float>(r.top),
                            static_cast<float>(r.right - r.left) - 30 * scale,
                            static_cast<float>(r.bottom - r.top)),
             danger ? v.muted : v.foreground);
  };
  draw_row(v.actionShow, kGlyphOpen, v.showLabel, false);
  draw_row(v.actionQuit, kGlyphPower, v.quitLabel, false);

}

void TrayPanel::Show(const flutter::EncodableMap& state) {
  ApplyState(state);
  Layout();
  EnsureWindow();
  if (panel_ == nullptr) return;

  POINT cursor = {};
  GetCursorPos(&cursor);
  MONITORINFO monitor = {sizeof(MONITORINFO)};
  GetMonitorInfoW(MonitorFromPoint(cursor, MONITOR_DEFAULTTONEAREST), &monitor);
  const RECT work = monitor.rcWork;

  int left = cursor.x - view_.width / 2;
  int top = cursor.y - view_.height - static_cast<int>(8 * view_.scale);
  left = std::clamp(left, static_cast<int>(work.left) + 4,
                    static_cast<int>(work.right) - view_.width - 4);
  if (top < work.top) top = cursor.y + static_cast<int>(8 * view_.scale);

  SetWindowPos(panel_, HWND_TOPMOST, left, top, view_.width, view_.height,
               SWP_SHOWWINDOW);
  ShowWindow(panel_, SW_SHOWNORMAL);
  ShowWindow(panel_, SW_SHOW);

  // 圆角；Win11 上 DWM 会给弹出窗口加阴影。
  const int radius = static_cast<int>(10 * view_.scale);
  HRGN region = CreateRoundRectRgn(0, 0, view_.width + 1, view_.height + 1,
                                   radius * 2, radius * 2);
  SetWindowRgn(panel_, region, TRUE);

  // 抢前台，别处一点就能收到 WA_INACTIVE；系统前台锁挡着时用输入队列绕。
  HWND foreground = GetForegroundWindow();
  if (foreground != panel_) {
    const DWORD foreground_thread =
        foreground != nullptr ? GetWindowThreadProcessId(foreground, nullptr)
                              : 0;
    const DWORD self_thread = GetCurrentThreadId();
    if (foreground_thread != 0 && foreground_thread != self_thread) {
      AttachThreadInput(foreground_thread, self_thread, TRUE);
      SetForegroundWindow(panel_);
      SetFocus(panel_);
      AttachThreadInput(foreground_thread, self_thread, FALSE);
    } else {
      SetForegroundWindow(panel_);
      SetFocus(panel_);
    }
  }

  button_down_ = true;
  grace_until_ = GetTickCount64() + kOutsideClickGraceMs;
  SetTimer(panel_, kOutsideClickTimer, kOutsideClickDelayMs, nullptr);
  InvalidateRect(panel_, nullptr, TRUE);
  visible_ = true;
}

void TrayPanel::Hide() {
  if (panel_ == nullptr) return;
  KillTimer(panel_, kOutsideClickTimer);
  button_down_ = false;
  view_.dragging = false;
  view_.hover = kNone;
  ShowWindow(panel_, SW_HIDE);
  visible_ = false;
}

void TrayPanel::UpdateState(const flutter::EncodableMap& state) {
  ApplyState(state);
  if (panel_ == nullptr) return;
  Layout();
  if (visible_) {
    SetWindowPos(panel_, HWND_TOPMOST, 0, 0, view_.width, view_.height,
                 SWP_NOMOVE | SWP_NOACTIVATE);
    const int radius = static_cast<int>(10 * view_.scale);
    HRGN region = CreateRoundRectRgn(0, 0, view_.width + 1, view_.height + 1,
                                     radius * 2, radius * 2);
    SetWindowRgn(panel_, region, TRUE);
    InvalidateRect(panel_, nullptr, TRUE);
  }
}

void TrayPanel::Shutdown() {
  Hide();
  if (panel_ != nullptr) {
    DestroyWindow(panel_);
    panel_ = nullptr;
  }
  if (gdiplus_ready_) {
    Gdiplus::GdiplusShutdown(gdiplus_token_);
    gdiplus_ready_ = false;
    gdiplus_token_ = 0;
  }
}

// static
LRESULT CALLBACK TrayPanel::PanelProc(HWND window, UINT message, WPARAM wparam,
                                      LPARAM lparam) {
  TrayPanel* self = TrayPanel::GetInstance();

  switch (message) {
    case WM_ACTIVATE:
      if (LOWORD(wparam) == WA_INACTIVE) {
        self->Hide();
        return 0;
      }
      break;
    case WM_PAINT: {
      PAINTSTRUCT paint = {};
      HDC dc = BeginPaint(window, &paint);
      RECT client = {};
      GetClientRect(window, &client);
      HDC memory = CreateCompatibleDC(dc);
      HBITMAP bitmap =
          CreateCompatibleBitmap(dc, client.right, client.bottom);
      if (memory != nullptr && bitmap != nullptr) {
        const HGDIOBJ previous = SelectObject(memory, bitmap);
        self->Paint(memory, client);
        BitBlt(dc, 0, 0, client.right, client.bottom, memory, 0, 0, SRCCOPY);
        SelectObject(memory, previous);
      }
      if (bitmap != nullptr) DeleteObject(bitmap);
      if (memory != nullptr) DeleteDC(memory);
      EndPaint(window, &paint);
      return 0;
    }
    case WM_ERASEBKGND:
      return 1;
    case WM_MOUSEMOVE: {
      const POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      if (self->view_.dragging) {
        self->SetVolumeFromX(point.x);
        return 0;
      }
      const Hit hit = self->PointHit(point);
      if (hit != self->view_.hover) {
        self->view_.hover = hit;
        InvalidateRect(window, nullptr, FALSE);
      }
      TRACKMOUSEEVENT track = {sizeof(TRACKMOUSEEVENT), TME_LEAVE, window, 0};
      TrackMouseEvent(&track);
      return 0;
    }
    case WM_MOUSELEAVE:
      if (self->view_.hover != kNone) {
        self->view_.hover = kNone;
        InvalidateRect(window, nullptr, FALSE);
      }
      return 0;
    case WM_LBUTTONDOWN: {
      const POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      const Hit hit = self->PointHit(point);
      if (hit == kTrack) {
        self->view_.dragging = true;
        SetCapture(window);
        self->SetVolumeFromX(point.x);
      }
      return 0;
    }
    case WM_LBUTTONUP: {
      const POINT point = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
      if (self->view_.dragging) {
        self->view_.dragging = false;
        ReleaseCapture();
        self->SetVolumeFromX(point.x);
        self->Invoke("volume",
                     std::make_unique<flutter::EncodableValue>(
                         self->view_.volume));
        return 0;
      }
      self->Activate(self->PointHit(point));
      return 0;
    }
    case WM_SETCURSOR:
      if (LOWORD(lparam) == HTCLIENT) {
        POINT point = {};
        GetCursorPos(&point);
        ScreenToClient(window, &point);
        if (self->PointHit(point) != kNone) {
          SetCursor(LoadCursorW(nullptr, IDC_HAND));
          return TRUE;
        }
      }
      break;
    case WM_TIMER:
      if (wparam == kOutsideClickTimer) {
        const bool down = (GetAsyncKeyState(VK_LBUTTON) & 0x8000) != 0 ||
                          (GetAsyncKeyState(VK_RBUTTON) & 0x8000) != 0 ||
                          (GetAsyncKeyState(VK_MBUTTON) & 0x8000) != 0;
        if (GetTickCount64() < self->grace_until_) {
          self->button_down_ = down;
          return 0;
        }
        if (down && !self->button_down_) {
          POINT cursor = {};
          GetCursorPos(&cursor);
          RECT bounds = {};
          GetWindowRect(window, &bounds);
          if (!PtInRect(&bounds, cursor)) {
            self->button_down_ = false;
            self->Hide();
            return 0;
          }
        }
        self->button_down_ = down;
        return 0;
      }
      break;
    case WM_KEYDOWN:
      if (wparam == VK_ESCAPE) {
        self->Hide();
        return 0;
      }
      break;
    case WM_CLOSE:
      self->Hide();
      return 0;
    case WM_DPICHANGED:
      self->Layout();
      InvalidateRect(window, nullptr, TRUE);
      return 0;
    default:
      break;
  }
  return DefWindowProc(window, message, wparam, lparam);
}
