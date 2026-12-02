#include "taskbar.h"

#include <propkey.h>
#include <propvarutil.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <iterator>

namespace {

using Microsoft::WRL::ComPtr;
constexpr wchar_t kAppId[] = L"Croon.Client";

HRESULT AddExitTask(ICustomDestinationList* destinations) {
  wchar_t path[32768];
  const DWORD size =
      GetModuleFileNameW(nullptr, path, static_cast<DWORD>(std::size(path)));
  if (size == 0 || size >= std::size(path)) {
    return E_FAIL;
  }

  ComPtr<IShellLinkW> link;
  ComPtr<IPropertyStore> properties;
  ComPtr<IObjectCollection> tasks;
  if (FAILED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&link))) ||
      FAILED(link->SetPath(path)) ||
      FAILED(link->SetArguments(kTaskbarExitArgument)) ||
      FAILED(link.As(&properties)) ||
      FAILED(CoCreateInstance(CLSID_EnumerableObjectCollection, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&tasks)))) {
    return E_FAIL;
  }
  const bool chinese = PRIMARYLANGID(GetUserDefaultUILanguage()) == LANG_CHINESE;
  PROPVARIANT title{};
  if (FAILED(InitPropVariantFromString(
          chinese ? L"退出 Croon" : L"Quit Croon", &title))) {
    return E_FAIL;
  }
  const HRESULT set_title = properties->SetValue(PKEY_Title, title);
  PropVariantClear(&title);
  if (FAILED(set_title) || FAILED(properties->Commit()) ||
      FAILED(tasks->AddObject(link.Get()))) {
    return E_FAIL;
  }
  return destinations->AddUserTasks(tasks.Get());
}

}  // 命名空间

UINT TaskbarExitMessage() {
  static const UINT message = RegisterWindowMessageW(L"Croon.Taskbar.Exit");
  return message;
}

void RequestRunningCroonExit() {
  if (TaskbarExitMessage() == 0) {
    return;
  }
  EnumWindows(
      [](HWND hwnd, LPARAM) -> BOOL {
        if (GetPropW(hwnd, kCroonTaskbarWindow) != nullptr) {
          PostMessageW(hwnd, TaskbarExitMessage(), 0, 0);
        }
        return TRUE;
      },
      0);
}

void SetUpCroonTaskbar() {
  if (FAILED(SetCurrentProcessExplicitAppUserModelID(kAppId))) {
    return;
  }
  ComPtr<ICustomDestinationList> destinations;
  ComPtr<IObjectArray> removed;
  UINT slots = 0;
  if (FAILED(CoCreateInstance(CLSID_DestinationList, nullptr,
                              CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&destinations))) ||
      FAILED(destinations->SetAppID(kAppId)) ||
      FAILED(destinations->BeginList(&slots, IID_PPV_ARGS(&removed)))) {
    return;
  }
  if (FAILED(AddExitTask(destinations.Get())) ||
      FAILED(destinations->CommitList())) {
    destinations->AbortList();
  }
}
