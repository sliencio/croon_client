#ifndef RUNNER_TRAY_PANEL_H_
#define RUNNER_TRAY_PANEL_H_

#include <flutter/encodable_value.h>
#include <flutter/flutter_engine.h>
#include <flutter/method_channel.h>
#include <gdiplus.h>
#include <windows.h>

#include <memory>
#include <string>

// 托盘图标 + 自绘弹出菜单。
//
// 菜单是主进程里的一个原生窗口，用 GDI+ 画，不再起第二个 Flutter 引擎：
// 同进程双引擎在窗口切换时会让渲染线程崩在 ANGLE/glslang 里，而分进程
// 又得常驻一份几十 MB 的引擎。自绘菜单只有几百 KB，弹出也不用等引擎。
class TrayPanel {
 public:
  static TrayPanel* GetInstance();

  // 主窗口引擎就绪后调用。
  void AttachMainEngine(flutter::FlutterEngine* engine, HWND main_window);

  // 在鼠标附近弹出菜单，并应用一次状态。
  void Show(const flutter::EncodableMap& state);
  void Hide();
  void UpdateState(const flutter::EncodableMap& state);

  // 右下角通知区图标：左键回主窗口，右键弹菜单。
  bool InstallTrayIcon(const std::wstring& tooltip);
  void RemoveTrayIcon();
  void HandleTrayMessage(WPARAM wparam, LPARAM lparam);

  // 退出前收起菜单并释放 GDI+。
  void Shutdown();

  bool visible() const { return visible_; }

 private:
  TrayPanel() = default;
  ~TrayPanel();

  enum Hit { kNone = 0, kHeart, kPrev, kPlay, kNext, kTrack, kShow, kQuit };

  struct View {
    bool playing = false;
    bool dark = true;
    bool favorite = false;
    bool canFavorite = false;
    double volume = 1;

    std::wstring title;
    std::wstring subtitle;
    std::wstring showLabel = L"显示主界面";
    std::wstring quitLabel = L"退出 Croon";

    // 由 Dart 侧按当前主题传过来的配色；没传时按深浅色用内置配色。
    bool hasColors = false;
    Gdiplus::Color background{255, 32, 33, 36};
    Gdiplus::Color foreground{255, 232, 232, 236};
    Gdiplus::Color muted{255, 154, 160, 166};
    Gdiplus::Color accent{255, 124, 178, 255};
    Gdiplus::Color onAccent{255, 20, 20, 24};
    Gdiplus::Color divider{255, 72, 72, 78};

    // 按 DPI 缩放后的尺寸与命中区。
    float scale = 1.0f;
    int width = 260;
    int height = 196;
    RECT heart{};
    RECT previous{};
    RECT play{};
    RECT next{};
    RECT track{};
    RECT actionShow{};
    RECT actionQuit{};

    int hover = kNone;
    bool dragging = false;
  };

  void ApplyState(const flutter::EncodableMap& state);
  void EnsureWindow();
  void Layout();
  void Paint(HDC dc, const RECT& client);
  Hit PointHit(POINT point) const;
  void SetVolumeFromX(int x);
  void Activate(Hit hit);
  void Invoke(const char* method,
              std::unique_ptr<flutter::EncodableValue> arguments);
  void ShowMainWindow();
  void ApplyColors();
  static LRESULT CALLBACK PanelProc(HWND window, UINT message, WPARAM wparam,
                                    LPARAM lparam);

  HWND main_window_ = nullptr;
  HWND tray_window_ = nullptr;
  HWND panel_ = nullptr;
  std::wstring tooltip_ = L"沐声";
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      main_channel_;
  View view_;
  bool visible_ = false;
  ULONGLONG grace_until_ = 0;
  bool button_down_ = false;
  ULONG_PTR gdiplus_token_ = 0;
  bool gdiplus_ready_ = false;
};

#endif  // RUNNER_TRAY_PANEL_H_
