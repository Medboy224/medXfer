#include "hotspot.h"

// winsock2 before windows.h: iphlpapi needs it.
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <iphlpapi.h>
#include <shellapi.h>

#include <atomic>
#include <chrono>
#include <memory>
#include <cstdio>
#include <vector>

#include <winrt/Windows.Devices.Enumeration.h>
#include <winrt/Windows.Devices.Radios.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Security.Credentials.h>

using winrt::Windows::Devices::WiFiDirect::WiFiDirectAdvertisementPublisher;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectAdvertisementPublisherStatus;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectAdvertisementPublisherStatusChangedEventArgs;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectConnectionListener;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectConnectionRequest;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectConnectionRequestedEventArgs;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectDevice;
using winrt::Windows::Devices::WiFiDirect::WiFiDirectError;
using winrt::Windows::Devices::Radios::Radio;
using winrt::Windows::Devices::Radios::RadioAccessStatus;
using winrt::Windows::Devices::Radios::RadioKind;
using winrt::Windows::Devices::Radios::RadioState;
using winrt::Windows::Security::Credentials::PasswordCredential;

namespace {

// Calls f(adapter, address, prefix) for each IPv4 address of each adapter.
template <typename F>
void ForEachIPv4(F f) {
  ULONG size = 16 * 1024;
  std::vector<unsigned char> buffer(size);
  auto* list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
  ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;
  ULONG rc = GetAdaptersAddresses(AF_INET, flags, nullptr, list, &size);
  if (rc == ERROR_BUFFER_OVERFLOW) {
    buffer.resize(size);
    list = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(buffer.data());
    rc = GetAdaptersAddresses(AF_INET, flags, nullptr, list, &size);
  }
  if (rc != NO_ERROR) return;
  for (auto* a = list; a; a = a->Next) {
    for (auto* u = a->FirstUnicastAddress; u; u = u->Next) {
      if (u->Address.lpSockaddr->sa_family != AF_INET) continue;
      char text[INET_ADDRSTRLEN] = {};
      auto* in = reinterpret_cast<sockaddr_in*>(u->Address.lpSockaddr);
      inet_ntop(AF_INET, &in->sin_addr, text, sizeof(text));
      f(*a, std::string(text), u->OnLinkPrefixLength);
    }
  }
}

bool IsLinkLocal(const std::string& address) { return address.rfind("169.254.", 0) == 0; }

// The group's interface: the Wi-Fi Direct virtual adapter that is up, with its IPv4 address,
// the one Windows' connection sharing gives it rather than a link-local one (169.254.x.x/16,
// what it has when nothing serves addresses).
std::optional<HotspotInterface> FindGroupInterface() {
  std::optional<HotspotInterface> found;
  ForEachIPv4([&found](const IP_ADAPTER_ADDRESSES& a, const std::string& address, uint8_t prefix) {
    if (a.OperStatus != IfOperStatusUp || !a.Description) return;
    if (std::wstring(a.Description).find(L"Wi-Fi Direct Virtual Adapter") == std::wstring::npos) return;
    if (found && !IsLinkLocal(found->address)) return;
    HotspotInterface out;
    out.name = winrt::to_string(a.FriendlyName ? a.FriendlyName : L"");
    out.index = a.IfIndex;
    out.address = address;
    out.prefix = prefix;
    found = out;
  });
  return found;
}

// The address of the network Windows' connection sharing serves: 192.168.137.1, unless changed
// in the registry.
std::string SharingAddress() {
  wchar_t value[64] = {};
  DWORD size = sizeof(value);
  if (RegGetValueW(HKEY_LOCAL_MACHINE, L"SYSTEM\\CurrentControlSet\\Services\\SharedAccess\\Parameters",
                   L"ScopeAddress", RRF_RT_REG_SZ, nullptr, value, &size) != ERROR_SUCCESS ||
      !value[0]) {
    return "192.168.137.1";
  }
  return winrt::to_string(value);
}

// The card, other than the group's, that holds that address: a sharing to it, or one left
// behind (real test of 29 October 2026, an Ethernet card). "" if none.
std::string HolderOf(const std::string& address, uint32_t group_index) {
  std::string holder;
  ForEachIPv4([&](const IP_ADAPTER_ADDRESSES& a, const std::string& text, uint8_t) {
    if (holder.empty() && a.IfIndex != group_index && text == address) {
      holder = winrt::to_string(a.FriendlyName ? a.FriendlyName : L"");
    }
  });
  return holder;
}

// The Wi-Fi radio; none when the computer has no Wi-Fi.
winrt::Windows::Foundation::IAsyncOperation<Radio> WifiRadio() {
  auto radios = co_await Radio::GetRadiosAsync();
  for (const auto& radio : radios) {
    if (radio.Kind() == RadioKind::WiFi) co_return radio;
  }
  co_return nullptr;
}

}  // namespace

