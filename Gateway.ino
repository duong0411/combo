#include <Adafruit_GFX.h>
#include <Adafruit_ILI9341.h>
#include <DNSServer.h>
#include <LoRa.h>
#include <Preferences.h>
#include <SPI.h>
#include <WebServer.h>
#include <WiFi.h>
#include <math.h>
#include <stdarg.h>

// WebSocketsClient PHAI include truoc MQTTPubSubClient (khong sap xep lai)
#include <WebSocketsClient.h>

#include <MQTTPubSubClient.h>


// Buffer MQTT
using MqttClient512 = arduino::mqtt::PubSubClient<512>;

void drawFooterLine(const String &text, uint16_t color);
void releaseTftBus();
void prepareLoRaBus();
void updatePacketCountUI();
void uiClearPrint(int x, int y, int w, int h, uint16_t bg, uint16_t fg,
                  const char *text);
void uiClearPrintf(int x, int y, int w, int h, uint16_t bg, uint16_t fg,
                   const char *fmt, ...);

// ================================================================
// TFT 2.4" ILI9341 (SPI) — dùng chung bus VSPI với LoRa Ra-01
// ================================================================
#define TFT_CS 15
#define TFT_DC 2
#define TFT_RST 4

Adafruit_ILI9341 tft = Adafruit_ILI9341(TFT_CS, TFT_DC, TFT_RST);

// ================================================================
// LoRa Ra-01 (SX1278) — SPI
// NSS=CS, RST, DIO0; SCK/MISO/MOSI chung với TFT
// ================================================================
// Chân thường (tránh strapping 0/2/12/15 và flash 6-11). GPIO5 dùng bình thường
// được.
#define LORA_SS 5
#define LORA_RST 14
#define LORA_DIO0 26
#define LORA_SCK 18
#define LORA_MISO 19
#define LORA_MOSI 23
#define LORA_FREQ 433E6
#define LORA_SYNC 0x12

// ================================================================
// WiFi config portal + MQTT WSS
// ================================================================
#define PIN_BOOT 0
#define BOOT_HOLD_MS 5000
#define AP_SSID "Satlo-Config"
#define AP_PASS "12345678"
#define WIFI_CONNECT_TIMEOUT_MS 12000

#define MQTT_HOST "mqtt.duynguyen.io.vn"
#define MQTT_PORT 443
#define MQTT_PATH "/mqtt"
#define MQTT_RECONNECT_MS 5000

#define CHIP_ID "satlo"
#define DEV_STATUS "satlo_status"
#define DEV_SLIDE "satlo_slide"
#define DEV_FIRE "satlo_fire"
#define DEV_FLAME "satlo_flame"
#define DEV_TILT "satlo_tilt"
#define DEV_FLOOD "satlo_flood"
#define DEV_RAIN "satlo_rain"
#define DEV_DIST "satlo_dist"
#define DEV_VITALS "satlo_vitals"
#define TOPIC_CAMFIRE "Camfire"

// ================================================================
// LED + Còi cảnh báo
// ================================================================
#define PIN_ALERT_LED 25
#define PIN_BUZZER 13 // active-LOW (D13)
#define BUZZER_ACTIVE_LOW 1
#define ALERT_LINK_TIMEOUT_MS 20000

enum AlertLevel : uint8_t { ALERT_OK = 0, ALERT_WARN = 1, ALERT_DANGER = 2 };

AlertLevel currentAlert = ALERT_OK;
String alertReason = "";
unsigned long lastAlertToggleMs = 0;
bool alertOutputOn = false;
bool hasValidSensorLink = false;
unsigned long lastValidSensorMs = 0;

// ================================================================
// Ngưỡng cảnh báo (cài qua WiFi portal, lưu flash)
// ================================================================
struct Thresholds {
  float tiltWarnDeg;     // góc nghiêng -> CANH BAO (đồng bộ với node: 20)
  int smokeWarnRaw;      // khói MQ-2 (ADC) -> CANH BAO
  int smokeDangerRaw;    // khói MQ-2 (ADC) -> NGUY HIEM
  int rainHeavyPct;      // mưa to khi >= %
  float distFloodCm;     // nước cao (lũ) khi khoảng cách <= cm
  float distHeavyMargin; // nới thêm cm khi đang mưa to
  int nodeTimeoutSec;    // quá thời gian này không nhận gói -> node mất kết nối
};

#define DEF_TILT_WARN_DEG 20.0f
#define DEF_SMOKE_WARN_RAW 1200
#define DEF_SMOKE_DANGER_RAW 1800
#define DEF_RAIN_HEAVY_PCT 60
#define DEF_DIST_FLOOD_CM 20.0f
#define DEF_DIST_MARGIN_CM 8.0f
#define DEF_NODE_TIMEOUT_SEC 30

Thresholds thr = {DEF_TILT_WARN_DEG,  DEF_SMOKE_WARN_RAW, DEF_SMOKE_DANGER_RAW,
                  DEF_RAIN_HEAVY_PCT, DEF_DIST_FLOOD_CM,  DEF_DIST_MARGIN_CM,
                  DEF_NODE_TIMEOUT_SEC};
Preferences thrPrefs;

unsigned long lastSlideMs = 0;
unsigned long lastFloodMs = 0;
unsigned long lastNodeCheckMs = 0;

void updateStatusBanner();
void publishMqttAll();

WebServer server(80);
DNSServer dnsServer;
Preferences wifiPrefs;
WebSocketsClient wsClient;
MqttClient512 mqttClient;

bool configPortalActive = false;
unsigned long bootPressStart = 0;
bool bootWasPressed = false;
bool bootTriggered = false;

String wifiSsid = "";
String wifiPass = "";
bool wifiConnected = false;
bool lastGlobeConnected = false;
unsigned long lastWifiCheckMs = 0;
unsigned long lastMqttReconnectMs = 0;

unsigned long packetCount = 0;
unsigned long lastPacketTime = 0;

#define GLOBE_CX 302
#define GLOBE_CY 12
#define GLOBE_R 8

// Layout TFT 320x240 (rotation 3)
#define UI_HDR_Y 0
#define UI_HDR_H 24
#define UI_BAR_Y 24
#define UI_BAR_H 16
#define UI_STATUS_Y 42
#define UI_STATUS_H 30
#define UI_LEFT_X 4
#define UI_LEFT_Y 76
#define UI_LEFT_W 154
#define UI_LEFT_H 120
#define UI_RIGHT_X 162
#define UI_RIGHT_Y 76
#define UI_RIGHT_W 154
#define UI_RIGHT_H 120
#define UI_CAM_X 4
#define UI_CAM_Y 199
#define UI_CAM_W 312
#define UI_CAM_H 18
#define UI_FOOT_Y 220
#define UI_FOOT_H 20

struct SlideFireData {
  bool valid;
  unsigned long id;
  float ax, ay, az;
  float tiltDeg;
  bool flame;
  bool fireCam; // cờ khói MQ-2 (giữ tên trường để tương thích)
  bool slide;
  uint8_t
      fireLv;   // 0 OK, 1 nghi ngờ, 2 cháy (node đã gộp lửa IR + khói MQ-2)
  uint8_t conf;     // 0..100
  int smokeRaw;     // giá trị ADC MQ-2 (0..4095)
  bool hasSmokeRaw; // gói tin có kèm trường |SMOKE: hay không
};

struct FloodData {
  bool valid;
  unsigned long id;
  int rainPct; // 0..100 (cao = mưa nhiều)
  float distCm;
  bool flood;
  bool heavyRain;
};

SlideFireData lastSlide = {};
FloodData lastFlood = {};
bool hasSlide = false;
bool hasFlood = false;
bool camfireAlert = false;
bool hasCamfireMsg = false;

#define ALERT_WARN_PERIOD_MS 700
#define ALERT_DANGER_PERIOD_MS 220

bool alertBuzzerEnabled = false;

// -------------------- Alert --------------------
void setAlertOutputs(bool ledOn, bool buzzerOn) {
  digitalWrite(PIN_ALERT_LED, ledOn ? HIGH : LOW);
#if BUZZER_ACTIVE_LOW
  digitalWrite(PIN_BUZZER, buzzerOn ? LOW : HIGH);
#else
  digitalWrite(PIN_BUZZER, buzzerOn ? HIGH : LOW);
#endif
  alertOutputOn = ledOn;
}

