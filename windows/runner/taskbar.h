#ifndef RUNNER_TASKBAR_H_
#define RUNNER_TASKBAR_H_

#include <windows.h>

inline constexpr wchar_t kTaskbarExitArgument[] = L"--quit-running-croon";
inline constexpr wchar_t kCroonTaskbarWindow[] = L"Croon.Taskbar.Window";

UINT TaskbarExitMessage();
void RequestRunningCroonExit();
void SetUpCroonTaskbar();

#endif
