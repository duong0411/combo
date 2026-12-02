import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/config.dart';
import '../core/theme/app_theme.dart';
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
  String? _status;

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
      setState(() => _status = 'Chip ID không được để trống');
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
      if (mounted) {
        await context.read<MqttService>().reconnect();
        setState(() => _status = 'Đã lưu & kết nối lại MQTT cho chip "$chip"');
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Lỗi: $e');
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
        title: const Text('Thiết bị & Tài khoản'),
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
                  '${user.email} · Chip: ${AppConfig.chipId}',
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
                    'Cấu hình LoRa Gateway',
                    style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Nhập Chip ID khớp #define CHIP_ID trong Gateway.ino (mặc định: satlo).',
                    style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _chipCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Chip ID',
                      hintText: 'satlo',
                      prefixIcon: Icon(Icons.memory_rounded),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _wssCtrl,
                    decoration: const InputDecoration(
                      labelText: 'MQTT WSS Broker',
                      hintText: 'wss://mqtt.duynguyen.io.vn/mqtt',
                      prefixIcon: Icon(Icons.hub_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _userCtrl,
                          decoration: const InputDecoration(
                            labelText: 'MQTT User (tùy chọn)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: TextField(
                          controller: _passCtrl,
                          obscureText: true,
                          decoration: const InputDecoration(
                            labelText: 'MQTT Pass',
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (_status != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _status!,
                      style: TextStyle(
                        fontSize: 13,
                        color: _status!.startsWith('Lỗi')
                            ? AppTheme.danger
                            : AppTheme.ok,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  ElevatedButton.icon(
                    onPressed: _saving ? null : _saveAndReconnect,
                    icon: const Icon(Icons.save_rounded),
                    label: Text(_saving ? 'Đang lưu...' : 'Lưu & Kết nối lại'),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Topic MQTT đang theo dõi',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 8),
                  for (final t in AppConfig.allTopics(AppConfig.chipId))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '• $t',
                        style: const TextStyle(
                          fontSize: 12,
                          fontFamily: 'monospace',
                          color: AppTheme.textMuted,
                        ),
                      ),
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
