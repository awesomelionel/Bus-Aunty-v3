# ESP32 Firmware — Package Context

## What This Package Does
Firmware for ESP32-S3 with e-ink display.
- WiFi provisioning via SoftAP captive portal
- Device registration on first boot (POST /api/device/register)
- Display poll loop (GET /api/device/display)
- PNG download from R2 URL
- E-ink display rendering
- Deep sleep for server-specified interval

## Tech Stack
- ESP-IDF (not Arduino)
- C++ (C++17 features ok)
- cJSON for JSON parsing (bundled with IDF)
- esp_http_client for HTTP
- Unity framework for unit tests
- Abstract IDisplay interface for display driver

## Critical Rules
- NEVER hardcode WiFi credentials, server URL, or API key in source
- ALL config lives in NVS flash under namespace "device_cfg"
- Sleep interval comes from server response, never hardcoded
- Use IDisplay interface — never call driver functions directly in main.cpp
- RTC memory for WiFi BSSID + channel (fast reconnect after deep sleep)

## NVS Keys (namespace: "device_cfg")
- wifi_ssid, wifi_pass, server_url, api_key

## State Machine States
BOOT → CHECK_PROVISIONED → PROVISIONING (if no WiFi)
     → CONNECT_WIFI → REGISTER_DEVICE (if no api_key)
     → POLL_SERVER → DOWNLOAD_IMAGE → DISPLAY_IMAGE → DEEP_SLEEP
     Any failure → ERROR_SLEEP (60s) → wake → CONNECT_WIFI

## Testing Approach
Unit tests (Unity, runs on device or QEMU):
  - Test pure logic functions (sleep interval calculation, JSON parsing)
  - Do NOT test hardware interaction in unit tests

Integration (manual, requires hardware):
  - Flash and observe serial output for each state transition
  - Verify WiFi fast reconnect using RTC-cached BSSID

## Current Phase
Run: git log --oneline -10
Then read: docs/phases/PHASE_6.md
