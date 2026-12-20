import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../core/alerts/combo_alert.dart';
import '../core/config.dart';
import '../models/gateway_state.dart';

class MqttService extends ChangeNotifier {
  MqttServerClient? _client;
  GatewayState _state = GatewayState(chipId: AppConfig.chipId);
  String? _error;
  bool _connecting = false;
  Timer? _watchdog;
  ComboAlertLevel? _lastLoggedLevel;
  bool? _lastCamfireState;

  GatewayState get state => _state;
  String? get error => _error;
  bool get connecting => _connecting;
  String get chipId => AppConfig.chipId;
  bool get isConnected =>
      _client?.connectionStatus?.state == MqttConnectionState.connected;

  Future<void> connect() async {
    if (_connecting || isConnected) return;
    _connecting = true;
    _error = null;
    _state = _state.copyWith(chipId: AppConfig.chipId);
    notifyListeners();

    final clientId =
        'cb${DateTime.now().millisecondsSinceEpoch % 100000000}'
        '${Random().nextInt(900) + 100}';

    // wss URL + secure=false (TLS xử lý trong WebSocket) — khớp Gateway.ino
    final client = MqttServerClient.withPort(
      AppConfig.mqttWss,
      clientId,
      AppConfig.mqttPort,
    );
    client.useWebSocket = true;
    client.secure = false;
    client.websocketProtocols = MqttClientConstants.protocolsSingleDefault;
    client.setProtocolV311();
    client.logging(on: kDebugMode);
    client.keepAlivePeriod = 30;
    client.connectTimeoutPeriod = 15000;
    client.autoReconnect = true;
    client.resubscribeOnAutoReconnect = true;
    client.onConnected = _onConnected;
    client.onDisconnected = _onDisconnected;
    client.onAutoReconnect = () {
      _connecting = true;
      notifyListeners();
    };
    client.onAutoReconnected = () {
      _onConnected();
      _subscribeAll();
    };

    final connMsg = MqttConnectMessage()
        .withClientIdentifier(clientId)
        .startClean()
        .withWillTopic('tele/comboapp/status')
        .withWillMessage('offline')
        .withWillQos(MqttQos.atMostOnce);
    client.connectionMessage = connMsg;

    _client = client;

    try {
      final user = AppConfig.mqttUser.trim();
      final pass = AppConfig.mqttPass;
      if (user.isNotEmpty) {
        await client
            .connect(user, pass)
            .timeout(const Duration(seconds: 15));
      } else {
        await client.connect().timeout(const Duration(seconds: 15));
      }
      if (client.connectionStatus?.state != MqttConnectionState.connected) {
        throw Exception(
          client.connectionStatus?.returnCode.toString() ?? 'CONNACK missing',
        );
      }
      _subscribeAll();
      client.updates?.listen(_onMessages);
      _startWatchdog();
      _error = null;
      _state = _state.copyWith(mqttConnected: true, chipId: AppConfig.chipId);
    } catch (e) {
      _error = 'Không kết nối được thiết bị. Kiểm tra mạng rồi thử lại.';
      if (kDebugMode) debugPrint('MQTT connect failed: $e');
      try {
        client.disconnect();
      } catch (_) {}
      _client = null;
      _state = _state.copyWith(mqttConnected: false);
    } finally {
      _connecting = false;
      notifyListeners();
    }
  }

  Future<void> reconnect() async {
    await disconnect();
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await connect();
  }

  Future<void> disconnect() async {
    _watchdog?.cancel();
    _watchdog = null;
    try {
      _client?.disconnect();
    } catch (_) {}
    _client = null;
    _state = GatewayState(chipId: AppConfig.chipId, mqttConnected: false);
    notifyListeners();
  }

