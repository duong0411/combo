import 'package:combo_app/core/config.dart';
import 'package:combo_app/models/gateway_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('GatewayState defaults and Camfire danger priority', () {
    expect(AppConfig.defaultChipId, 'satlo');
    expect(AppConfig.topicCamfire, 'Camfire');

    const safe = GatewayState(
      chipId: 'satlo',
      mqttConnected: true,
      hasData: true,
      deviceOnline: true,
    );
    expect(safe.alertLevel, ComboAlertLevel.offline); // stale until packet

    final fresh = GatewayState(
      chipId: 'satlo',
      mqttConnected: true,
      hasData: true,
      deviceOnline: true,
      lastPacketAt: DateTime.now(),
    );
    expect(fresh.alertLevel, ComboAlertLevel.ok);

    final camfire = fresh.copyWith(camfireAlert: true);
    expect(camfire.alertLevel, ComboAlertLevel.danger);
    expect(camfire.alertHeadline, contains('PHÁT HIỆN LỬA'));
  });
}