void setAlertOutputs(bool on) { setAlertOutputs(on, on); }

void silenceAlerts() {
  currentAlert = ALERT_OK;
  alertReason = "";
  alertBuzzerEnabled = false;
  setAlertOutputs(false);
}

bool slideNodeOnline() {
  return hasSlide &&
         (millis() - lastSlideMs <= (unsigned long)thr.nodeTimeoutSec * 1000UL);
}

bool floodNodeOnline() {
  return hasFlood &&
         (millis() - lastFloodMs <= (unsigned long)thr.nodeTimeoutSec * 1000UL);
}

// Tính lại cờ khói và mức cháy theo ngưỡng MQ-2 cài trên Gateway
void applySlideThresholds(SlideFireData &p) {
  if (!p.hasSmokeRaw)
    return;
  bool smokeWarn = (p.smokeRaw >= thr.smokeWarnRaw);
  bool smokeDanger = (p.smokeRaw >= thr.smokeDangerRaw);
  p.fireCam = smokeWarn || smokeDanger;

  if (smokeDanger || (p.flame && smokeWarn) || (p.flame && p.fireLv >= 2)) {
    p.fireLv = 2;
  } else if (p.flame || smokeWarn) {
    p.fireLv = 1;
  } else {
    p.fireLv = 0;
  }
}

// Tính lại heavyRain / flood theo ngưỡng cài trên Gateway
void applyFloodThresholds(FloodData &p) {
  p.heavyRain = (p.rainPct >= thr.rainHeavyPct);
  if (p.distCm > 0 && p.distCm <= thr.distFloodCm) {
    p.flood = true;
  } else if (p.distCm > 0 && p.heavyRain &&
             p.distCm <= thr.distFloodCm + thr.distHeavyMargin) {
    p.flood = true;
  } else {
    p.flood = false;
  }
}

AlertLevel evaluateSystemAlert(String &reason, bool *needBuzzer) {
  reason = "An toan";
  bool danger = false;
  bool warn = false;
  bool sensorAlert = false; // chỉ bật còi khi có cảnh báo từ cảm biến (không bật khi chỉ mất kết nối)
  String parts;

  // Node đã từng gửi nhưng quá hạn -> mất kết nối (bỏ qua dữ liệu cũ)
  bool slideOn = slideNodeOnline();
  bool floodOn = floodNodeOnline();
  if (hasSlide && !slideOn) {
    warn = true;
    parts += "MAT NODE SAT LO/CHAY ";
  }
  if (hasFlood && !floodOn) {
    warn = true;
    parts += "MAT NODE LU ";
  }

  if (slideOn) {
    if (lastSlide.slide) {
      danger = true;
      sensorAlert = true;
      parts += "SAT LO! ";
    }
    if (lastSlide.fireLv >= 2) {
      danger = true;
      sensorAlert = true;
      parts += "CHAY RUNG! ";
    } else if (lastSlide.fireLv == 1) {
      warn = true;
      sensorAlert = true;
      parts += "Nghi ngo chay ";
    }
    if (lastSlide.fireLv < 2 && lastSlide.tiltDeg >= thr.tiltWarnDeg) {
      warn = true;
      sensorAlert = true;
      parts += "Nghieng cao ";
    }
  }

  if (camfireAlert) {
    danger = true;
    sensorAlert = true;
    parts += "CAMFIRE! ";
  }

  if (floodOn) {
    if (lastFlood.flood) {
      danger = true;
      sensorAlert = true;
      parts += "LU LUT! ";
    } else if (lastFlood.heavyRain) {
      warn = true;
      sensorAlert = true;
      parts += "Mua to ";
    }
  }

  if (needBuzzer)
    *needBuzzer = sensorAlert;

  if (danger) {
    reason = parts.length() ? parts : "NGUY HIEM";
    return ALERT_DANGER;
  }
  if (warn) {
    reason = parts.length() ? parts : "CANH BAO";
    return ALERT_WARN;
  }
  return ALERT_OK;
}

AlertLevel evaluateSystemAlert(String &reason) {
  return evaluateSystemAlert(reason, nullptr);
}

bool refreshAlertState() {
  if (configPortalActive) {
    silenceAlerts();
    return false;
  }

  hasValidSensorLink = true;
  lastValidSensorMs = millis();

  bool changed = false;
  String reason;
  bool needBuzzer = false;
  AlertLevel level = evaluateSystemAlert(reason, &needBuzzer);
  alertBuzzerEnabled = needBuzzer;
  if (level != currentAlert || reason != alertReason) {
    changed = true;
    currentAlert = level;
    alertReason = reason;
    lastAlertToggleMs = 0;
    Serial.printf(">> ALERT [%s] %s\n",
                  level == ALERT_DANGER ? "DANGER"
                                        : (level == ALERT_WARN ? "WARN" : "OK"),
                  reason.c_str());

    uint16_t fc = ILI9341_GREEN;
    if (level == ALERT_DANGER)
      fc = ILI9341_RED;
    else if (level == ALERT_WARN)
      fc = ILI9341_ORANGE;
    updateStatusBanner();
    drawFooterLine(alertReason, fc);
  }

  if (level == ALERT_OK)
    setAlertOutputs(false);
  else if (!alertBuzzerEnabled)
    setAlertOutputs(alertOutputOn, false);
  return changed;
}

// Gọi định kỳ: phát hiện node mất kết nối / kết nối lại dù không có gói mới
void pollNodeTimeouts() {
  if (configPortalActive)
    return;
  if (millis() - lastNodeCheckMs < 1000)
    return;
  lastNodeCheckMs = millis();
  if (!hasSlide && !hasFlood)
    return;
  if (refreshAlertState()) {
    publishMqttAll();
    prepareLoRaBus();
    LoRa.receive();
  }
}

void handleAlertOutputs() {
  if (configPortalActive || currentAlert == ALERT_OK) {
    if (alertOutputOn)
      setAlertOutputs(false);
    return;
  }

  unsigned long period = (currentAlert == ALERT_DANGER) ? ALERT_DANGER_PERIOD_MS
                                                        : ALERT_WARN_PERIOD_MS;

  if (millis() - lastAlertToggleMs >= period) {
    lastAlertToggleMs = millis();
    bool nextOn = !alertOutputOn;
    setAlertOutputs(nextOn, nextOn && alertBuzzerEnabled);
  }
}

// -------------------- LoRa Ra-01 (SPI) --------------------
// TFT + LoRa chung bus: luôn nhả TFT_CS trước khi đụng LoRa.
void releaseTftBus() {
  digitalWrite(TFT_CS, HIGH);
  digitalWrite(LORA_SS, HIGH);
}

void prepareLoRaBus() { releaseTftBus(); }

bool setupLoRaRa01() {
  Serial.println("\n--- KHOI TAO LORA Ra-01 (SPI SX1278) ---");
  // SPI đã begin trong setup() — chỉ nhả TFT rồi gắn chân LoRa
  prepareLoRaBus();
  LoRa.setPins(LORA_SS, LORA_RST, LORA_DIO0);
  LoRa.setSPIFrequency(4E6); // ổn định hơn khi chung bus với TFT 20MHz

  if (!LoRa.begin(LORA_FREQ)) {
    Serial.println(">> LoRa Ra-01 FAIL — kiem tra day NSS/RST/DIO0/SPI!");
    return false;
  }

  // Cấu hình tầm xa (đồng bộ 3 thiết bị)
  LoRa.setSpreadingFactor(10);    // SF10 (giảm airtime, tránh nghẽn kênh)
  LoRa.setSignalBandwidth(125E3); // 125 kHz
  LoRa.setCodingRate4(8);         // 4/8
  LoRa.setTxPower(20);            // 20 dBm
  LoRa.setSyncWord(LORA_SYNC);
  LoRa.enableCrc();
  prepareLoRaBus();
  LoRa.receive(); // RX continuous

  Serial.printf(">> LoRa OK @ %.0f MHz | SF10 | BW125 | sync=0x%02X\n",
                LORA_FREQ / 1e6, LORA_SYNC);
  Serial.println("--- GATEWAY LANG NGHE LORA ---\n");
  return true;
}

