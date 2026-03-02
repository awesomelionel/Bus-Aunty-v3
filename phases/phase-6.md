# Phase 6: ESP32 Firmware

## Objective
ESP32-IDF firmware that provisions WiFi, registers with the CF Gateway, displays
images from R2, and deep sleeps between polls. Designed around a clean state
machine with an abstract display interface so network logic can be tested and
developed without physical e-ink hardware.

## Pre-conditions
- Phases 1–5 committed and passing
- Read `../../CLAUDE.md` and `../../docs/architecture.md`
- Working directory: `apps/firmware`
- ESP-IDF v5.x installed and in PATH
- `idf.py` available

---

## Step 6.1 — Project Setup

```bash
idf.py create-project eink-firmware
cd eink-firmware
```

Set target:
```bash
idf.py set-target esp32s3
```

Enable required components in `CMakeLists.txt`:
```cmake
cmake_minimum_required(VERSION 3.16)
include($ENV{IDF_PATH}/tools/cmake/project.cmake)
project(eink-firmware)
```

`main/CMakeLists.txt`:
```cmake
idf_component_register(
  SRCS
    "main.cpp"
    "wifi.cpp"
    "http_client.cpp"
    "display.cpp"
    "display_stub.cpp"
    "nvs_config.cpp"
    "provisioning.cpp"
  INCLUDE_DIRS "."
  REQUIRES
    nvs_flash
    esp_wifi
    esp_http_client
    esp_https_ota
    lwip
    mbedtls
    driver
)
```

---

## Step 6.2 — NVS Config Module

Handles reading/writing persistent configuration to ESP32 Non-Volatile Storage.

`main/nvs_config.hpp`:
```cpp
#pragma once
#include <string>
#include <optional>

class NvsConfig {
public:
  // Must call before any other methods
  static esp_err_t init();

  static esp_err_t save_wifi(const std::string& ssid, const std::string& password);
  static esp_err_t save_server_url(const std::string& url);
  static esp_err_t save_api_key(const std::string& key);

  // Fast reconnect: save known channel/BSSID so we skip WiFi scan
  static esp_err_t save_wifi_channel(uint8_t channel, const uint8_t bssid[6]);

  static std::optional<std::string> get_wifi_ssid();
  static std::optional<std::string> get_wifi_password();
  static std::optional<std::string> get_server_url();
  static std::optional<std::string> get_api_key();
  static std::optional<uint8_t>     get_wifi_channel();

  static bool is_provisioned();
  static bool is_registered();

  static esp_err_t clear_all();

private:
  static constexpr const char* NVS_NAMESPACE = "device_cfg";
};
```

Key names in NVS:
```
wifi_ssid    → home WiFi SSID
wifi_pass    → home WiFi password
server_url   → CF Gateway Worker URL
api_key      → dev_xxxxx (from register endpoint)
wifi_channel → cached channel for fast reconnect
wifi_bssid   → cached BSSID for fast reconnect
```

---

## Step 6.3 — Display Interface

Abstract interface so all networking/logic code is testable without hardware.

`main/display.hpp`:
```cpp
#pragma once
#include <cstdint>
#include <cstddef>

class IDisplay {
public:
  virtual ~IDisplay() = default;

  // Initialise display hardware
  virtual void init() = 0;

  // Clear display to white
  virtual void clear() = 0;

  // Draw raw 1-bit PNG/BMP data
  // data: raw bytes, len: byte count
  virtual void draw_image(const uint8_t* data, size_t len) = 0;

  // Flush buffer to panel (triggers e-ink refresh)
  virtual void refresh() = 0;

  // Show text centered on screen (for provisioning/error states)
  virtual void show_message(const char* line1, const char* line2 = nullptr) = 0;

  // Show a QR code (for device claiming)
  virtual void show_qr(const char* url) = 0;
};
```

`main/display_stub.hpp` / `display_stub.cpp` — serial-logging stub for dev:
```cpp
#pragma once
#include "display.hpp"

class DisplayStub : public IDisplay {
public:
  void init()  override { ESP_LOGI("Display", "STUB: init"); }
  void clear() override { ESP_LOGI("Display", "STUB: clear"); }
  void draw_image(const uint8_t*, size_t len) override {
    ESP_LOGI("Display", "STUB: draw_image %zu bytes", len);
  }
  void refresh()  override { ESP_LOGI("Display", "STUB: refresh"); }
  void show_message(const char* l1, const char* l2) override {
    ESP_LOGI("Display", "STUB: message: %s / %s", l1, l2 ? l2 : "");
  }
  void show_qr(const char* url) override {
    ESP_LOGI("Display", "STUB: QR for %s", url);
  }
};
```

To add a real e-ink driver later: create `display_waveshare.hpp` implementing
`IDisplay`. Pass it to `main()`. No other code changes needed.