winrt::fire_and_forget WifiRadioOn(std::function<void(bool on)> done) {
  try {
    winrt::apartment_context ui;
    bool on = true;  // no radio seen: nothing to ask the user for
    try {
      if (Radio radio = co_await WifiRadio()) on = radio.State() == RadioState::On;
    } catch (...) {
    }
    co_await ui;
    done(on);
  } catch (...) {
  }
}

winrt::fire_and_forget TurnWifiOn(std::function<void(bool on)> done) {
  try {
    winrt::apartment_context ui;
    bool on = false;
    try {
      if (co_await Radio::RequestAccessAsync() == RadioAccessStatus::Allowed) {
        if (Radio radio = co_await WifiRadio()) {
          on = co_await radio.SetStateAsync(RadioState::On) == RadioAccessStatus::Allowed;
        }
      }
    } catch (...) {
    }
    co_await ui;
    // Apps not allowed to control the radios: the user turns it on in the settings.
    if (!on) ShellExecuteW(nullptr, L"open", L"ms-settings:network-wifi", nullptr, nullptr, SW_SHOWNORMAL);
    done(on);
  } catch (...) {
  }
}

WifiDirectHotspot::~WifiDirectHotspot() {
  alive_->store(false);
  Stop();
}

winrt::fire_and_forget WifiDirectHotspot::Start(std::string ssid, std::string passphrase, Started done) {
  Stop();
  const uint64_t generation = generation_;
  auto alive = alive_;
  // The window's thread: each wait leaves it and comes back to it, and the phones' requests are
  // accepted there.
  winrt::apartment_context ui;
  WiFiDirectAdvertisementPublisher publisher{nullptr};
  winrt::event_token status_token{};
  // Windows' reason when it aborts the group (WiFiDirectError), given by its StatusChanged event
  // only, on a thread of its own.
  auto aborted_why = std::make_shared<std::atomic<int32_t>>(-1);
  auto stop_publisher = [&]() {
    if (publisher) {
      try {
        if (status_token.value != 0) publisher.StatusChanged(status_token);
        publisher.Stop();
      } catch (const winrt::hresult_error&) {
      }
    }
  };
  // Gives up: the publisher stopped, the listener let go (unless a Stop did, and maybe a new
  // Start since), the error told. Always called on the window's thread.
  auto fail = [&](const std::string& code, const std::string& message) {
    stop_publisher();
    if (alive->load() && generation == generation_) Stop();
    fprintf(stderr, "hotspot: not started, %s (%s)\n", code.c_str(), message.c_str());
    fflush(stderr);
    if (alive->load()) done(HotspotError{code, message}, HotspotInterface{});
  };
  std::optional<std::string> caught;
  try {
    publisher = WiFiDirectAdvertisementPublisher();
    auto advertisement = publisher.Advertisement();
    advertisement.IsAutonomousGroupOwnerEnabled(true);
    auto legacy = advertisement.LegacySettings();
    legacy.IsEnabled(true);
    legacy.Ssid(winrt::to_hstring(ssid));
    PasswordCredential credential;
    credential.Password(winrt::to_hstring(passphrase));
    legacy.Passphrase(credential);
    // Listening before the start, so that no request comes before it.
    WiFiDirectConnectionListener listener;
    requested_ = listener.ConnectionRequested(
        [this, alive, ui](const WiFiDirectConnectionListener&, const WiFiDirectConnectionRequestedEventArgs& args) {
          if (alive->load()) Accept(args.GetConnectionRequest(), ui, alive);
        });
    listener_ = listener;
    status_token = publisher.StatusChanged(
        [aborted_why](const WiFiDirectAdvertisementPublisher&, const WiFiDirectAdvertisementPublisherStatusChangedEventArgs& args) {
          if (args.Status() == WiFiDirectAdvertisementPublisherStatus::Aborted) {
            aborted_why->store(static_cast<int32_t>(args.Error()));
          }
        });
    // Off the window's thread too: Windows takes 0.2 to 1.4 s to start the group, the window
    // frozen as long when it waited there (real test of 30 October 2026).
    co_await winrt::resume_background();
    if (!alive->load()) {
      stop_publisher();
      co_return;
    }
    publisher.Start();
    co_await ui;
    if (!alive->load()) {
      stop_publisher();
      co_return;
    }
    if (generation != generation_) {
      fail("stopped", "stopped");
      co_return;
    }
    // Started within a few milliseconds on the probe's PC. Aborted: Windows refused, saying why
    // when it is the radio (off, or taken by the system's hotspot); without a reason, it is the
    // card or its driver (a Windows 10 PC with an Intel AC 3165 and its 2018 driver, 9 November
    // 2026).
    bool started = false;
    for (int i = 0; i < 60 && !started; ++i) {
      auto status = publisher.Status();
      if (status == WiFiDirectAdvertisementPublisherStatus::Aborted) {
        // The event may come a moment after the status: waited for, briefly.
        for (int j = 0; j < 10 && aborted_why->load() < 0; ++j) {
          co_await winrt::resume_after(std::chrono::milliseconds(20));
          if (!alive->load()) {
            stop_publisher();
            co_return;
          }
        }
        co_await ui;
        if (!alive->load()) {
          stop_publisher();
          co_return;
        }
        switch (static_cast<WiFiDirectError>(aborted_why->load())) {
          case WiFiDirectError::RadioNotAvailable:
            fail("radio_off", "the Wi-Fi Direct group was aborted: radio not available");
            break;
          case WiFiDirectError::ResourceInUse:
            fail("busy", "the Wi-Fi Direct group was aborted: resource in use");
            break;
          default:
            fail("refused", "the Wi-Fi Direct group was aborted without a reason");
        }
        co_return;
      }
      started = status == WiFiDirectAdvertisementPublisherStatus::Started;
      if (started) break;
      co_await winrt::resume_after(std::chrono::milliseconds(50));
      co_await ui;
      if (!alive->load()) {
        stop_publisher();
        co_return;
      }
      if (generation != generation_) {
        fail("stopped", "stopped");
        co_return;
      }
    }
    publisher.StatusChanged(status_token);
    status_token = {};
    if (!started) {
      fail("not_started", "the Wi-Fi Direct group did not start");
      co_return;
    }
    // Its interface comes up a moment after, and the sharing's address a moment later still:
    // 4 s for the one, 3 more for the other.
    std::optional<HotspotInterface> group;
    for (int i = 0; i < 70; ++i) {
      group = FindGroupInterface();
      if ((group && !IsLinkLocal(group->address)) || (!group && i == 40)) break;
      co_await winrt::resume_after(std::chrono::milliseconds(100));
      co_await ui;
      if (!alive->load()) {
        stop_publisher();
        co_return;
      }
      if (generation != generation_) {
        fail("stopped", "stopped");
        co_return;
      }
    }
    if (!group) {
      fail("no_interface", "the Wi-Fi Direct group has no interface");
      co_return;
    }
    HotspotInterface out = *group;
    out.windows_dhcp = !IsLinkLocal(group->address);
    if (!out.windows_dhcp) {
      // Accepting would fail after 30 s, and Windows drop the phone then: unanswered, it keeps
      // it 2 minutes, and the phone comes back by itself (WifiJoin.kt).
      listener_.ConnectionRequested(requested_);
      listener_ = nullptr;
      out.sharing_address = SharingAddress();
      out.held_by = HolderOf(out.sharing_address, group->index);
    }
    publisher_ = publisher;
    group_index_ = group->index;
    done(std::nullopt, out);
  } catch (const winrt::hresult_error& e) {
    caught = winrt::to_string(e.message());
  } catch (const std::exception& e) {
    caught = e.what();
  } catch (...) {
    caught = "unexpected error";
  }
  if (caught) {
    try {
      co_await ui;
      if (!alive->load()) {
        stop_publisher();
        co_return;
      }
      fail("failed", *caught);
    } catch (...) {
      stop_publisher();
    }
  }
}