String pollLoRaPacket() {
  prepareLoRaBus();
  int packetSize = LoRa.parsePacket();
  if (packetSize <= 0)
    return String();

  String msg;
  msg.reserve(packetSize + 4);
  while (LoRa.available()) {
    msg += (char)LoRa.read();
  }
  msg.trim();
  Serial.printf(">> RSSI=%d SNR=%.1f\n", LoRa.packetRssi(), LoRa.packetSnr());
  prepareLoRaBus();
  LoRa.receive();
  return msg;
}

void updatePacketCountUI() {
  uiClearPrintf(34, UI_BAR_Y + 3, 48, 10, ILI9341_DARKCYAN, ILI9341_GREENYELLOW,
                "%lu", packetCount);
  releaseTftBus();
}

// -------------------- Parse packets --------------------
// SL#id|A:ax,ay,az|TILT:deg|FLAME:0/1|FIRE:0/1|SLIDE:0/1
SlideFireData parseSlidePacket(const String &msg) {
  SlideFireData p = {};
  p.valid = false;
  if (!msg.startsWith("SL#"))
    return p;

  int idEnd = msg.indexOf('|');
  if (idEnd < 0)
    return p;
  p.id = msg.substring(3, idEnd).toInt();

  int aPos = msg.indexOf("|A:");
  int tPos = msg.indexOf("|TILT:");
  int flPos = msg.indexOf("|FLAME:");
  int fiPos = msg.indexOf("|FIRE:");
  int sPos = msg.indexOf("|SLIDE:");
  if (aPos < 0 || tPos < 0 || flPos < 0 || fiPos < 0 || sPos < 0)
    return p;

  String aPart = msg.substring(aPos + 3, tPos);
  int c1 = aPart.indexOf(',');
  int c2 = aPart.indexOf(',', c1 + 1);
  if (c1 < 0 || c2 < 0)
    return p;
  p.ax = aPart.substring(0, c1).toFloat();
  p.ay = aPart.substring(c1 + 1, c2).toFloat();
  p.az = aPart.substring(c2 + 1).toFloat();
  p.tiltDeg = msg.substring(tPos + 6, flPos).toFloat();
  p.flame = msg.substring(flPos + 7, fiPos).toInt() != 0;
  p.fireCam = msg.substring(fiPos + 6, sPos).toInt() != 0;
  p.slide = msg.substring(sPos + 7).toInt() != 0;

  // Trường mới (tùy chọn): FIRELV / CONF / SMOKE. Thiếu thì suy ra từ flame/fireCam cũ.
  int lPos = msg.indexOf("|FIRELV:");
  int cPos = msg.indexOf("|CONF:");
  int smPos = msg.indexOf("|SMOKE:");
  if (lPos >= 0) {
    p.fireLv = (uint8_t)constrain(msg.substring(lPos + 8).toInt(), 0, 2);
  } else {
    p.fireLv = (p.flame && p.fireCam) ? 2 : ((p.flame || p.fireCam) ? 1 : 0);
  }
  p.conf = (cPos >= 0)
               ? (uint8_t)constrain(msg.substring(cPos + 6).toInt(), 0, 100)
               : 0;
  p.hasSmokeRaw = (smPos >= 0);
  p.smokeRaw = p.hasSmokeRaw ? msg.substring(smPos + 7).toInt() : 0;
  p.valid = true;
  return p;
}

// FL#id|RAIN:pct|DIST:cm|FLOOD:0/1|HEAVY:0/1
FloodData parseFloodPacket(const String &msg) {
  FloodData p = {};
  p.valid = false;
  if (!msg.startsWith("FL#"))
    return p;

  int idEnd = msg.indexOf('|');
  if (idEnd < 0)
    return p;
  p.id = msg.substring(3, idEnd).toInt();

  int rPos = msg.indexOf("|RAIN:");
  int dPos = msg.indexOf("|DIST:");
  int fPos = msg.indexOf("|FLOOD:");
  int hPos = msg.indexOf("|HEAVY:");
  if (rPos < 0 || dPos < 0 || fPos < 0 || hPos < 0)
    return p;

  p.rainPct = msg.substring(rPos + 6, dPos).toInt();
  p.distCm = msg.substring(dPos + 6, fPos).toFloat();
  p.flood = msg.substring(fPos + 7, hPos).toInt() != 0;
  p.heavyRain = msg.substring(hPos + 7).toInt() != 0;
  p.valid = true;
  return p;
}

// -------------------- UI helpers --------------------
void uiClearPrint(int x, int y, int w, int h, uint16_t bg, uint16_t fg,
                  const char *text) {
  tft.fillRect(x, y, w, h, bg);
  tft.setTextSize(1);
  tft.setTextColor(fg);
  tft.setCursor(x, y + 1);
  tft.print(text);
}

void uiClearPrintf(int x, int y, int w, int h, uint16_t bg, uint16_t fg,
                   const char *fmt, ...) {
  char buf[48];
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(buf, sizeof(buf), fmt, ap);
  va_end(ap);
  uiClearPrint(x, y, w, h, bg, fg, buf);
}

void drawFooterLine(const String &text, uint16_t color) {
  tft.fillRect(0, UI_FOOT_Y, 320, UI_FOOT_H, ILI9341_BLACK);
  tft.setTextSize(1);
  tft.setTextColor(color);
  tft.setCursor(6, UI_FOOT_Y + 6);
  String t = text;
  if (t.length() > 50)
    t = t.substring(0, 50) + "..";
  tft.print(t);
  releaseTftBus();
}

void drawNetworkGlobe(bool connected) {
  const int cx = GLOBE_CX, cy = GLOBE_CY, r = GLOBE_R;
  const uint16_t COLOR_OK = 0x3DFF;
  const uint16_t COLOR_OK_FILL = 0x14B7;
  const uint16_t COLOR_BAD = ILI9341_RED;
  const uint16_t COLOR_BAD_FILL = 0x8800;

  uint16_t outline = connected ? COLOR_OK : COLOR_BAD;
  uint16_t fill = connected ? COLOR_OK_FILL : COLOR_BAD_FILL;

  tft.fillRect(cx - r - 3, cy - r - 3, (r + 3) * 2 + 1, (r + 3) * 2 + 1,
               ILI9341_NAVY);
  tft.fillCircle(cx, cy, r, fill);
  tft.drawCircle(cx, cy, r, outline);
  tft.drawCircle(cx, cy, r / 2, outline);
  tft.drawFastHLine(cx - r + 1, cy, (r - 1) * 2, outline);

  if (!connected) {
    for (int t = -1; t <= 1; t++) {
      tft.drawLine(cx - r + 1, cy - r + 1 + t, cx + r - 1, cy + r - 1 + t,
                   COLOR_BAD);
      tft.drawLine(cx - r + 1, cy + r - 1 + t, cx + r - 1, cy - r + 1 + t,
                   COLOR_BAD);
    }
  }
  lastGlobeConnected = connected;
}

void systemStatusLabel(String &label, uint16_t &color, uint16_t &bg) {
  String reason;
  AlertLevel lv = evaluateSystemAlert(reason);
  if (lv == ALERT_DANGER) {
    label = "NGUY HIEM";
    color = ILI9341_WHITE;
    bg = ILI9341_RED;
  } else if (lv == ALERT_WARN) {
    label = "CANH BAO";
    color = ILI9341_BLACK;
    bg = ILI9341_ORANGE;
  } else {
    label = "AN TOAN";
    color = ILI9341_BLACK;
    bg = ILI9341_GREENYELLOW;
  }
}

