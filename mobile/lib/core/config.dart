import 'package:shared_preferences/shared_preferences.dart';

class AppConfig {
  static const String defaultApiBase = String.fromEnvironment(
    'API_BASE',
    defaultValue: 'https://duynguyen.io.vn',
  );

  static const String defaultMqttHost = 'mqtt.duynguyen.io.vn';
  static const int defaultMqttPort = 443;
  static const String defaultMqttPath = '/mqtt';
  static const String defaultMqttWss = 'wss://mqtt.duynguyen.io.vn/mqtt';

  static const String defaultMqttUser = String.fromEnvironment(
    'MQTT_USER',
    defaultValue: '',
  );
  static const String defaultMqttPass = String.fromEnvironment(
    'MQTT_PASS',
    defaultValue: '',
  );

  /// Khớp #define CHIP_ID "satlo" trong Gateway.ino
  static const String defaultChipId = String.fromEnvironment(
    'CHIP_ID',
    defaultValue: 'satlo',
  );

  /// Khớp #define TOPIC_CAMFIRE "Camfire" trong Gateway.ino
  static const String topicCamfire = 'Camfire';

  /// Ngưỡng khớp Gateway.ino
  static const int staleTimeoutSec = 15;
  static const double tiltWarnDeg = 12.0;
  static const double distWarnCm = 30.0;
  static const double distDangerCm = 15.0;

  static const _kApiBase = 'combo_api_base';
  static const _kChipId = 'combo_chip_id';
  static const _kMqttWss = 'combo_mqtt_wss';
  static const _kMqttUser = 'combo_mqtt_user';
  static const _kMqttPass = 'combo_mqtt_pass';

  static String _apiBase = defaultApiBase;
  static String _chipId = defaultChipId;
  static String _mqttWss = defaultMqttWss;
  static String _mqttUser = defaultMqttUser;
  static String _mqttPass = defaultMqttPass;

  static String get apiBase => _apiBase;
  static String get chipId => _chipId;
  static String get mqttWss => _mqttWss;
  static String get mqttUser => _mqttUser;
  static String get mqttPass => _mqttPass;

  static int get mqttPort {
    final uri = Uri.tryParse(_mqttWss);
    if (uri != null && uri.hasPort) return uri.port;
    if (uri != null && uri.scheme == 'wss') return 443;
    if (uri != null && uri.scheme == 'ws') return 80;
    return defaultMqttPort;
  }

  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final savedApi = p.getString(_kApiBase)?.trim();
    if (savedApi != null && savedApi.isNotEmpty) {
      _apiBase = _cleanUrl(savedApi);
    }
    final savedChip = p.getString(_kChipId)?.trim();
    if (savedChip != null && savedChip.isNotEmpty) {
      _chipId = savedChip;
    }
    final savedWss = p.getString(_kMqttWss)?.trim();
    if (savedWss != null && savedWss.isNotEmpty) {
      _mqttWss = savedWss;
    }
    _mqttUser = p.getString(_kMqttUser) ?? defaultMqttUser;
    _mqttPass = p.getString(_kMqttPass) ?? defaultMqttPass;
  }

  static Future<void> setApiBase(String url) async {
    final cleaned = _cleanUrl(url);
    if (cleaned.isEmpty) {
      throw ArgumentError('API URL không được để trống');
    }
    _apiBase = cleaned;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kApiBase, cleaned);
  }

  static Future<void> setChipId(String id) async {
    final cleaned = id.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError('Mã thiết bị không được để trống');
    }
    _chipId = cleaned;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kChipId, cleaned);
  }

  static Future<void> setMqttConfig({
    required String wssUrl,
    String username = '',
    String password = '',
  }) async {
    final cleaned = wssUrl.trim();
    if (cleaned.isEmpty) {
      throw ArgumentError('Địa chỉ máy chủ không được để trống');
    }
    _mqttWss = cleaned;
    _mqttUser = username.trim();
    _mqttPass = password;
    final p = await SharedPreferences.getInstance();
    await p.setString(_kMqttWss, cleaned);
    await p.setString(_kMqttUser, _mqttUser);
    await p.setString(_kMqttPass, _mqttPass);
  }

  static String _cleanUrl(String raw) {
    var s = raw.trim();
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1);
    }
    return s;
  }

  // Topics khớp Gateway.ino: tele/{CHIP_ID}/status & tele/{CHIP_ID}_*/status
  static String teleOnline([String? id]) => 'tele/${id ?? _chipId}/status';
  static String teleStatus([String? id]) =>
      'tele/${id ?? _chipId}_status/status';
  static String teleSlide([String? id]) =>
      'tele/${id ?? _chipId}_slide/status';
  static String teleFire([String? id]) => 'tele/${id ?? _chipId}_fire/status';
  static String teleFlame([String? id]) =>
      'tele/${id ?? _chipId}_flame/status';
  static String teleTilt([String? id]) => 'tele/${id ?? _chipId}_tilt/status';
  static String teleFlood([String? id]) =>
      'tele/${id ?? _chipId}_flood/status';
  static String teleRain([String? id]) => 'tele/${id ?? _chipId}_rain/status';
  static String teleDist([String? id]) => 'tele/${id ?? _chipId}_dist/status';
  static String teleVitals([String? id]) =>
      'tele/${id ?? _chipId}_vitals/status';

  static List<String> allTopics([String? id]) => [
        teleOnline(id),
        teleVitals(id),
        teleStatus(id),
        teleSlide(id),
        teleFire(id),
        teleFlame(id),
        teleTilt(id),
        teleFlood(id),
        teleRain(id),
        teleDist(id),
        topicCamfire,
      ];
}
