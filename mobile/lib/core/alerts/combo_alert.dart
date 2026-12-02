import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../../models/gateway_state.dart';

class ComboAlert {
  ComboAlert._();
  static final ComboAlert instance = ComboAlert._();

  static const _channelId = 'combo_safety_alert';
  static const _channelName = 'Cảnh báo cháy, sạt lở & lũ lụt';

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  String _lastAlertKey = '';
  DateTime _lastAlertTime = DateTime.fromMillisecondsSinceEpoch(0);
  static const _cooldown = Duration(seconds: 20);

  Future<void> init() async {
    if (_ready) return;
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _plugin.initialize(
      settings: const InitializationSettings(android: android, iOS: ios),
    );
    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    await androidPlugin?.createNotificationChannel(
      const AndroidNotificationChannel(
        _channelId,
        _channelName,
        description:
            'Cảnh báo phát hiện lửa AI NCNN, cháy, sạt lở đất và lũ lụt từ LoRa Gateway',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ),
    );
    _ready = true;
  }

  Future<void> requestPermission() async {
    try {
      await init();
      await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      await _plugin
          .resolvePlatformSpecificImplementation<
              IOSFlutterLocalNotificationsPlugin>()
          ?.requestPermissions(alert: true, badge: true, sound: true);
    } catch (e) {
      if (kDebugMode) debugPrint('ComboAlert permission: $e');
    }
  }

  Future<void> playMobileAlarmFeedback() async {
    try {
      await SystemSound.play(SystemSoundType.alert);
      await HapticFeedback.heavyImpact();
    } catch (_) {}
  }

  Future<void> evaluateAndNotify(GatewayState state) async {
    final level = state.alertLevel;
    if (level == ComboAlertLevel.ok) {
      _lastAlertKey = '';
      return;
    }
    if (level == ComboAlertLevel.offline && !state.hasData) return;

    final key = '${level.name}:${state.alertHeadline}';
    final now = DateTime.now();
    if (key == _lastAlertKey && now.difference(_lastAlertTime) < _cooldown) {
      return;
    }
    _lastAlertKey = key;
    _lastAlertTime = now;

    if (level == ComboAlertLevel.danger || level == ComboAlertLevel.warn) {
      await playMobileAlarmFeedback();
    }

    final int id = level == ComboAlertLevel.danger
        ? 93001
        : (level == ComboAlertLevel.warn ? 93002 : 93003);

    await showNotification(
      id: id,
      title: 'Cảnh báo: ${state.alertHeadline}',
      body: '${state.chipId}: ${state.alertSubtitle}',
    );
  }

  Future<void> showNotification({
    required int id,
    required String title,
    required String body,
  }) async {
    try {
      await init();
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(
          android: AndroidNotificationDetails(
            _channelId,
            _channelName,
            channelDescription:
                'Cảnh báo phát hiện lửa AI NCNN, cháy, sạt lở đất và lũ lụt',
            importance: Importance.max,
            priority: Priority.high,
            category: AndroidNotificationCategory.alarm,
            playSound: true,
            enableVibration: true,
            visibility: NotificationVisibility.public,
          ),
          iOS: DarwinNotificationDetails(
            presentAlert: true,
            presentBadge: true,
            presentSound: true,
            interruptionLevel: InterruptionLevel.timeSensitive,
          ),
        ),
      );
    } catch (e) {
      if (kDebugMode) debugPrint('ComboAlert showNotification: $e');
    }
  }
}
