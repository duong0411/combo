import 'package:flutter/material.dart';

import '../core/config.dart';
import '../core/theme/app_theme.dart';

class AuthScaffold extends StatelessWidget {
  final String title;
  final String subtitle;
  final Widget child;
  final VoidCallback? onApiEdited;

  const AuthScaffold({
    super.key,
    required this.title,
    required this.subtitle,
    required this.child,
    this.onApiEdited,
  });

  Future<void> _editServerDialog(BuildContext context) async {
    final apiCtrl = TextEditingController(text: AppConfig.apiBase);
    final wssCtrl = TextEditingController(text: AppConfig.mqttWss);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: const Text('Cấu hình Server'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: apiCtrl,
              decoration: const InputDecoration(
                labelText: 'Backend API URL',
                hintText: 'https://duynguyen.io.vn',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: wssCtrl,
              decoration: const InputDecoration(
                labelText: 'MQTT WSS URL',
                hintText: 'wss://mqtt.duynguyen.io.vn/mqtt',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    if (ok == true) {
      if (apiCtrl.text.trim().isNotEmpty) {
        await AppConfig.setApiBase(apiCtrl.text);
      }
      if (wssCtrl.text.trim().isNotEmpty) {
        await AppConfig.setMqttConfig(
          wssUrl: wssCtrl.text,
          username: AppConfig.mqttUser,
          password: AppConfig.mqttPass,
        );
      }
      onApiEdited?.call();
    }
    apiCtrl.dispose();
    wssCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: AppTheme.primary.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: AppTheme.primary.withValues(alpha: 0.45),
                          ),
                        ),
                        child: const Icon(
                          Icons.local_fire_department_rounded,
                          color: AppTheme.primary,
                          size: 28,
                        ),
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'SafeGuard Combo',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              'LoRa Gateway + Camera AI NCNN',
                              style: TextStyle(
                                fontSize: 12,
                                color: AppTheme.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cấu hình Server',
                        onPressed: () => _editServerDialog(context),
                        icon: const Icon(
                          Icons.tune_rounded,
                          color: AppTheme.textMuted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(20),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            title,
                            style: const TextStyle(
                              fontSize: 22,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            subtitle,
                            style: const TextStyle(
                              fontSize: 13,
                              color: AppTheme.textMuted,
                              height: 1.4,
                            ),
                          ),
                          const SizedBox(height: 20),
                          child,
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