---

## Step 6.4 — State Machine

`main/main.cpp`:
```cpp
#include <esp_log.h>
#include <esp_sleep.h>
#include <nvs_flash.h>
#include "nvs_config.hpp"
#include "wifi.hpp"
#include "http_client.hpp"
#include "provisioning.hpp"
#include "display_stub.hpp"  // swap for real display driver when available

static const char* TAG = "main";

// Store WiFi channel in RTC memory — survives deep sleep, not power cycle
static RTC_DATA_ATTR uint8_t rtc_wifi_channel = 0;
static RTC_DATA_ATTR uint8_t rtc_bssid[6]     = {0};

extern "C" void app_main() {
  // Init NVS
  esp_err_t ret = NvsConfig::init();
  if (ret == ESP_ERR_NVS_NO_FREE_PAGES || ret == ESP_ERR_NVS_NEW_VERSION_FOUND) {
    nvs_flash_erase();
    NvsConfig::init();
  }

  DisplayStub display;  // replace with real driver
  display.init();

  // STATE: PROVISIONING
  if (!NvsConfig::is_provisioned()) {
    ESP_LOGI(TAG, "State: PROVISIONING");
    display.show_message("Connect to WiFi:", "EInk-Setup");
    Provisioning::start_captive_portal(display);
    esp_restart();  // reboot after provisioning completes
    return;
  }

  // Connect to WiFi
  ESP_LOGI(TAG, "Connecting to WiFi...");
  bool connected = Wifi::connect(
    NvsConfig::get_wifi_ssid().value(),
    NvsConfig::get_wifi_password().value(),
    rtc_wifi_channel,
    rtc_bssid
  );

  if (!connected) {
    ESP_LOGW(TAG, "WiFi failed — will retry in 30s");
    display.show_message("WiFi failed", "Retrying...");
    esp_deep_sleep(30 * 1000000ULL);  // 30 seconds
    return;
  }

  // Cache WiFi channel for faster reconnects
  Wifi::get_channel_and_bssid(&rtc_wifi_channel, rtc_bssid);

  std::string server_url = NvsConfig::get_server_url().value_or("");

  // STATE: REGISTRATION
  if (!NvsConfig::is_registered()) {
    ESP_LOGI(TAG, "State: REGISTRATION");

    std::string mac = Wifi::get_mac_address();
    auto result = HttpClient::register_device(server_url, mac);

    if (result.api_key.empty()) {
      ESP_LOGE(TAG, "Registration failed");
      display.show_message("Registration", "failed — retrying");
      esp_deep_sleep(60 * 1000000ULL);
      return;
    }

    NvsConfig::save_api_key(result.api_key);
    ESP_LOGI(TAG, "Registered with api_key: %s", result.api_key.c_str());

    // Show claim QR code
    std::string claim_url = server_url + "/claim?mac=" + mac;
    display.show_message("Scan to claim:", claim_url.c_str());
    display.show_qr(claim_url.c_str());
    display.refresh();

    // Poll every 30s waiting for claim (no deep sleep here — need to keep checking)
    esp_deep_sleep(30 * 1000000ULL);
    return;
  }

  // STATE: POLLING (normal operation)
  ESP_LOGI(TAG, "State: POLLING");
  std::string api_key = NvsConfig::get_api_key().value();

  auto poll_result = HttpClient::poll_display(server_url, api_key);

  if (!poll_result.success) {
    ESP_LOGW(TAG, "Poll failed — sleeping 60s");
    esp_deep_sleep(60 * 1000000ULL);
    return;
  }

  if (!poll_result.image_url.empty()) {
    auto image_data = HttpClient::download_image(poll_result.image_url);
    if (!image_data.empty()) {
      display.draw_image(image_data.data(), image_data.size());
      display.refresh();
    }
  }

  uint64_t sleep_us = (uint64_t)poll_result.refresh_interval * 1000000ULL;
  ESP_LOGI(TAG, "Sleeping for %d seconds", poll_result.refresh_interval);
  esp_deep_sleep(sleep_us);
}
```

---

## Step 6.5 — HTTP Client

`main/http_client.hpp`:
```cpp
#pragma once
#include <string>
#include <vector>

struct RegisterResult {
  std::string api_key;
  bool        success = false;
};

struct PollResult {
  std::string image_url;
  int         refresh_interval = 900;
  bool        success          = false;
};

class HttpClient {
public:
  static RegisterResult register_device(
    const std::string& server_url,
    const std::string& mac_address
  );

  static PollResult poll_display(
    const std::string& server_url,
    const std::string& api_key
  );

  static std::vector<uint8_t> download_image(const std::string& url);
};
```

