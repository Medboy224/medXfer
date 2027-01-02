#include "flutter_window.h"

#include <flutter/standard_method_codec.h>

#include <memory>
#include <optional>
#include <string>

#include "flutter/generated_plugin_registrant.h"
#include "single_instance.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }
  alive_ = std::make_shared<std::atomic<bool>>(true);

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
  CleanupStaleWifiProfiles();
  hotspot_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.medxfer.app/hotspot",
      &flutter::StandardMethodCodec::GetInstance());
  hotspot_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "start") {
      const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
      auto text = [args](const char* key) -> std::string {
        if (!args) return "";
        auto it = args->find(flutter::EncodableValue(key));
        if (it == args->end()) return "";
        const auto* s = std::get_if<std::string>(&it->second);
        return s ? *s : "";
      };
      // Answered once the group runs, the window drawing meanwhile.
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> reply = std::move(result);
      auto alive = alive_;
      hotspot_.Start(text("ssid"), text("passphrase"), [reply, alive](std::optional<HotspotError> error, HotspotInterface group) {
        if (!alive->load()) return;
        if (error) {
          reply->Error(error->code, error->message);
          return;
        }
        reply->Success(flutter::EncodableValue(flutter::EncodableMap{
            {flutter::EncodableValue("name"), flutter::EncodableValue(group.name)},
            {flutter::EncodableValue("index"), flutter::EncodableValue(static_cast<int32_t>(group.index))},
            {flutter::EncodableValue("address"), flutter::EncodableValue(group.address)},
            {flutter::EncodableValue("prefix"), flutter::EncodableValue(static_cast<int32_t>(group.prefix))},
            {flutter::EncodableValue("windowsDhcp"), flutter::EncodableValue(group.windows_dhcp)},
            {flutter::EncodableValue("heldBy"), flutter::EncodableValue(group.held_by)},
            {flutter::EncodableValue("sharingAddress"), flutter::EncodableValue(group.sharing_address)},
        }));
      });
    } else if (call.method_name() == "stop") {
      hotspot_.Stop();
      result->Success();
    } else if (call.method_name() == "join") {
      const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
      auto text = [args](const char* key) -> std::string {
        if (!args) return "";
        auto it = args->find(flutter::EncodableValue(key));
        if (it == args->end()) return "";
        const auto* s = std::get_if<std::string>(&it->second);
        return s ? *s : "";
      };
      int security = 1;
      if (args) {
        auto it = args->find(flutter::EncodableValue("security"));
        if (it != args->end()) {
          if (const auto* n = std::get_if<int32_t>(&it->second)) security = *n;
        }
      }
      auto band = text("band");
      std::string ssid = text("ssid");
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> reply = std::move(result);
      auto alive = alive_;
      wifi_join_.Join(ssid, text("passphrase"), security, band.empty() ? 0 : band[0],
                      [reply, alive, ssid](std::optional<std::string> error, JoinedNetwork joined) {
        if (!alive->load()) return;
        if (error) {
          reply->Error(*error, *error);
          return;
        }
        reply->Success(flutter::EncodableValue(flutter::EncodableMap{
            {flutter::EncodableValue("ssid"), flutter::EncodableValue(ssid)},
            {flutter::EncodableValue("name"), flutter::EncodableValue(joined.name)},
            {flutter::EncodableValue("index"), flutter::EncodableValue(static_cast<int32_t>(joined.index))},
            {flutter::EncodableValue("address"), flutter::EncodableValue(joined.address)},
            {flutter::EncodableValue("prefix"), flutter::EncodableValue(static_cast<int32_t>(joined.prefix))},
            {flutter::EncodableValue("frequency"), flutter::EncodableValue(static_cast<int32_t>(joined.frequency))},
        }));
      });
    } else if (call.method_name() == "leave") {
      wifi_join_.Leave();
      result->Success();
    } else if (call.method_name() == "rejoin") {
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> reply = std::move(result);
      auto alive = alive_;
      wifi_join_.Rejoin([reply, alive](std::string status) {
        if (!alive->load()) return;
        reply->Success(flutter::EncodableValue(status));
      });
    } else if (call.method_name() == "alive") {
      result->Success(flutter::EncodableValue(hotspot_.Alive()));
    } else if (call.method_name() == "wifiOn" || call.method_name() == "turnWifiOn") {
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> reply = std::move(result);
      auto alive = alive_;
      auto answer = [reply, alive](bool on) {
        if (!alive->load()) return;
        reply->Success(flutter::EncodableValue(on));
      };
      if (call.method_name() == "wifiOn") {
        WifiRadioOn(answer);
      } else {
        TurnWifiOn(answer);
      }
    } else {
      result->NotImplemented();
    }
  });
  // Windows' firewall (lib/platform/firewall.dart): the networks it keeps this program out of,
  // and the user's permission to let it in.
  firewall_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.medxfer.app/firewall",
      &flutter::StandardMethodCodec::GetInstance());
  firewall_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "status") {
      flutter::EncodableList networks;
      for (const auto& n : FirewallStatus()) {
        networks.push_back(flutter::EncodableValue(flutter::EncodableMap{
            {flutter::EncodableValue("name"), flutter::EncodableValue(n.name)},
            {flutter::EncodableValue("category"), flutter::EncodableValue(n.category)},
            {flutter::EncodableValue("allowed"), flutter::EncodableValue(n.allowed)},
        }));
      }
      result->Success(flutter::EncodableValue(networks));
    } else if (call.method_name() == "allow") {
      std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> reply = std::move(result);
      FirewallAllowAsync(GetHandle(), alive_, [reply](bool allowed) {
        reply->Success(flutter::EncodableValue(allowed));
      });
    } else {
      result->NotImplemented();
    }
  });
  // The wired cards (lib/platform/cable.dart, WindowsCableLink): their addresses set by hand.
  network_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.medxfer.app/network",
      &flutter::StandardMethodCodec::GetInstance());
  network_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() == "manualWired") {
      flutter::EncodableList addresses;
      for (const auto& a : ManualWiredAddresses()) {
        addresses.push_back(flutter::EncodableValue(flutter::EncodableMap{
            {flutter::EncodableValue("card"), flutter::EncodableValue(a.card)},
            {flutter::EncodableValue("address"), flutter::EncodableValue(a.address)},
        }));
      }
      result->Success(flutter::EncodableValue(addresses));
    } else {
      result->NotImplemented();
    }
  });
  // The computer kept from sleeping while a transfer runs (lib/platform/awake.dart, #256); the
  // screen may go off. The state is this thread's, the window's, where the channel is answered.
  power_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.medxfer.app/power",
      &flutter::StandardMethodCodec::GetInstance());
  power_channel_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "keepAwake") {
      result->NotImplemented();
      return;
    }
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    bool on = false;
    if (args) {
      auto it = args->find(flutter::EncodableValue("on"));
      if (it != args->end()) {
        if (const auto* b = std::get_if<bool>(&it->second)) on = *b;
      }
    }
    SetThreadExecutionState(on ? (ES_CONTINUOUS | ES_SYSTEM_REQUIRED) : ES_CONTINUOUS);
    result->Success();
  });
  // Bluetooth Low Energy (lib/platform/ble.dart, ChannelBle): the same channel as Android's Ble.kt.
  ble_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.medxfer.app/ble",
      &flutter::StandardMethodCodec::GetInstance());
  ble_ = std::make_unique<Ble>([this, alive = alive_](const std::string& event, flutter::EncodableMap args) {
    if (!alive->load() || !ble_channel_) return;
    args[flutter::EncodableValue("event")] = flutter::EncodableValue(event);
    ble_channel_->InvokeMethod("event", std::make_unique<flutter::EncodableValue>(std::move(args)));
  });
  ble_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
    auto arg = [args](const char* key) -> const flutter::EncodableValue* {
      if (!args) return nullptr;
      auto it = args->find(flutter::EncodableValue(key));
      return it == args->end() ? nullptr : &it->second;
    };
    auto text = [&arg](const char* key) -> std::string {
      const auto* v = arg(key);
      const auto* s = v ? std::get_if<std::string>(v) : nullptr;
      return s ? *s : "";
    };
    auto bytes = [&arg](const char* key) -> std::vector<uint8_t> {
      const auto* v = arg(key);
      const auto* b = v ? std::get_if<std::vector<uint8_t>>(v) : nullptr;
      return b ? *b : std::vector<uint8_t>{};
    };
    auto flag = [&arg](const char* key) {
      const auto* v = arg(key);
      const auto* b = v ? std::get_if<bool>(v) : nullptr;
      return b ? *b : true;
    };
    const auto& m = call.method_name();
    std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> reply = std::move(result);
    auto alive = alive_;
    if (m == "enabled" || m == "turnOn") {
      auto answer = [reply, alive](bool on) {
        if (!alive->load()) return;
        reply->Success(flutter::EncodableValue(on));
      };
      if (m == "enabled") {
        ble_->Enabled(answer);
      } else {
        ble_->TurnOn(answer);
      }
    } else if (m == "openSettings") {
      ble_->OpenSettings();
      reply->Success();
    } else if (m == "permission" || m == "granted") {
      reply->Success(flutter::EncodableValue(true));  // a desktop program asks none
    } else if (m == "start") {
      ble_->Start(flag("advertise"), flag("scan"), [reply, alive](std::optional<std::string> error) {
        if (!alive->load()) return;
        if (error) {
          reply->Error(*error, *error);
        } else {
          reply->Success();
        }
      });
    } else if (m == "stop") {
      ble_->Stop();
      reply->Success();
    } else if (m == "reply") {
      ble_->Reply(text("conn"), bytes("data"));
      reply->Success();
    } else if (m == "exchange") {
      ble_->Exchange(text("device"), bytes("data"), [reply, alive](std::optional<std::string> error, std::vector<uint8_t> answer) {
        if (!alive->load()) return;
        if (error) {
          reply->Error("exchange", *error);
        } else {
          reply->Success(flutter::EncodableValue(std::move(answer)));
        }
      });
    } else if (m == "disconnect" || m == "release") {  // this computer holds no link: release closes too
      ble_->Disconnect(text("device"));
      reply->Success();
    } else if (m == "bands") {
      auto b = OwnWifiBands();
      reply->Success(flutter::EncodableValue(flutter::EncodableMap{
          {flutter::EncodableValue("create"), flutter::EncodableValue(b.create)},
          {flutter::EncodableValue("join"), flutter::EncodableValue(b.join)},
      }));
    } else {
      reply->NotImplemented();
    }
  });
  // Single-instance shell handoff (lib/platform/incoming_share.dart, #490).
  share_channel_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "dev.medxfer.app/share",
      &flutter::StandardMethodCodec::GetInstance());
  share_channel_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() == "takeInitial") {
      share_ready_ = true;
      flutter::EncodableList list;
      for (const auto& path : pending_shared_paths_) {
        list.push_back(flutter::EncodableValue(path));
      }
      pending_shared_paths_.clear();
      result->Success(flutter::EncodableValue(std::move(list)));
    } else {
      result->NotImplemented();
    }
  });
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (alive_) alive_->store(false);
  hotspot_.Stop();
  wifi_join_.Leave();
  ble_ = nullptr;
  ble_channel_ = nullptr;
  share_channel_ = nullptr;
  share_ready_ = false;
  pending_shared_paths_.clear();
  SetThreadExecutionState(ES_CONTINUOUS);
  power_channel_ = nullptr;
  hotspot_channel_ = nullptr;
  firewall_channel_ = nullptr;
  network_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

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
  }

  switch (message) {
    case WM_FONTCHANGE:
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
    case WM_COPYDATA: {
      const auto* cds = reinterpret_cast<const COPYDATASTRUCT*>(lparam);
      if (cds != nullptr &&
          cds->dwData == static_cast<ULONG_PTR>(kCopyDataSharePathsMagic) &&
          cds->cbData <= kMaxSharedPayloadBytes) {
        if (::IsIconic(hwnd)) ::ShowWindow(hwnd, SW_RESTORE);
        ::ShowWindow(hwnd, SW_SHOW);
        ::SetForegroundWindow(hwnd);
        const auto paths = DecodeSharedPathsPayload(cds->lpData, cds->cbData);
        if (!paths.empty()) {
          if (share_ready_ && share_channel_) {
            flutter::EncodableList list;
            for (const auto& path : paths) {
              list.push_back(flutter::EncodableValue(path));
            }
            share_channel_->InvokeMethod(
                "shared", std::make_unique<flutter::EncodableValue>(std::move(list)));
          } else {
            for (const auto& path : paths) {
              if (pending_shared_paths_.size() >= kMaxSharedPaths) break;
              pending_shared_paths_.push_back(path);
            }
          }
        }
        return TRUE;
      }
      break;
    }
    case WM_ENDSESSION:
      if (wparam) {
        hotspot_.Stop();
        wifi_join_.Leave();
      }
      return 0;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