void drawBaseUI() {
  tft.fillScreen(ILI9341_BLACK);

  tft.fillRect(0, UI_HDR_Y, 320, UI_HDR_H, ILI9341_NAVY);
  tft.drawRect(0, UI_HDR_Y, 320, UI_HDR_H, ILI9341_WHITE);
  tft.setTextColor(ILI9341_YELLOW);
  tft.setTextSize(2);
  tft.setCursor(8, 4);
  tft.print("SAT LO / LU");
  drawNetworkGlobe(wifiConnected);

  tft.fillRect(0, UI_BAR_Y, 320, UI_BAR_H, ILI9341_DARKCYAN);
  tft.setTextSize(1);
  tft.setTextColor(ILI9341_WHITE);
  tft.setCursor(6, UI_BAR_Y + 4);
  tft.print("GOI:");
  tft.setTextColor(ILI9341_GREENYELLOW);
  tft.setCursor(34, UI_BAR_Y + 4);
  tft.print("0");
  tft.setTextColor(ILI9341_WHITE);
  tft.setCursor(90, UI_BAR_Y + 4);
  tft.print("NODE:");
  tft.setTextColor(ILI9341_GREENYELLOW);
  tft.setCursor(126, UI_BAR_Y + 4);
  tft.print("---");
  tft.setTextColor(ILI9341_WHITE);
  tft.setCursor(210, UI_BAR_Y + 4);
  tft.print("TFT 2.4\"");

  tft.drawRect(4, UI_STATUS_Y, 312, UI_STATUS_H, ILI9341_DARKGREY);
  tft.fillRect(5, UI_STATUS_Y + 1, 310, UI_STATUS_H - 2, ILI9341_GREENYELLOW);
  tft.setTextSize(1);
  tft.setTextColor(ILI9341_NAVY);
  tft.setCursor(8, UI_STATUS_Y + 3);
  tft.print("TRANG THAI HE THONG");
  tft.setTextColor(ILI9341_BLACK);
  tft.setTextSize(2);
  tft.setCursor(100, UI_STATUS_Y + 12);
  tft.print("AN TOAN");

  // Panel sạt lở / cháy
  tft.drawRoundRect(UI_LEFT_X, UI_LEFT_Y, UI_LEFT_W, UI_LEFT_H, 3,
                    ILI9341_DARKGREY);
  tft.fillRect(UI_LEFT_X + 2, UI_LEFT_Y + 2, UI_LEFT_W - 4, 12, 0x18E3);
  tft.setTextSize(1);
  tft.setTextColor(ILI9341_ORANGE);
  tft.setCursor(UI_LEFT_X + 6, UI_LEFT_Y + 4);
  tft.print("SAT LO / CHAY");
  tft.setTextColor(ILI9341_LIGHTGREY);
  tft.setCursor(UI_LEFT_X + 6, UI_LEFT_Y + 22);
  tft.print("Tilt");
  tft.setCursor(UI_LEFT_X + 6, UI_LEFT_Y + 38);
  tft.print("Slide");
  tft.setCursor(UI_LEFT_X + 6, UI_LEFT_Y + 54);
  tft.print("Flame");
  tft.setCursor(UI_LEFT_X + 6, UI_LEFT_Y + 70);
  tft.print("Smoke");
  tft.setCursor(UI_LEFT_X + 6, UI_LEFT_Y + 86);
  tft.print("Ax Ay Az");
  tft.setTextColor(ILI9341_DARKGREY);
  tft.setCursor(UI_LEFT_X + 50, UI_LEFT_Y + 22);
  tft.print("--.- deg");
  tft.setCursor(UI_LEFT_X + 50, UI_LEFT_Y + 38);
  tft.print("---");
  tft.setCursor(UI_LEFT_X + 50, UI_LEFT_Y + 54);
  tft.print("---");
  tft.setCursor(UI_LEFT_X + 50, UI_LEFT_Y + 70);
  tft.print("---");

  // Panel lũ / mưa
  tft.drawRoundRect(UI_RIGHT_X, UI_RIGHT_Y, UI_RIGHT_W, UI_RIGHT_H, 3,
                    ILI9341_DARKGREY);
  tft.fillRect(UI_RIGHT_X + 2, UI_RIGHT_Y + 2, UI_RIGHT_W - 4, 12, 0x18E3);
  tft.setTextColor(ILI9341_CYAN);
  tft.setCursor(UI_RIGHT_X + 6, UI_RIGHT_Y + 4);
  tft.print("LU / MUA");
  tft.setTextColor(ILI9341_LIGHTGREY);
  tft.setCursor(UI_RIGHT_X + 6, UI_RIGHT_Y + 22);
  tft.print("Mua");
  tft.setCursor(UI_RIGHT_X + 6, UI_RIGHT_Y + 38);
  tft.print("Muc nuoc");
  tft.setCursor(UI_RIGHT_X + 6, UI_RIGHT_Y + 54);
  tft.print("Flood");
  tft.setCursor(UI_RIGHT_X + 6, UI_RIGHT_Y + 70);
  tft.print("Mua to");
  tft.setCursor(UI_RIGHT_X + 6, UI_RIGHT_Y + 86);
  tft.print("Dist cm");
  tft.setTextColor(ILI9341_DARKGREY);
  tft.setCursor(UI_RIGHT_X + 60, UI_RIGHT_Y + 22);
  tft.print("-- %");
  tft.setCursor(UI_RIGHT_X + 60, UI_RIGHT_Y + 38);
  tft.print("---");
  tft.setCursor(UI_RIGHT_X + 60, UI_RIGHT_Y + 54);
  tft.print("---");
  tft.setCursor(UI_RIGHT_X + 60, UI_RIGHT_Y + 70);
  tft.print("---");

  // Thanh trạng thái Camfire (đọc trực tiếp từ MQTT topic "Camfire")
  tft.drawRoundRect(UI_CAM_X, UI_CAM_Y, UI_CAM_W, UI_CAM_H, 3,
                    ILI9341_DARKGREY);
  tft.fillRect(UI_CAM_X + 2, UI_CAM_Y + 2, UI_CAM_W - 4, UI_CAM_H - 4,
               ILI9341_BLACK);
  tft.setTextSize(1);
  tft.setTextColor(ILI9341_LIGHTGREY);
  tft.setCursor(UI_CAM_X + 8, UI_CAM_Y + 5);
  tft.print("CAMFIRE:");
  tft.setTextColor(ILI9341_DARKGREY);
  tft.setCursor(UI_CAM_X + 64, UI_CAM_Y + 5);
  tft.print("---");

  drawFooterLine("Cho ban tin tu node LoRa...", ILI9341_DARKGREY);
}

void updateCamfireUI() {
  uint16_t bg = camfireAlert ? ILI9341_RED : ILI9341_BLACK;
  uint16_t border = camfireAlert ? ILI9341_RED : ILI9341_DARKGREY;
  tft.drawRoundRect(UI_CAM_X, UI_CAM_Y, UI_CAM_W, UI_CAM_H, 3, border);
  tft.fillRect(UI_CAM_X + 2, UI_CAM_Y + 2, UI_CAM_W - 4, UI_CAM_H - 4, bg);
  tft.setTextSize(1);
  tft.setTextColor(camfireAlert ? ILI9341_YELLOW : ILI9341_LIGHTGREY);
  tft.setCursor(UI_CAM_X + 8, UI_CAM_Y + 5);
  tft.print("CAMFIRE:");
  tft.setTextColor(camfireAlert
                       ? ILI9341_WHITE
                       : (hasCamfireMsg ? ILI9341_GREEN : ILI9341_DARKGREY));
  tft.setCursor(UI_CAM_X + 64, UI_CAM_Y + 5);
  tft.print(camfireAlert ? "PHAT HIEN LUA!"
                         : (hasCamfireMsg ? "AN TOAN" : "---"));
  releaseTftBus();
}

void updateStatusBanner() {
  String label;
  uint16_t color, bg;
  systemStatusLabel(label, color, bg);
  tft.fillRect(5, UI_STATUS_Y + 1, 310, UI_STATUS_H - 2, bg);
  tft.setTextSize(1);
  tft.setTextColor(ILI9341_NAVY);
  tft.setCursor(8, UI_STATUS_Y + 3);
  tft.print("TRANG THAI HE THONG");
  tft.setTextColor(color);
  tft.setTextSize(2);
  int labelX = 16 + (280 - (int)label.length() * 12) / 2;
  if (labelX < 16)
    labelX = 16;
  tft.setCursor(labelX, UI_STATUS_Y + 12);
  tft.print(label);
}

