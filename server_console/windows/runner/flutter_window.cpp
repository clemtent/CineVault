#include "flutter_window.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <shlobj.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

namespace {

std::wstring ExplorerPath(const std::string& path) {
  if (path.empty() || path.find('\0') != std::string::npos) return {};
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                         path.data(), static_cast<int>(path.size()),
                                         nullptr, 0);
  if (length == 0) return {};
  std::wstring wide(length, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path.data(),
                           static_cast<int>(path.size()), wide.data(), length)) {
    return {};
  }
  return wide;
}

bool SelectInExplorer(const std::wstring& path) {
  PIDLIST_ABSOLUTE item = nullptr;
  if (FAILED(SHParseDisplayName(path.c_str(), nullptr, &item, 0, nullptr))) {
    return false;
  }
  const HRESULT result = SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
  CoTaskMemFree(item);
  return SUCCEEDED(result);
}

void HandleExplorerCall(const flutter::MethodCall<flutter::EncodableValue>& call,
                        std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
  const bool directory = call.method_name() == "openDirectory";
  if (!directory && call.method_name() != "selectFile") {
    result->NotImplemented();
    return;
  }
  const auto* input = std::get_if<std::string>(call.arguments());
  const auto path = input ? ExplorerPath(*input) : std::wstring{};
  const DWORD attributes = path.empty() ? INVALID_FILE_ATTRIBUTES : GetFileAttributesW(path.c_str());
  if (attributes == INVALID_FILE_ATTRIBUTES ||
      ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) != directory) {
    result->Error("unavailable");
    return;
  }
  const bool opened = directory
      ? reinterpret_cast<INT_PTR>(ShellExecuteW(nullptr, L"explore", path.c_str(),
                                                 nullptr, nullptr, SW_SHOWNORMAL)) > 32
      : SelectInExplorer(path);
  if (opened) {
    result->Success();
  } else {
    result->Error("explorer_failed");
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project, bool show_on_frame)
    : project_(project), show_on_frame_(show_on_frame) {}

FlutterWindow::~FlutterWindow() {
  Destroy();
}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  flutter::MethodChannel<>(flutter_controller_->engine()->messenger(),
                           "cinevault/regie/explorer",
                           &flutter::StandardMethodCodec::GetInstance())
      .SetMethodCallHandler(HandleExplorerCall);
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    if (show_on_frame_) this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // Reentrant Win32 messages can arrive while Flutter tears down its child window.
  // Clear the member before releasing the controller so they never reach that engine.
  flutter_controller_.reset();
  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
    if (message == WM_FONTCHANGE && flutter_controller_ && flutter_controller_->engine()) {
      flutter_controller_->engine()->ReloadSystemFonts();
    }
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