winrt::fire_and_forget WifiDirectHotspot::Accept(WiFiDirectConnectionRequest request,
                                                 winrt::apartment_context ui,
                                                 std::shared_ptr<std::atomic<bool>> alive) {
  std::string name;
  try {
    name = winrt::to_string(request.DeviceInformation().Name());
    // As Microsoft's Wi-Fi Direct sample does it: on the window's thread ("FromIdAsync needs to be
    // called from the UI thread"), without pairing for a client of the legacy settings. Then all
    // of this runs on that thread, as Start and Stop do. Accepted in 93 ms on the PC of the real
    // test of 29 October 2026, once Windows served the addresses.
    co_await ui;
    if (!alive->load()) co_return;
    WiFiDirectDevice device = co_await WiFiDirectDevice::FromIdAsync(request.DeviceInformation().Id());
    co_await ui;
    if (!alive->load()) {
      if (device) device.Close();
      co_return;
    }
    if (!device) {
      fprintf(stderr, "hotspot: %s not accepted\n", name.c_str());
      fflush(stderr);
    } else if (publisher_) {
      accepted_.push_back(device);
    } else {
      device.Close();
    }
  } catch (const winrt::hresult_error& e) {
    fprintf(stderr, "hotspot: %s not accepted: 0x%08X %s\n", name.c_str(), static_cast<unsigned>(e.code()),
            winrt::to_string(e.message()).c_str());
    fflush(stderr);
  } catch (...) {
  }
}

void WifiDirectHotspot::Stop() {
  ++generation_;  // a Start still waiting gives up
  if (listener_) {
    listener_.ConnectionRequested(requested_);
    listener_ = nullptr;
  }
  for (auto& device : accepted_) device.Close();
  accepted_.clear();
  if (!publisher_) return;
  try {
    publisher_.Stop();  // 31 ms on the PC of the real test: on the window's thread
  } catch (const winrt::hresult_error&) {
    // Stopped already: nothing left to do.
  }
  publisher_ = nullptr;
  group_index_ = 0;
}

bool WifiDirectHotspot::Alive() {
  if (!publisher_) return false;
  auto group = FindGroupInterface();  // an adapter up, with an address
  return group && group->index == group_index_;
}