  /// Kích hoạt hoặc tắt còi + LED trên Gateway qua topic "Camfire" trong Gateway.ino.
  /// Gateway.ino parse "1" -> bật còi (GPIO13) + LED (GPIO25) + màn hình CAMFIRE!
  /// Gateway.ino parse "0" -> tắt trạng thái Camfire.
  bool publishCamfire(bool fireOn, {String? reason}) {
    final c = _client;
    final payload = fireOn ? '1' : '0';
    final now = DateTime.now();

    _state = _state.copyWith(
      camfireAlert: fireOn,
      lastCamfireAt: fireOn ? now : _state.lastCamfireAt,
    );
    _recordAndNotifyIfNeeded(customReason: reason);
    notifyListeners();

    if (c == null || !isConnected) return false;
    final builder = MqttClientPayloadBuilder()..addString(payload);
    c.publishMessage(
      AppConfig.topicCamfire,
      MqttQos.atLeastOnce,
      builder.payload!,
    );
    return true;
  }

  bool publish(String topic, String payload, {bool retain = false}) {
    final c = _client;
    if (c == null || !isConnected) return false;
    final builder = MqttClientPayloadBuilder()..addUTF8String(payload);
    c.publishMessage(
      topic,
      MqttQos.atMostOnce,
      builder.payload!,
      retain: retain,
    );
    return true;
  }

  void _startWatchdog() {
    _watchdog?.cancel();
    _watchdog = Timer.periodic(const Duration(seconds: 2), (_) {
      _recordAndNotifyIfNeeded();
      notifyListeners();
    });
  }

  void _onConnected() {
    _connecting = false;
    _error = null;
    _state = _state.copyWith(mqttConnected: true);
    notifyListeners();
  }

  void _onDisconnected() {
    _state = _state.copyWith(mqttConnected: false);
    notifyListeners();
  }

  void _subscribeAll() {
    final c = _client;
    if (c == null) return;
    for (final topic in AppConfig.allTopics(AppConfig.chipId)) {
      c.subscribe(topic, MqttQos.atMostOnce);
    }
  }

  void _onMessages(List<MqttReceivedMessage<MqttMessage>> events) {
    for (final ev in events) {
      final msg = ev.payload as MqttPublishMessage;
      final payload =
          MqttPublishPayload.bytesToStringAsString(msg.payload.message);
      _applyMessage(ev.topic, payload);
    }
    _recordAndNotifyIfNeeded();
    notifyListeners();
  }

  void _applyMessage(String topic, String payload) {
    final chip = AppConfig.chipId;
    final now = DateTime.now();

    if (topic == AppConfig.topicCamfire) {
      final active = _parseCamfirePayload(payload);
      if (active != null) {
        _state = _state.copyWith(
          camfireAlert: active,
          lastCamfireAt: active ? now : _state.lastCamfireAt,
        );
      }
      return;
    }

    if (topic == AppConfig.teleOnline(chip)) {
      final online = payload.trim().toLowerCase() == 'online';
      _state = _state.copyWith(deviceOnline: online, mqttConnected: true);
      return;
    }

    Map<String, dynamic>? json;
    try {
      if (payload.trim().startsWith('{')) {
        json = jsonDecode(payload) as Map<String, dynamic>;
      }
    } catch (_) {}

    if (json == null) return;

    if (topic == AppConfig.teleVitals(chip)) {
      _state = _state.copyWith(
        mqttConnected: true,
        deviceOnline: true,
        hasData: true,
        lastPacketAt: now,
        statusLabel: json['status']?.toString() ?? _state.statusLabel,
        packets: (json['packets'] as num?)?.toInt() ?? _state.packets,
        slideOnline: _asBool(json['slide_online'], _state.slideOnline),
        floodOnline: _asBool(json['flood_online'], _state.floodOnline),
        tiltDeg: (json['tilt'] as num?)?.toDouble() ?? _state.tiltDeg,
        slide: _asBool(json['slide'], _state.slide),
        flame: _asBool(json['flame'], _state.flame),
        fire: _asBool(json['fire'], _state.fire),
        smokeRaw: (json['smoke'] as num?)?.toInt() ?? _state.smokeRaw,
        fireLv: (json['fire_lv'] as num?)?.toInt() ?? _state.fireLv,
        fireConf: (json['fire_conf'] as num?)?.toInt() ?? _state.fireConf,
        ax: (json['ax'] as num?)?.toDouble() ?? _state.ax,
        ay: (json['ay'] as num?)?.toDouble() ?? _state.ay,
        az: (json['az'] as num?)?.toDouble() ?? _state.az,
        rainPct: (json['rain'] as num?)?.toInt() ?? _state.rainPct,
        distCm: (json['dist'] as num?)?.toDouble() ?? _state.distCm,
        flood: _asBool(json['flood'], _state.flood),
        heavyRain: _asBool(json['heavy'], _state.heavyRain),
      );
      return;
    }

    if (topic == AppConfig.teleStatus(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        statusLabel: json['value']?.toString() ?? _state.statusLabel,
      );
    } else if (topic == AppConfig.teleSlide(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        slide: _asBool(json['value'], _state.slide),
      );
    } else if (topic == AppConfig.teleFire(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        fire: _asBool(json['value'], _state.fire),
      );
    } else if (topic == AppConfig.teleFlame(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        flame: _asBool(json['value'], _state.flame),
      );
    } else if (topic == AppConfig.teleTilt(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        tiltDeg: (json['value'] as num?)?.toDouble() ?? _state.tiltDeg,
      );
    } else if (topic == AppConfig.teleFlood(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        flood: _asBool(json['value'], _state.flood),
      );
    } else if (topic == AppConfig.teleRain(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        rainPct: (json['value'] as num?)?.toInt() ?? _state.rainPct,
      );
    } else if (topic == AppConfig.teleDist(chip)) {
      _state = _state.copyWith(
        hasData: true,
        deviceOnline: true,
        lastPacketAt: now,
        distCm: (json['value'] as num?)?.toDouble() ?? _state.distCm,
      );
    }
  }

