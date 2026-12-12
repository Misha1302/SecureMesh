#include "flutter_window.h"
#include "clipboard_photo.h"
#include "file_drop.h"
#include "profile_credential_channel.h"

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <wtsapi32.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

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
  RegisterClipboardPhoto(flutter_controller_->engine()->messenger(), GetHandle());
  RegisterProfileCredential(flutter_controller_->engine()->messenger());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());
  DragAcceptFiles(GetHandle(), TRUE);
  RegisterSessionEvents(GetHandle());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::RegisterSessionEvents(HWND window) {
  if (!session_window_ && WTSRegisterSessionNotification(window, NOTIFY_FOR_THIS_SESSION)) {
    session_window_ = window;
  }
}

void FlutterWindow::OnDestroy() {
  if (session_window_) {
    WTSUnRegisterSessionNotification(session_window_);
    session_window_ = nullptr;
  }
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // WTS may still be starting when the window is created.
  if (message == WM_ACTIVATE && LOWORD(wparam) != WA_INACTIVE && flutter_controller_) {
    RegisterSessionEvents(hwnd);
  }
  if (message == WM_WTSSESSION_CHANGE && flutter_controller_ &&
      (wparam == WTS_SESSION_LOCK || wparam == WTS_CONSOLE_DISCONNECT ||
       wparam == WTS_REMOTE_DISCONNECT)) {
    flutter::MethodChannel<> channel(flutter_controller_->engine()->messenger(),
                                     "securemesh/vault-events",
                                     &flutter::StandardMethodCodec::GetInstance());
    channel.InvokeMethod("lock", nullptr);
    return 0;
  }
  if (message == WM_DROPFILES && flutter_controller_) {
    ReceiveFileDrop(flutter_controller_->engine()->messenger(), reinterpret_cast<HDROP>(wparam));
    return 0;
  }
  // Give Flutter, including plugins, an opportunity to handle window messages.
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
