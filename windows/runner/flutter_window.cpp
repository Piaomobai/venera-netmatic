#pragma comment(lib, "winhttp.lib")
#include "flutter_window.h"
#include <atomic>
#include <chrono>
#include <iostream>
#include <optional>
#include <string>
#include <variant>
#include <winhttp.h>
#include <Windows.h>
#include <winbase.h>
#include <flutter/method_channel.h>
#include <flutter/event_channel.h>
#include <flutter/event_sink.h>
#include <flutter/event_stream_handler_functions.h>
#include <flutter/standard_method_codec.h>
#include "flutter/generated_plugin_registrant.h"
#include <thread>

#define _CRT_SECURE_NO_WARNINGS

std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&& mouseEvents = nullptr;

std::atomic<bool> mainThreadAlive(true);
std::atomic<std::chrono::steady_clock::time_point> lastHeartbeat(std::chrono::steady_clock::now());
std::thread* monitorThread = nullptr;

std::optional<std::string> getProxy() {
    _WINHTTP_CURRENT_USER_IE_PROXY_CONFIG net{};
    if (!WinHttpGetIEProxyConfigForCurrentUser(&net)) {
        return std::nullopt;
    }
    if (net.lpszAutoConfigUrl != nullptr) {
        GlobalFree(net.lpszAutoConfigUrl);
    }
    if (net.lpszProxyBypass != nullptr) {
        GlobalFree(net.lpszProxyBypass);
    }
    if (net.lpszProxy == nullptr) {
        return std::nullopt;
    }

    const int size = WideCharToMultiByte(CP_UTF8, 0, net.lpszProxy, -1, nullptr, 0, nullptr, nullptr);
    std::optional<std::string> proxy;
    if (size > 1) {
        std::string utf8(static_cast<size_t>(size - 1), '\0');
        if (WideCharToMultiByte(CP_UTF8, 0, net.lpszProxy, -1, utf8.data(), size, nullptr, nullptr) > 0) {
            proxy = std::move(utf8);
        }
    }
    GlobalFree(net.lpszProxy);
    return proxy;
}

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