void updateSlideUI(const SlideFireData &p) {
  updatePacketCountUI();
  uiClearPrint(126, UI_BAR_Y + 3, 70, 10, ILI9341_DARKCYAN, ILI9341_GREENYELLOW,
               "SLIDE");

  const int vx = UI_LEFT_X + 50;
  const int vw = UI_LEFT_W - 56;
  uiClearPrintf(vx, UI_LEFT_Y + 22, vw, 10, ILI9341_BLACK, ILI9341_YELLOW,
                "%.1f deg", p.tiltDeg);
  uiClearPrint(vx, UI_LEFT_Y + 38, vw, 10, ILI9341_BLACK,
               p.slide ? ILI9341_RED : ILI9341_GREEN, p.slide ? "YES" : "OK");
  uiClearPrint(vx, UI_LEFT_Y + 54, vw, 10, ILI9341_BLACK,
               p.flame ? ILI9341_RED : ILI9341_GREEN, p.flame ? "YES" : "OK");
  uiClearPrintf(vx, UI_LEFT_Y + 70, vw, 10, ILI9341_BLACK,
                p.fireCam ? ILI9341_RED : ILI9341_GREEN, "%s (%d)",
                p.fireCam ? "YES" : "OK", p.smokeRaw);
  uiClearPrintf(UI_LEFT_X + 6, UI_LEFT_Y + 100, UI_LEFT_W - 12, 10,
                ILI9341_BLACK, ILI9341_CYAN, "%.2f %.2f %.2f", p.ax, p.ay,
                p.az);

  updateStatusBanner();
  if (!configPortalActive && currentAlert != ALERT_OK) {
    drawFooterLine(alertReason,
                   currentAlert == ALERT_DANGER ? ILI9341_RED : ILI9341_ORANGE);
  }
  releaseTftBus();
}

void updateFloodUI(const FloodData &p) {
  updatePacketCountUI();
  uiClearPrint(126, UI_BAR_Y + 3, 70, 10, ILI9341_DARKCYAN, ILI9341_GREENYELLOW,
               "FLOOD");

  const int vx = UI_RIGHT_X + 60;
  const int vw = UI_RIGHT_W - 66;
  uiClearPrintf(vx, UI_RIGHT_Y + 22, vw, 10, ILI9341_BLACK, ILI9341_CYAN,
                "%d %%", p.rainPct);
  uiClearPrint(vx, UI_RIGHT_Y + 38, vw, 10, ILI9341_BLACK,
               p.flood ? ILI9341_RED : ILI9341_GREEN, p.flood ? "CAO" : "OK");
  uiClearPrint(vx, UI_RIGHT_Y + 54, vw, 10, ILI9341_BLACK,
               p.flood ? ILI9341_RED : ILI9341_GREEN, p.flood ? "YES" : "OK");
  uiClearPrint(vx, UI_RIGHT_Y + 70, vw, 10, ILI9341_BLACK,
               p.heavyRain ? ILI9341_ORANGE : ILI9341_GREEN,
               p.heavyRain ? "YES" : "OK");
  uiClearPrintf(vx, UI_RIGHT_Y + 86, vw, 10, ILI9341_BLACK, ILI9341_YELLOW,
                "%.1f", p.distCm);

  updateStatusBanner();
  if (!configPortalActive && currentAlert != ALERT_OK) {
    drawFooterLine(alertReason,
                   currentAlert == ALERT_DANGER ? ILI9341_RED : ILI9341_ORANGE);
  }
  releaseTftBus();
}

void updateWifiStatusLine() {
  if (!configPortalActive)
    drawNetworkGlobe(wifiConnected);
  if (configPortalActive) {
    drawFooterLine("AP: Satlo-Config | 192.168.4.1", ILI9341_MAGENTA);
  } else if (wifiConnected) {
    String line = String("WiFi ") + WiFi.localIP().toString();
    line += mqttClient.isConnected() ? " | MQTT OK" : " | MQTT...";
    drawFooterLine(line, mqttClient.isConnected() ? ILI9341_GREEN
                                                  : ILI9341_GREENYELLOW);
  } else {
    drawFooterLine("WiFi: chua ket noi | Giu BOOT 5s", ILI9341_DARKGREY);
  }
  releaseTftBus();
}

void pollWifiStatusIcon() {
  if (configPortalActive)
    return;
  if (millis() - lastWifiCheckMs < 2000)
    return;
  lastWifiCheckMs = millis();

  bool nowConnected = (WiFi.status() == WL_CONNECTED);
  if (nowConnected != wifiConnected) {
    wifiConnected = nowConnected;
    updateWifiStatusLine();
  } else if (nowConnected != lastGlobeConnected) {
    drawNetworkGlobe(nowConnected);
  }
}

void showConfigPortalUI() {
  tft.fillScreen(ILI9341_BLACK);
  tft.fillRect(0, 0, 320, 36, ILI9341_PURPLE);
  tft.setTextColor(ILI9341_WHITE);
  tft.setTextSize(2);
  tft.setCursor(10, 10);
  tft.print("WIFI CONFIG MODE");

  tft.setTextSize(1);
  tft.setTextColor(ILI9341_YELLOW);
  tft.setCursor(10, 55);
  tft.print("1) Ket noi WiFi:");
  tft.setTextColor(ILI9341_CYAN);
  tft.setCursor(10, 75);
  tft.printf("   SSID: %s", AP_SSID);
  tft.setCursor(10, 95);
  tft.printf("   PASS: %s", AP_PASS);

  tft.setTextColor(ILI9341_YELLOW);
  tft.setCursor(10, 125);
  tft.print("2) Mo trinh duyet:");
  tft.setTextColor(ILI9341_GREENYELLOW);
  tft.setCursor(10, 145);
  tft.print("   http://192.168.4.1");

  tft.setTextColor(ILI9341_LIGHTGREY);
  tft.setCursor(10, 180);
  tft.print("Nhap SSID + mat khau WiFi roi bam Luu.");
  tft.setCursor(10, 200);
  tft.print("Board se tu khoi dong lai.");
}

// -------------------- WiFi / MQTT --------------------
void loadWifiCredentials() {
  wifiPrefs.begin("wifi", true);
  wifiSsid = wifiPrefs.getString("ssid", "");
  wifiPass = wifiPrefs.getString("pass", "");
  wifiPrefs.end();
}

void saveWifiCredentials(const String &ssid, const String &pass) {
  wifiPrefs.begin("wifi", false);
  wifiPrefs.putString("ssid", ssid);
  wifiPrefs.putString("pass", pass);
  wifiPrefs.end();
  wifiSsid = ssid;
  wifiPass = pass;
}

bool connectSavedWifi() {
  if (wifiSsid.length() == 0) {
    Serial.println(">> Chua co WiFi da luu.");
    return false;
  }

  Serial.printf(">> Dang ket noi WiFi: %s ...\n", wifiSsid.c_str());
  WiFi.mode(WIFI_STA);
  WiFi.begin(wifiSsid.c_str(), wifiPass.c_str());

  unsigned long start = millis();
  while (WiFi.status() != WL_CONNECTED &&
         millis() - start < WIFI_CONNECT_TIMEOUT_MS) {
    delay(250);
    Serial.print(".");
  }
  Serial.println();

  if (WiFi.status() == WL_CONNECTED) {
    wifiConnected = true;
    Serial.printf(">> WiFi OK | IP: %s\n", WiFi.localIP().toString().c_str());
    return true;
  }

  wifiConnected = false;
  Serial.println(">> Ket noi WiFi that bai.");
  WiFi.disconnect(true);
  return false;
}

void mqttPub(const char *device, const String &payload) {
  if (!mqttClient.isConnected())
    return;
  mqttClient.publish(String("tele/") + device + "/status", payload, false, 0);
}

void pubOnline() { mqttPub(CHIP_ID, "online"); }

