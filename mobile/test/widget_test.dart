import 'package:combo_app/core/config.dart';
import 'package:combo_app/core/user_facing.dart';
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
    expect(camfire.alertHeadline, contains('phát hiện lửa'));
    expect(camfire.alertSubtitle, isNot(contains('Camfire')));
    expect(camfire.alertSubtitle, isNot(contains('MQTT')));
  });

  test('userFacingError hides technical dumps', () {
    expect(
      userFacingError(
        Exception('SocketException: Failed host lookup'),
        fallback: 'fallback',
      ),
      contains('mạng'),
    );
    expect(
      userFacingError(
        StateError('fire_ncnn_init failed: 3\n#0 FireNcnn.ensureLoaded'),
        fallback: 'Không khởi động được nhận diện lửa.',
      ),
      'Không khởi động được nhận diện lửa.',
    );
    expect(
      userFacingError(Exception('Email hoặc mật khẩu không đúng')),
      'Email hoặc mật khẩu không đúng',
    );
  });
}
