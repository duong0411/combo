import '../core/config.dart';

enum ComboAlertLevel { ok, warn, danger, offline }

class AlertLogEntry {
  final DateTime time;
  final ComboAlertLevel level;
  final String title;
  final String detail;

  const AlertLogEntry({
    required this.time,
    required this.level,
    required this.title,
    required this.detail,
  });
}

class GatewayState {
  final String chipId;
  final bool mqttConnected;
  final bool deviceOnline;
  final bool hasData;
  final DateTime? lastPacketAt;

  // Gateway vitals from Gateway.ino
  final String statusLabel; // AN TOAN | CANH BAO | NGUY HIEM
  final int packets;
  final bool slideOnline;
  final bool floodOnline;

  // Slide + Fire node
  final double tiltDeg;
  final bool slide;
  final bool flame;
  final bool fire;
  final int smokeRaw;
  final int fireLv;
  final int fireConf;
  final double ax;
  final double ay;
  final double az;

  // Flood + Rain node
  final int rainPct;
  final double distCm;
  final bool flood;
  final bool heavyRain;

  // Camera AI fire trigger state (MQTT topic "Camfire")
  final bool camfireAlert;
  final DateTime? lastCamfireAt;

  final List<AlertLogEntry> alertHistory;

  const GatewayState({
    required this.chipId,
    this.mqttConnected = false,
    this.deviceOnline = false,
    this.hasData = false,
    this.lastPacketAt,
    this.statusLabel = 'CHỜ DỮ LIỆU',
    this.packets = 0,
    this.slideOnline = false,
    this.floodOnline = false,
    this.tiltDeg = 0,
    this.slide = false,
    this.flame = false,
    this.fire = false,
    this.smokeRaw = 0,
    this.fireLv = 0,
    this.fireConf = 0,
    this.ax = 0,
    this.ay = 0,
    this.az = 0,
    this.rainPct = 0,
    this.distCm = 0,
    this.flood = false,
    this.heavyRain = false,
    this.camfireAlert = false,
    this.lastCamfireAt,
    this.alertHistory = const [],
  });

  bool get isStale {
    if (lastPacketAt == null) return true;
    return DateTime.now().difference(lastPacketAt!).inSeconds >
        AppConfig.staleTimeoutSec;
  }

  bool get anyDanger =>
      camfireAlert ||
      slide ||
      flame ||
      fire ||
      flood ||
      statusLabel.toUpperCase().contains('NGUY HIEM');

  bool get anyWarn =>
      heavyRain ||
      tiltDeg >= AppConfig.tiltWarnDeg ||
      statusLabel.toUpperCase().contains('CANH BAO');

  ComboAlertLevel get alertLevel {
    if (camfireAlert) return ComboAlertLevel.danger;
    if (!mqttConnected) return ComboAlertLevel.offline;
    if (!hasData && !deviceOnline) return ComboAlertLevel.offline;
    if (anyDanger) return ComboAlertLevel.danger;
    if (isStale && hasData) return ComboAlertLevel.offline;
    if (anyWarn) return ComboAlertLevel.warn;
    return ComboAlertLevel.ok;
  }

  String get alertHeadline {
    if (camfireAlert) return 'Camera phát hiện lửa';
    if (flame || fire) return 'Cảnh báo cháy hoặc khói';
    if (slide) return 'Cảnh báo sạt lở';
    if (flood) return 'Cảnh báo ngập lụt';
    switch (alertLevel) {
      case ComboAlertLevel.danger:
        return 'Nguy hiểm';
      case ComboAlertLevel.warn:
        return 'Cảnh báo sớm';
      case ComboAlertLevel.offline:
        return mqttConnected ? 'Đang chờ thiết bị' : 'Mất kết nối';
      case ComboAlertLevel.ok:
        return 'Khu vực an toàn';
    }
  }

  String get alertSubtitle {
    final reasons = <String>[];
    if (camfireAlert) reasons.add('Còi và đèn cảnh báo đang bật');
    if (flame) reasons.add('Cảm biến lửa đã kích hoạt');
    if (fire) reasons.add('Phát hiện khói hoặc cháy');
    if (slide) {
      reasons.add('Đất đang sạt, nghiêng ${tiltDeg.toStringAsFixed(1)}°');
    }
    if (flood) {
      reasons.add('Đang ngập, mực nước ${distCm.toStringAsFixed(1)} cm');
    }
    if (heavyRain) reasons.add('Mưa lớn ($rainPct%)');
    if (reasons.isNotEmpty) return reasons.join(' · ');
    if (alertLevel == ComboAlertLevel.offline) {
      return mqttConnected
          ? 'Chưa nhận được số liệu từ thiết bị. Kéo xuống để thử lại.'
          : 'Mất kết nối với thiết bị. Kiểm tra mạng rồi thử lại.';
    }
    return 'Nghiêng ${tiltDeg.toStringAsFixed(1)}° · Mưa $rainPct% · Mực nước ${distCm.toStringAsFixed(1)} cm';
  }

  GatewayState copyWith({
    String? chipId,
    bool? mqttConnected,
    bool? deviceOnline,
    bool? hasData,
    DateTime? lastPacketAt,
    String? statusLabel,
    int? packets,
    bool? slideOnline,
    bool? floodOnline,
    double? tiltDeg,
    bool? slide,
    bool? flame,
    bool? fire,
    int? smokeRaw,
    int? fireLv,
    int? fireConf,
    double? ax,
    double? ay,
    double? az,
    int? rainPct,
    double? distCm,
    bool? flood,
    bool? heavyRain,
    bool? camfireAlert,
    DateTime? lastCamfireAt,
    List<AlertLogEntry>? alertHistory,
  }) =>
      GatewayState(
        chipId: chipId ?? this.chipId,
        mqttConnected: mqttConnected ?? this.mqttConnected,
        deviceOnline: deviceOnline ?? this.deviceOnline,
        hasData: hasData ?? this.hasData,
        lastPacketAt: lastPacketAt ?? this.lastPacketAt,
        statusLabel: statusLabel ?? this.statusLabel,
        packets: packets ?? this.packets,
        slideOnline: slideOnline ?? this.slideOnline,
        floodOnline: floodOnline ?? this.floodOnline,
        tiltDeg: tiltDeg ?? this.tiltDeg,
        slide: slide ?? this.slide,
        flame: flame ?? this.flame,
        fire: fire ?? this.fire,
        smokeRaw: smokeRaw ?? this.smokeRaw,
        fireLv: fireLv ?? this.fireLv,
        fireConf: fireConf ?? this.fireConf,
        ax: ax ?? this.ax,
        ay: ay ?? this.ay,
        az: az ?? this.az,
        rainPct: rainPct ?? this.rainPct,
        distCm: distCm ?? this.distCm,
        flood: flood ?? this.flood,
        heavyRain: heavyRain ?? this.heavyRain,
        camfireAlert: camfireAlert ?? this.camfireAlert,
        lastCamfireAt: lastCamfireAt ?? this.lastCamfireAt,
        alertHistory: alertHistory ?? this.alertHistory,
      );
}