// Giải mã payload từ topic "Camfire" (hỗ trợ 1/0, true/false, ON/OFF, FIRE/OK, JSON)
bool parseCamfirePayload(const String &raw) {
  String s = raw;
  s.trim();
  s.toLowerCase();
  if (s.length() == 0)
    return false;

  if (s == "1" || s == "true" || s == "on" || s == "yes" || s == "fire" ||
      s == "alert" || s == "danger" || s == "chay")
    return true;
  if (s == "0" || s == "false" || s == "off" || s == "no" || s == "ok" ||
      s == "safe" || s == "normal" || s == "none")
    return false;

  // Hỗ trợ JSON kiểu {"value":1}, {"fire":true}, {"status":"FIRE"}...
  if (s.indexOf(":1") >= 0 || s.indexOf(": 1") >= 0 ||
      s.indexOf(":true") >= 0 || s.indexOf(": true") >= 0 ||
      s.indexOf("\"1\"") >= 0 || s.indexOf("\"on\"") >= 0 ||
      s.indexOf("\"fire\"") >= 0 || s.indexOf("\"alert\"") >= 0 ||
      s.indexOf("\"danger\"") >= 0 || s.indexOf("\"yes\"") >= 0)
    return true;
  if (s.indexOf(":0") >= 0 || s.indexOf(": 0") >= 0 ||
      s.indexOf(":false") >= 0 || s.indexOf(": false") >= 0 ||
      s.indexOf("\"0\"") >= 0 || s.indexOf("\"off\"") >= 0 ||
      s.indexOf("\"ok\"") >= 0 || s.indexOf("\"normal\"") >= 0 ||
      s.indexOf("\"safe\"") >= 0)
    return false;

  return s.toInt() > 0;
}

void onCamfireMessage(const char *payload, const size_t size) {
  String msg;
  msg.reserve(size + 1);
  for (size_t i = 0; i < size; i++) {
    msg += payload[i];
  }
  bool alert = parseCamfirePayload(msg);
  hasCamfireMsg = true;
  camfireAlert = alert;
  Serial.printf(">> MQTT [%s] '%s' -> %s\n", TOPIC_CAMFIRE, msg.c_str(),
                alert ? "PHAT HIEN LUA!" : "AN TOAN");

  if (!configPortalActive) {
    updateCamfireUI();
    refreshAlertState();
    prepareLoRaBus();
    LoRa.receive();
  }
}

void reconnectMQTT() {
  if (mqttClient.isConnected())
    return;
  if (WiFi.status() != WL_CONNECTED)
    return;

  Serial.print(">> MQTT WSS ... ");
  String clientId = "SatloGW-" + String((uint32_t)ESP.getEfuseMac(), HEX);
  mqttClient.setWill(String("tele/") + CHIP_ID + "/status", "offline", true, 1);
  if (!mqttClient.connect(clientId, "", "")) {
    Serial.println("fail");
    return;
  }
  Serial.println("OK");
  pubOnline();
  mqttClient.subscribe(TOPIC_CAMFIRE,
                       [](const char *payload, const size_t size) {
                         onCamfireMessage(payload, size);
                       });
  Serial.printf(">> MQTT subscribed: %s\n", TOPIC_CAMFIRE);
  wsClient.loop();
  delay(20);
}

void beginMqttWss() {
  wsClient.beginSSL(MQTT_HOST, MQTT_PORT, MQTT_PATH);
  wsClient.setExtraHeaders("Sec-WebSocket-Protocol: mqtt");
  mqttClient.begin(wsClient);
  Serial.printf(">> MQTT WSS target %s:%d%s\n", MQTT_HOST, MQTT_PORT,
                MQTT_PATH);
}

void handleMqttLoop() {
  if (configPortalActive)
    return;
  if (WiFi.status() != WL_CONNECTED) {
    wifiConnected = false;
    return;
  }
  wifiConnected = true;

  wsClient.loop();
  mqttClient.update();
  if (!mqttClient.isConnected() &&
      millis() - lastMqttReconnectMs >= MQTT_RECONNECT_MS) {
    lastMqttReconnectMs = millis();
    reconnectMQTT();
  }
}

void publishMqttAll() {
  if (!mqttClient.isConnected())
    return;

  String label;
  uint16_t c, bg;
  systemStatusLabel(label, c, bg);
  (void)c;
  (void)bg;

  mqttPub(DEV_STATUS, String("{\"value\":\"") + label + "\"}");

  if (hasSlide) {
    mqttPub(DEV_SLIDE,
            String("{\"value\":") + (lastSlide.slide ? "1" : "0") + "}");
    mqttPub(DEV_FIRE,
            String("{\"value\":") + (lastSlide.fireCam ? "1" : "0") + "}");
    mqttPub(DEV_FLAME,
            String("{\"value\":") + (lastSlide.flame ? "1" : "0") + "}");
    mqttPub(DEV_TILT, "{\"value\":" + String(lastSlide.tiltDeg, 1) + "}");
  }
  if (hasFlood) {
    mqttPub(DEV_FLOOD,
            String("{\"value\":") + (lastFlood.flood ? "1" : "0") + "}");
    mqttPub(DEV_RAIN, "{\"value\":" + String(lastFlood.rainPct) + "}");
    mqttPub(DEV_DIST, "{\"value\":" + String(lastFlood.distCm, 1) + "}");
  }

  String vitals = "{";
  vitals += "\"status\":\"" + label + "\",";
  vitals += "\"packets\":" + String(packetCount) + ",";
  vitals += "\"slide_online\":" + String(slideNodeOnline() ? 1 : 0) + ",";
  vitals += "\"flood_online\":" + String(floodNodeOnline() ? 1 : 0) + ",";
  if (hasSlide) {
    vitals += "\"tilt\":" + String(lastSlide.tiltDeg, 1) + ",";
    vitals += "\"slide\":" + String(lastSlide.slide ? 1 : 0) + ",";
    vitals += "\"flame\":" + String(lastSlide.flame ? 1 : 0) + ",";
    vitals += "\"fire\":" + String(lastSlide.fireCam ? 1 : 0) + ",";
    vitals += "\"smoke\":" + String(lastSlide.smokeRaw) + ",";
    vitals += "\"fire_lv\":" + String(lastSlide.fireLv) + ",";
    vitals += "\"fire_conf\":" + String(lastSlide.conf) + ",";
    vitals += "\"ax\":" + String(lastSlide.ax, 2) + ",";
    vitals += "\"ay\":" + String(lastSlide.ay, 2) + ",";
    vitals += "\"az\":" + String(lastSlide.az, 2) + ",";
  }
  if (hasFlood) {
    vitals += "\"rain\":" + String(lastFlood.rainPct) + ",";
    vitals += "\"dist\":" + String(lastFlood.distCm, 1) + ",";
    vitals += "\"flood\":" + String(lastFlood.flood ? 1 : 0) + ",";
    vitals += "\"heavy\":" + String(lastFlood.heavyRain ? 1 : 0) + ",";
  }
  if (vitals.endsWith(","))
    vitals.remove(vitals.length() - 1);
  vitals += "}";
  mqttPub(DEV_VITALS, vitals);
  Serial.println(">> MQTT tele/satlo_*/status da gui");
}

// -------------------- Config portal --------------------
String htmlEscape(const String &s) {
  String out;
  out.reserve(s.length());
  for (size_t i = 0; i < s.length(); i++) {
    char c = s[i];
    if (c == '&')
      out += "&amp;";
    else if (c == '<')
      out += "&lt;";
    else if (c == '>')
      out += "&gt;";
    else if (c == '"')
      out += "&quot;";
    else
      out += c;
  }
  return out;
}

String buildWifiScanOptions() {
  String html;
  int n = WiFi.scanNetworks(false, true);
  if (n <= 0) {
    html += "<option value=\"\">(Khong tim thay mang)</option>";
    return html;
  }
  for (int i = 0; i < n; i++) {
    String ssid = WiFi.SSID(i);
    if (ssid.length() == 0)
      continue;
    html += "<option value=\"" + htmlEscape(ssid) + "\">";
    html += htmlEscape(ssid) + " (" + String(WiFi.RSSI(i)) + " dBm)";
    html += WiFi.encryptionType(i) == WIFI_AUTH_OPEN ? " [OPEN]" : "";
    html += "</option>";
  }
  WiFi.scanDelete();
  return html;
}