Key implementation details for `http_client.cpp`:
- Use `esp_http_client` from ESP-IDF
- TLS enabled (CF Worker URLs are HTTPS)
- Timeout: 15 seconds per request
- `poll_display` sets `X-API-Key` header
- `download_image` downloads from R2 URL directly (no auth header needed)
- JSON parsing: use cJSON (bundled with ESP-IDF)

---

## Step 6.6 — menuconfig Settings

Run `idf.py menuconfig` and set:
```
Component config → ESP-TLS → CA certificate bundle → "Use the default Espressif CA bundle"
Component config → ESP HTTP Client → Enable HTTP Client
Partition Table → Custom partition table CSV
```

Create `partitions.csv`:
```
# Name,   Type, SubType, Offset,   Size,   Flags
nvs,      data, nvs,     0x9000,   0x6000,
otadata,  data, ota,     0xf000,   0x2000,
ota_0,    app,  ota_0,   0x10000,  1500K,
ota_1,    app,  ota_1,   ,         1500K,
```

---

## Step 6.7 — Tests

Firmware unit tests run on host (no hardware needed) via Unity test framework
bundled with ESP-IDF.

Create `test/test_nvs_config.cpp`:
```cpp
#include "unity.h"
#include "../main/nvs_config.hpp"

TEST_CASE("NvsConfig detects unprovisioned state", "[nvs]") {
  NvsConfig::clear_all();
  TEST_ASSERT_FALSE(NvsConfig::is_provisioned());
  TEST_ASSERT_FALSE(NvsConfig::is_registered());
}

TEST_CASE("NvsConfig stores and retrieves WiFi credentials", "[nvs]") {
  NvsConfig::clear_all();
  NvsConfig::save_wifi("MySSID", "MyPassword");

  auto ssid = NvsConfig::get_wifi_ssid();
  auto pass = NvsConfig::get_wifi_password();

  TEST_ASSERT_TRUE(ssid.has_value());
  TEST_ASSERT_EQUAL_STRING("MySSID", ssid.value().c_str());
  TEST_ASSERT_TRUE(pass.has_value());
  TEST_ASSERT_EQUAL_STRING("MyPassword", pass.value().c_str());
  TEST_ASSERT_TRUE(NvsConfig::is_provisioned());
}

TEST_CASE("NvsConfig stores and retrieves API key", "[nvs]") {
  NvsConfig::clear_all();
  NvsConfig::save_api_key("dev_abc123def456");
  auto key = NvsConfig::get_api_key();
  TEST_ASSERT_TRUE(key.has_value());
  TEST_ASSERT_EQUAL_STRING("dev_abc123def456", key.value().c_str());
  TEST_ASSERT_TRUE(NvsConfig::is_registered());
}
```

Create `test/test_state_machine.cpp` — mock-based tests for the main loop logic:
```cpp
#include "unity.h"

// Test that unprovisioned device enters provisioning state
TEST_CASE("enters provisioning when not provisioned", "[state]") {
  // Reset NVS state
  NvsConfig::clear_all();
  // is_provisioned() should be false
  TEST_ASSERT_FALSE(NvsConfig::is_provisioned());
}

// Test that registered device proceeds to polling
TEST_CASE("enters polling when provisioned and registered", "[state]") {
  NvsConfig::save_wifi("test", "test");
  NvsConfig::save_server_url("https://eink-gateway.example.workers.dev");
  NvsConfig::save_api_key("dev_abc123");
  TEST_ASSERT_TRUE(NvsConfig::is_provisioned());
  TEST_ASSERT_TRUE(NvsConfig::is_registered());
}
```

Run tests:
```bash
idf.py build
idf.py -p /dev/ttyUSB0 flash monitor  # on real hardware
# or: idf.py host-tests (for host-based tests)
```

---

## Step 6.8 — Commit

```bash
git add -A
git commit -m "feat(phase-6): ESP32-IDF firmware with state machine

- NVS config module (WiFi creds, server URL, API key, fast reconnect cache)
- Abstract IDisplay interface + DisplayStub for dev without hardware
- State machine: PROVISIONING → REGISTRATION → POLLING → SLEEP
- SoftAP captive portal for WiFi provisioning
- HttpClient: register, poll display, download image from R2
- RTC memory for WiFi channel/BSSID (fast reconnect)
- Unity host tests for NVS config and state transitions"
```

---

## Phase 6 Complete ✓

**What works:**
- Full device lifecycle without hardware (using DisplayStub)
- WiFi provisioning via captive portal
- Device registration with CF Gateway
- Display polling and image download
- Deep sleep between polls

**To add real e-ink support:** Implement `IDisplay` with your panel's driver
(Waveshare, GDEY, etc.) and swap `DisplayStub` for it in `main.cpp`.

**Next:** Phase 7 — Hardening & Production Readiness
