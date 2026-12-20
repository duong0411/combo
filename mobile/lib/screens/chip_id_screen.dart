import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/config.dart';
import '../core/theme/app_theme.dart';
import '../core/user_facing.dart';
import '../services/auth_service.dart';
import '../services/mqtt_service.dart';

class ChipIdScreen extends StatefulWidget {
  const ChipIdScreen({super.key});

  @override
  State<ChipIdScreen> createState() => _ChipIdScreenState();
}

class _ChipIdScreenState extends State<ChipIdScreen> {
  late final TextEditingController _chipCtrl;
  late final TextEditingController _wssCtrl;
  late final TextEditingController _userCtrl;
  late final TextEditingController _passCtrl;
  bool _saving = false;
  bool _advanced = false;
  String? _status;
  bool _statusOk = true;

  @override
  void initState() {
    super.initState();
    _chipCtrl = TextEditingController(text: AppConfig.chipId);
    _wssCtrl = TextEditingController(text: AppConfig.mqttWss);
    _userCtrl = TextEditingController(text: AppConfig.mqttUser);
    _passCtrl = TextEditingController(text: AppConfig.mqttPass);
  }

  @override
  void dispose() {
    _chipCtrl.dispose();
    _wssCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveAndReconnect() async {
    final chip = _chipCtrl.text.trim();
    if (chip.isEmpty) {
      setState(() {
        _statusOk = false;
        _status = 'Mã thiết bị không được để trống';
      });
      return;
    }
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      await context.read<AuthService>().updateChipId(chip);
      await AppConfig.setMqttConfig(
        wssUrl: _wssCtrl.text,
        username: _userCtrl.text,
        password: _passCtrl.text,
      );
      if (!mounted) return;
      final mqtt = context.read<MqttService>();
      await mqtt.reconnect();
      if (!mounted) return;
      final connected = mqtt.isConnected;
      setState(() {
        _statusOk = connected;
        _status = connected
            ? 'Đã lưu. Thiết bị đã kết nối.'
            : 'Đã lưu, nhưng chưa kết nối được. Kiểm tra mạng rồi thử lại.';
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _statusOk = false;
          _status = userFacingError(
            e,
            fallback: 'Không lưu được cài đặt. Vui lòng thử lại.',
          );
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthService>();
    final mqtt = context.watch<MqttService>();
    final user = auth.currentUser;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Tài khoản'),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          if (user != null)
            Card(
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: AppTheme.primary.withValues(alpha: 0.18),
                  child: const Icon(Icons.person, color: AppTheme.primary),
                ),
                title: Text(
                  user.name.isNotEmpty ? user.name : user.email,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                subtitle: Text(
                  user.email,
                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
                trailing: IconButton(
                  tooltip: 'Đăng xuất',
                  onPressed: () async {
                    await mqtt.disconnect();
                    await auth.logout();
                  },
                  icon: const Icon(Icons.logout_rounded, color: AppTheme.danger),
                ),
              ),
            ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Thiết bị giám sát',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    mqtt.isConnected
                        ? 'Đang nhận số liệu từ thiết bị.'
                        : 'Chưa kết nối. Kiểm tra mạng rồi lưu lại.',
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppTheme.textMuted,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _chipCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Mã thiết bị',
                      hintText: 'satlo',
                      prefixIcon: Icon(Icons.sensors_rounded),
                      helperText: 'Mã in trên thiết bị, mặc định satlo',
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: () => setState(() => _advanced = !_advanced),
                    child: Text(
                      _advanced
                          ? 'Ẩn cài đặt kết nối'
                          : 'Cài đặt kết nối nâng cao',
                    ),
                  ),
                  if (_advanced) ...[
                    TextField(
                      controller: _wssCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Địa chỉ máy chủ',
                        hintText: 'wss://mqtt.duynguyen.io.vn/mqtt',
                        prefixIcon: Icon(Icons.cloud_outlined),
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _userCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Tên đăng nhập máy chủ (nếu có)',
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _passCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Mật khẩu máy chủ',
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  if (_status != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _status!,
                      style: TextStyle(
                        fontSize: 13,
                        color: _statusOk ? AppTheme.ok : AppTheme.danger,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: _saving ? null : _saveAndReconnect,
                    icon: const Icon(Icons.save_rounded),
                    label: Text(_saving ? 'Đang lưu...' : 'Lưu và kết nối'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