String buildConfigPage() {
  String page;
  page.reserve(4200);
  page +=
      F("<!DOCTYPE html><html><head><meta charset='utf-8'>"
        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
        "<title>Satlo WiFi Config</title><style>"
        "body{font-family:Segoe "
        "UI,Arial,sans-serif;background:#0f172a;color:#e2e8f0;"
        "margin:0;padding:24px}"
        ".card{max-width:420px;margin:0 "
        "auto;background:#1e293b;border-radius:14px;padding:22px}"
        "h1{font-size:1.35rem;margin:0 0 6px;color:#38bdf8}"
        "p{margin:0 0 18px;color:#94a3b8;font-size:.95rem}"
        "label{display:block;margin:12px 0 6px;font-size:.9rem;color:#cbd5e1}"
        "input,select{width:100%;box-sizing:border-box;padding:12px;border-"
        "radius:10px;"
        "border:1px solid "
        "#334155;background:#0f172a;color:#f8fafc;font-size:1rem}"
        "button{width:100%;margin-top:18px;padding:13px;border:0;border-radius:"
        "10px;"
        "background:#0284c7;color:white;font-weight:700;font-size:1rem}"
        ".hint{font-size:.8rem;color:#64748b;margin-top:14px;line-height:1.4}"
        "</style></head><body><div class='card'>"
        "<h1>Cau hinh WiFi</h1>"
        "<p>Gateway Satlo — nhap mang WiFi. MQTT WSS co san trong firmware.</p>"
        "<form method='POST' action='/save'>"
        "<label>Chon mang quet duoc</label>"
        "<select name='ssid_select' "
        "onchange=\"document.getElementById('ssid').value=this.value\">"
        "<option value=''>-- Chon SSID --</option>");
  page += buildWifiScanOptions();
  page +=
      F("</select>"
        "<label>Hoac nhap SSID</label>"
        "<input id='ssid' name='ssid' placeholder='Ten WiFi' required value='");
  page += htmlEscape(wifiSsid);
  page +=
      F("'>"
        "<label>Mat khau WiFi</label>"
        "<input name='pass' type='password' placeholder='Mat khau' value='");
  page += htmlEscape(wifiPass);
  page +=
      F("'>"
        "<button type='submit'>Luu &amp; Ket noi</button>"
        "</form>"
        "<hr style='border:0;border-top:1px solid #334155;margin:26px 0 18px'>"
        "<h1>Nguong canh bao</h1>"
        "<p>Ap dung ngay, luu vao flash (khong khoi dong lai).</p>"
        "<form method='POST' action='/thresholds'>"
        "<label>Goc nghieng CANH BAO (do)</label>"
        "<input name='tilt' type='number' step='0.5' min='1' max='90' value='");
  page += String(thr.tiltWarnDeg, 1);
  page += F("'><label>Khoi MQ-2 CANH BAO (ADC 100-4095)</label>"
            "<input name='smk_w' type='number' step='10' min='100' max='4095' "
            "value='");
  page += String(thr.smokeWarnRaw);
  page += F("'><label>Khoi MQ-2 NGUY HIEM (ADC 100-4095)</label>"
            "<input name='smk_d' type='number' step='10' min='100' max='4095' "
            "value='");
  page += String(thr.smokeDangerRaw);
  page +=
      F("'><label>Mua to khi &gt;= (%)</label>"
        "<input name='rain' type='number' step='1' min='1' max='100' value='");
  page += String(thr.rainHeavyPct);
  page += F(
      "'><label>Lu: khoang cach nuoc &lt;= (cm)</label>"
      "<input name='dist' type='number' step='0.5' min='2' max='400' value='");
  page += String(thr.distFloodCm, 1);
  page += F("'><label>Noi them khi mua to (cm)</label>"
            "<input name='margin' type='number' step='0.5' min='0' max='100' "
            "value='");
  page += String(thr.distHeavyMargin, 1);
  page += F("'><label>Timeout mat ket noi node (giay)</label>"
            "<input name='timeout' type='number' step='1' min='10' max='600' "
            "value='");
  page += String(thr.nodeTimeoutSec);
  page += F("'><button type='submit'>Luu nguong</button>"
            "<button type='button' style='background:#475569' "
            "onclick=\"if(confirm('Khoi phuc mac "
            "dinh?'))location='/thresholds_reset'\">"
            "Mac dinh</button>"
            "</form>"
            "<p class='hint'>Giu BOOT 5 giay de mo lai trang nay.</p>"
            "</div></body></html>");
  return page;
}

void loadThresholds() {
  thrPrefs.begin("thresh", true);
  thr.tiltWarnDeg = thrPrefs.getFloat("tilt", DEF_TILT_WARN_DEG);
  thr.smokeWarnRaw = thrPrefs.getInt("smkW", DEF_SMOKE_WARN_RAW);
  thr.smokeDangerRaw = thrPrefs.getInt("smkD", DEF_SMOKE_DANGER_RAW);
  thr.rainHeavyPct = thrPrefs.getInt("rain", DEF_RAIN_HEAVY_PCT);
  thr.distFloodCm = thrPrefs.getFloat("dist", DEF_DIST_FLOOD_CM);
  thr.distHeavyMargin = thrPrefs.getFloat("margin", DEF_DIST_MARGIN_CM);
  thr.nodeTimeoutSec = thrPrefs.getInt("timeout", DEF_NODE_TIMEOUT_SEC);
  thrPrefs.end();
}

void saveThresholds() {
  thrPrefs.begin("thresh", false);
  thrPrefs.putFloat("tilt", thr.tiltWarnDeg);
  thrPrefs.putInt("smkW", thr.smokeWarnRaw);
  thrPrefs.putInt("smkD", thr.smokeDangerRaw);
  thrPrefs.putInt("rain", thr.rainHeavyPct);
  thrPrefs.putFloat("dist", thr.distFloodCm);
  thrPrefs.putFloat("margin", thr.distHeavyMargin);
  thrPrefs.putInt("timeout", thr.nodeTimeoutSec);
  thrPrefs.end();
  Serial.printf(">> Nguong: tilt=%.1f smk=%d/%d rain=%d dist=%.1f margin=%.1f "
                "timeout=%ds\n",
                thr.tiltWarnDeg, thr.smokeWarnRaw, thr.smokeDangerRaw,
                thr.rainHeavyPct, thr.distFloodCm, thr.distHeavyMargin,
                thr.nodeTimeoutSec);
}

void sendThresholdSavedPage() {
  server.send(
      200, "text/html",
      F("<!DOCTYPE html><html><head><meta charset='utf-8'>"
        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
        "<meta http-equiv='refresh' content='2;url=/'></head>"
        "<body style='font-family:Segoe "
        "UI,Arial,sans-serif;background:#0f172a;color:#e2e8f0;"
        "text-align:center;padding:40px'>"
        "<h1 style='color:#4ade80'>Da luu nguong!</h1></body></html>"));
}

void handleThresholds() {
  thr.tiltWarnDeg = constrain(server.arg("tilt").toFloat(), 1.0f, 90.0f);
  thr.smokeWarnRaw = constrain(server.arg("smk_w").toInt(), 100, 4095);
  thr.smokeDangerRaw = constrain(server.arg("smk_d").toInt(), 100, 4095);
  if (thr.smokeDangerRaw < thr.smokeWarnRaw)
    thr.smokeDangerRaw = thr.smokeWarnRaw;
  thr.rainHeavyPct = constrain(server.arg("rain").toInt(), 1, 100);
  thr.distFloodCm = constrain(server.arg("dist").toFloat(), 2.0f, 400.0f);
  thr.distHeavyMargin = constrain(server.arg("margin").toFloat(), 0.0f, 100.0f);
  thr.nodeTimeoutSec = constrain(server.arg("timeout").toInt(), 10, 600);
  saveThresholds();
  sendThresholdSavedPage();
}

