# SafeGuard Combo — LoRa Gateway & Camera AI Fire Detection

Hệ thống giám sát **Sạt lở đất – Lũ lụt – Cháy nổ** kết hợp **Camera AI NCNN nhận diện lửa trên điện thoại** và kích hoạt **Còi + LED trên Gateway ESP32**.

## Thành phần
- **`Gateway.ino`**: Firmware ESP32 LoRa Gateway (`CHIP_ID = "satlo"`), kết nối MQTT WSS (`wss://mqtt.duynguyen.io.vn:443/mqtt`), đọc 2 node LoRa (Sạt lở/Cháy + Lũ/Mưa), điều khiển còi `GPIO13` & LED `GPIO25`, lắng nghe topic **`Camfire`**.
- **`mobile/`**: Ứng dụng Flutter Android/iOS:
  - Đăng nhập / Đăng ký / Quên mật khẩu & cấu hình **Chip ID** (mặc định `satlo`).
  - Dashboard thời gian thực hiển thị góc nghiêng, sạt lở, lửa IR, khói MQ-2, lượng mưa, mực nước, lũ lụt và nút điều khiển **Còi & LED Gateway (`Camfire`)**.
  - **Camera AI NCNN on-device**: dùng model pretrained YOLOv8n Fire/Smoke (`fiacecson20/cctv-ai-fire-smoke`, `320×320` NCNN C++ FFI) trên Camera điện thoại hoặc RTSP. Khi phát hiện **Lửa**, app tự động gửi `"1"` lên topic MQTT `Camfire` để **bật còi hú và LED cảnh báo trên Gateway** (và gửi `"0"` để tắt khi an toàn hoặc bấm nút tắt thủ công).
- **`tools/export_fire_ncnn.py`**: Script chuyển đổi model YOLOv8n Fire & Smoke sang NCNN (`fire.param`, `fire.bin`).

## Build & Release
Tag `v*` (ví dụ `v1.0.0`) tự động build Android APK (`arm64-v8a`, `armeabi-v7a`, `x86_64`), Android AAB và iOS unsigned IPA qua GitHub Actions.
