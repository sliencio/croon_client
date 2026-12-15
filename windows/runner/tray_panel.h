#ifndef RUNNER_TRAY_PANEL_H_
#define RUNNER_TRAY_PANEL_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/flutter_engine.h>
#include <flutter/flutter_view_controller.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <memory>
#include <string>

// 托盘图标右键弹出的控制面板：无边框、置顶的小窗口，跑独立的 Flutter 引擎。
// 面板上的操作通过主窗口的 "croon/tray" 通道回传给 Dart。
class TrayPanel {
 public:
  static TrayPanel* GetInstance();

  // 主窗口引擎就绪后调用；|main_window| 用来取 DPI 和作为弹窗的参照。
  void AttachMainEngine(flutter::FlutterEngine* engine, HWND main_window);

  // 在鼠标附近弹出面板，并推送一次状态。
  void Show(const flutter::EncodableMap& state);
  void Hide();
  void UpdateState(const flutter::EncodableMap& state);

  // 右下角通知区图标：左键回主窗口，右键弹面板。
  bool InstallTrayIcon(const std::wstring& tooltip);
  void RemoveTrayIcon();
  void HandleTrayMessage(WPARAM wparam, LPARAM lparam);

  bool visible() const { return visible_; }

 private:
  TrayPanel() = default;

  bool EnsureWindow();
  void ResizeFlutterView(int width, int height);
  void SendStateToPanel();
  void ShowMainWindow();

  static LRESULT CALLBACK WindowProcThunk(HWND window, UINT message,
                                          WPARAM wparam, LPARAM lparam);
  LRESULT WindowProc(HWND window, UINT message, WPARAM wparam, LPARAM lparam);

  HWND main_window_ = nullptr;
  HWND window_ = nullptr;
  HWND tray_window_ = nullptr;
  std::wstring tooltip_ = L"沐声";
  std::unique_ptr<flutter::FlutterViewController> controller_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      panel_channel_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>
      main_channel_;
  flutter::EncodableMap state_;
  bool visible_ = false;
};

#endif  // RUNNER_TRAY_PANEL_H_