void handleThresholdsReset() {
  thr = {DEF_TILT_WARN_DEG,  DEF_SMOKE_WARN_RAW, DEF_SMOKE_DANGER_RAW,
         DEF_RAIN_HEAVY_PCT, DEF_DIST_FLOOD_CM,  DEF_DIST_MARGIN_CM,
         DEF_NODE_TIMEOUT_SEC};
  saveThresholds();
  sendThresholdSavedPage();
}

void handleRoot() {
  WiFi.mode(WIFI_AP_STA);
  server.send(200, "text/html", buildConfigPage());
}

void handleSave() {
  String ssid = server.arg("ssid");
  String pass = server.arg("pass");
  ssid.trim();
  pass.trim();

  if (ssid.length() == 0) {
    server.send(400, "text/html",
                F("<html><body "
                  "style='font-family:sans-serif;background:#0f172a;color:#fff;"
                  "padding:24px'>"
                  "<h2>SSID trong!</h2><a href='/' style='color:#38bdf8'>Quay "
                  "lai</a></body></html>"));
    return;
  }

  saveWifiCredentials(ssid, pass);
  server.send(
      200, "text/html",
      F("<!DOCTYPE html><html><head><meta charset='utf-8'>"
        "<meta name='viewport' content='width=device-width,initial-scale=1'>"
        "<title>Da luu</title></head>"
        "<body style='font-family:Segoe "
        "UI,Arial,sans-serif;background:#0f172a;color:#e2e8f0;"
        "display:flex;align-items:center;justify-content:center;min-height:"
        "100vh;margin:0'>"
        "<div "
        "style='background:#1e293b;padding:28px;border-radius:14px;max-width:"
        "380px;text-align:center'>"
        "<h1 style='color:#4ade80;margin-top:0'>Da luu!</h1>"
        "<p>Board se khoi dong lai va thu ket noi WiFi.</p>"
        "</div></body></html>"));
  delay(1500);
  ESP.restart();
}

void handleNotFound() {
  server.sendHeader("Location", String("http://192.168.4.1/"), true);
  server.send(302, "text/plain", "");
}

void startConfigPortal() {
  if (configPortalActive)
    return;

  Serial.println("\n========== MO WIFI CONFIG PORTAL ==========");
  silenceAlerts();
  showConfigPortalUI();

  WiFi.disconnect(true);
  delay(100);
  WiFi.mode(WIFI_AP_STA);
  bool ok = WiFi.softAP(AP_SSID, AP_PASS);
  delay(200);
  IPAddress apIP = WiFi.softAPIP();
  Serial.printf(">> SoftAP %s | IP: %s\n", ok ? "OK" : "FAIL",
                apIP.toString().c_str());

  dnsServer.start(53, "*", apIP);
  server.on("/", HTTP_GET, handleRoot);
  server.on("/save", HTTP_POST, handleSave);
  server.on("/thresholds", HTTP_POST, handleThresholds);
  server.on("/thresholds_reset", HTTP_GET, handleThresholdsReset);
  server.on("/generate_204", HTTP_GET, handleRoot);
  server.on("/hotspot-detect.html", HTTP_GET, handleRoot);
  server.onNotFound(handleNotFound);
  server.begin();

  configPortalActive = true;
  wifiConnected = false;
  updateWifiStatusLine();
}

void handleConfigPortal() {
  if (!configPortalActive)
    return;
  dnsServer.processNextRequest();
  server.handleClient();
}

void checkBootButton() {
  bool pressed = (digitalRead(PIN_BOOT) == LOW);
  if (pressed) {
    if (!bootWasPressed) {
      bootWasPressed = true;
      bootPressStart = millis();
      bootTriggered = false;
    } else if (!bootTriggered && (millis() - bootPressStart >= BOOT_HOLD_MS)) {
      bootTriggered = true;
      startConfigPortal();
    }
  } else {
    bootWasPressed = false;
    bootTriggered = false;
  }
}

void setup() {
  Serial.begin(115200);
  delay(500);
  Serial.println("\n================================================");
  Serial.println("  ESP32 GATEWAY - SAT LO / LU LUT / CHAY RUNG");
  Serial.println("  LoRa + TFT ILI9341 + MQTT + LED/Coi");
  Serial.println("  Giu BOOT 5s -> WiFi Config");
  Serial.println("================================================");

  pinMode(PIN_BOOT, INPUT_PULLUP);
  pinMode(PIN_ALERT_LED, OUTPUT);
  pinMode(PIN_BUZZER, OUTPUT);
  silenceAlerts();

  setAlertOutputs(true);
  delay(120);
  setAlertOutputs(false);
  hasValidSensorLink = false;
  currentAlert = ALERT_OK;

  // VSPI chung: TFT + LoRa Ra-01 (MISO bắt buộc cho SX1278)
  // begin 1 lần duy nhất — không gọi SPI.begin lại trong setupLoRa
  SPI.begin(LORA_SCK, LORA_MISO, LORA_MOSI, -1);
  pinMode(TFT_CS, OUTPUT);
  digitalWrite(TFT_CS, HIGH);
  pinMode(LORA_SS, OUTPUT);
  digitalWrite(LORA_SS, HIGH);

  if (TFT_RST > 0) {
    pinMode(TFT_RST, OUTPUT);
    digitalWrite(TFT_RST, HIGH);
    delay(20);
    digitalWrite(TFT_RST, LOW);
    delay(50);
    digitalWrite(TFT_RST, HIGH);
    delay(50);
  }

  tft.begin(20000000);
  tft.setRotation(3);
  drawBaseUI();
  releaseTftBus();

  if (!setupLoRaRa01()) {
    drawFooterLine("LoRa Ra-01 loi! Kiem tra SPI", ILI9341_RED);
  }

  loadWifiCredentials();
  loadThresholds();
  Serial.printf(">> Nguong: tilt=%.1f smk=%d/%d rain=%d dist=%.1f margin=%.1f "
                "timeout=%ds\n",
                thr.tiltWarnDeg, thr.smokeWarnRaw, thr.smokeDangerRaw,
                thr.rainHeavyPct, thr.distFloodCm, thr.distHeavyMargin,
                thr.nodeTimeoutSec);
  beginMqttWss();
  if (connectSavedWifi())
    reconnectMQTT();
  updateWifiStatusLine();

  Serial.println("San sang nhan SL# / FL# tu cac node (Ra-01 SPI).");
  Serial.printf("MQTT tele/satlo_*/status | LED=GPIO25 | Coi=GPIO13\n");
  Serial.println("LoRa: NSS=5 RST=14 DIO0=26 | SCK=18 MISO=19 MOSI=23");
}

void loop() {
  checkBootButton();
  handleConfigPortal();
  pollWifiStatusIcon();
  handleAlertOutputs();
  handleMqttLoop();
  pollNodeTimeouts();

  String receivedData = pollLoRaPacket();
  if (receivedData.length() == 0)
    return;

  packetCount++;
  lastPacketTime = millis();
  Serial.println("------------------------------------------");
  Serial.printf("[Goi #%lu] %s\n", packetCount, receivedData.c_str());

  // Luôn cập nhật GOI trên LCD — kể cả khi parse sai format
  updatePacketCountUI();

  if (configPortalActive) {
    silenceAlerts();
    return;
  }

  SlideFireData slide = parseSlidePacket(receivedData);
  if (slide.valid) {
    applySlideThresholds(slide);
    lastSlide = slide;
    hasSlide = true;
    lastSlideMs = millis();
    updateSlideUI(slide);
    refreshAlertState();
    publishMqttAll();
    prepareLoRaBus();
    LoRa.receive();
    return;
  }

  FloodData flood = parseFloodPacket(receivedData);
  if (flood.valid) {
    applyFloodThresholds(flood);
    lastFlood = flood;
    hasFlood = true;
    lastFloodMs = millis();
    updateFloodUI(flood);
    refreshAlertState();
    publishMqttAll();
    prepareLoRaBus();
    LoRa.receive();
    return;
  }

  uiClearPrint(126, UI_BAR_Y + 3, 70, 10, ILI9341_DARKCYAN, ILI9341_YELLOW,
               "RAW");
  drawFooterLine(receivedData, ILI9341_YELLOW);
  prepareLoRaBus();
  LoRa.receive();
}