void monitorUIThread() {
    const auto timeout = std::chrono::seconds(5);
    bool warned = false;

    while (mainThreadAlive.load()) {
        auto now = std::chrono::steady_clock::now();
        auto duration = now - lastHeartbeat.load();

        if (duration > timeout) {
            if (!warned) {
                std::cerr << "Warning: UI thread heartbeat stalled." << std::endl;
                warned = true;
            }
        } else {
            warned = false;
        }

        std::this_thread::sleep_for(std::chrono::seconds(1));
    }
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

  const flutter::MethodChannel<> channel(
      flutter_controller_->engine()->messenger(), "venera/method_channel",
      &flutter::StandardMethodCodec::GetInstance()
  );
  channel.SetMethodCallHandler(
    [](const flutter::MethodCall<>& call,const std::unique_ptr<flutter::MethodResult<>>& result) {
      if(call.method_name() == "getProxy"){
        const auto res = getProxy();
        if (res.has_value() && !res->empty()) {
          result->Success(*res);
        } else {
          result->Success(flutter::EncodableValue("No Proxy"));
        }
        return;
      }
#ifdef NDEBUG
      else if (call.method_name() == "heartBeat") {

          if (monitorThread == nullptr) {
              mainThreadAlive = true;
              monitorThread = new std::thread{ monitorUIThread };
          }
          lastHeartbeat = std::chrono::steady_clock::now();
          result->Success();
          return;
      }
#endif
      result->NotImplemented();
  });

  flutter::EventChannel<> channel2(
    flutter_controller_->engine()->messenger(), "venera/mouse",
    &flutter::StandardMethodCodec::GetInstance()
  );

  auto eventHandler = std::make_unique<
    flutter::StreamHandlerFunctions<flutter::EncodableValue>>(
    [](
      const flutter::EncodableValue* arguments,
      std::unique_ptr<flutter::EventSink<flutter::EncodableValue>>&& events){
        mouseEvents = std::move(events);
        return nullptr;
    },
    [](const flutter::EncodableValue* arguments)
      -> std::unique_ptr<flutter::StreamHandlerError<flutter::EncodableValue>> {
        mouseEvents = nullptr;
        return nullptr;
    }
  );

  channel2.SetStreamHandler(std::move(eventHandler));

  const flutter::MethodChannel<> channel3(
    flutter_controller_->engine()->messenger(), "venera/clipboard",
    &flutter::StandardMethodCodec::GetInstance()
  );
  channel3.SetMethodCallHandler(
    [](const flutter::MethodCall<>& call,const std::unique_ptr<flutter::MethodResult<>>& result) {
      if (call.method_name() != "writeImageToClipboard") {
        result->NotImplemented();
        return;
      }
      const auto* arguments =
          call.arguments() != nullptr
              ? std::get_if<flutter::EncodableMap>(call.arguments())
              : nullptr;
      if (arguments == nullptr) {
        result->Error("INVALID_ARGUMENTS", "Expected a map of arguments");
        return;
      }
      const auto data_it = arguments->find(flutter::EncodableValue("data"));
      const auto width_it = arguments->find(flutter::EncodableValue("width"));
      const auto height_it = arguments->find(flutter::EncodableValue("height"));
      if (data_it == arguments->end() || width_it == arguments->end() ||
          height_it == arguments->end()) {
        result->Error("INVALID_ARGUMENTS", "Expected data, width, height");
        return;
      }
      const auto* data_ptr = std::get_if<std::vector<uint8_t>>(&data_it->second);
      const auto* width_ptr = std::get_if<std::int32_t>(&width_it->second);
      const auto* height_ptr = std::get_if<std::int32_t>(&height_it->second);
      if (data_ptr == nullptr || width_ptr == nullptr || height_ptr == nullptr) {
        result->Error("INVALID_ARGUMENTS", "Invalid argument types");
        return;
      }
      const std::int32_t width = *width_ptr;
      const std::int32_t height = *height_ptr;
      if (width <= 0 || height <= 0 ||
          static_cast<size_t>(width) > data_ptr->size() / 4 / static_cast<size_t>(height)) {
        result->Error("INVALID_IMAGE", "Invalid dimensions or buffer size");
        return;
      }

      std::vector<uint8_t> data = *data_ptr;
      const size_t pixel_count = static_cast<size_t>(width) * static_cast<size_t>(height);
      // convert rgba to bgra
      for (size_t i = 0; i < pixel_count; i++) {
          uint8_t temp = data[i * 4];
          data[i * 4] = data[i * 4 + 2];
          data[i * 4 + 2] = temp;
      }

      HBITMAP bitmap = CreateBitmap(width, height, 1, 32, data.data());
      if (!bitmap) {
          result->Error("0", "Invalid Image Data");
          return;
      }

      if (OpenClipboard(nullptr)) {
          EmptyClipboard();
          HANDLE placed = SetClipboardData(CF_BITMAP, bitmap);
          CloseClipboard();
          if (placed != nullptr) {
              result->Success();
          } else {
              DeleteObject(bitmap);
              result->Error("CLIPBOARD_ERROR", "SetClipboardData failed");
          }
      } else {
          DeleteObject(bitmap);
          result->Error("CLIPBOARD_ERROR", "Failed to open clipboard");
      }
  });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  mainThreadAlive = false;
  if (monitorThread != nullptr) {
      if (monitorThread->joinable()) {
          monitorThread->join();
      }
      delete monitorThread;
      monitorThread = nullptr;
  }

  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void mouse_side_button_listener(unsigned int input)
{
    if(mouseEvents != nullptr)
    {
        mouseEvents->Success(static_cast<int>(input));
    }
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
    if (message == WM_PARENTNOTIFY && LOWORD(wparam) == WM_XBUTTONDOWN)
    {
        UINT button = HIWORD(wparam);
        if (button == XBUTTON1)
        {
            mouse_side_button_listener(0);
        }
        else if (button == XBUTTON2)
        {
            mouse_side_button_listener(1);
        }
    }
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
    }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