  /// Khớp parseCamfirePayload() trong Gateway.ino
  static bool? _parseCamfirePayload(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return null;
    if (s == '1' ||
        s == 'true' ||
        s == 'on' ||
        s == 'fire' ||
        s == 'alert' ||
        s == 'yes') {
      return true;
    }
    if (s == '0' ||
        s == 'false' ||
        s == 'off' ||
        s == 'ok' ||
        s == 'clear' ||
        s == 'no') {
      return false;
    }
    if (s.contains('"fire":true') ||
        s.contains('"fire":1') ||
        s.contains('"alert":true') ||
        s.contains('"value":1')) {
      return true;
    }
    if (s.contains('"fire":false') ||
        s.contains('"fire":0') ||
        s.contains('"alert":false') ||
        s.contains('"value":0')) {
      return false;
    }
    return null;
  }

  void _recordAndNotifyIfNeeded({String? customReason}) {
    final level = _state.alertLevel;
    final camfireChanged = _state.camfireAlert != _lastCamfireState;
    if ((level != _lastLoggedLevel || (camfireChanged && _state.camfireAlert)) &&
        (level == ComboAlertLevel.danger ||
            level == ComboAlertLevel.warn ||
            (level == ComboAlertLevel.offline && _state.hasData))) {
      final next = [
        AlertLogEntry(
          time: DateTime.now(),
          level: level,
          title: _state.alertHeadline,
          detail: customReason ?? _state.alertSubtitle,
        ),
        ..._state.alertHistory,
      ].take(30).toList();
      _state = _state.copyWith(alertHistory: next);
    }
    _lastLoggedLevel = level;
    _lastCamfireState = _state.camfireAlert;
    unawaited(ComboAlert.instance.evaluateAndNotify(_state));
  }

  static bool _asBool(dynamic v, bool fallback) {
    if (v == null) return fallback;
    if (v is bool) return v;
    if (v is num) return v != 0;
    final s = v.toString().trim().toLowerCase();
    return s == '1' || s == 'true' || s == 'yes';
  }

  @override
  void dispose() {
    _watchdog?.cancel();
    try {
      _client?.disconnect();
    } catch (_) {}
    super.dispose();
  }
}
