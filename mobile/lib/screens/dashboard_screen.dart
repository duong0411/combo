import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

import '../core/theme/app_theme.dart';
import '../models/gateway_state.dart';
import '../services/mqtt_service.dart';

class DashboardScreen extends StatelessWidget {
  const DashboardScreen({super.key, required this.onOpenCamera});

  final VoidCallback onOpenCamera;

  @override
  Widget build(BuildContext context) {
    final mqtt = context.watch<MqttService>();
    final st = mqtt.state;
    final level = st.alertLevel;
    final timeFmt = DateFormat('HH:mm:ss');

    final Color bannerColor;
    final IconData bannerIcon;
    switch (level) {
      case ComboAlertLevel.danger:
        bannerColor = AppTheme.danger;
        bannerIcon = Icons.warning_amber_rounded;
        break;
      case ComboAlertLevel.warn:
        bannerColor = AppTheme.warn;
        bannerIcon = Icons.report_problem_outlined;
        break;
      case ComboAlertLevel.offline:
        bannerColor = AppTheme.textMuted;
        bannerIcon = Icons.wifi_off_rounded;
        break;
      case ComboAlertLevel.ok:
        bannerColor = AppTheme.ok;
        bannerIcon = Icons.verified_user_rounded;
        break;
    }

    final sirenActive = st.camfireAlert || st.anyDanger;

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'SafeGuard Combo',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            Text(
              'Chip: ${st.chipId} · Gói LoRa #${st.packets}',
              style: const TextStyle(fontSize: 11, color: AppTheme.textMuted),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ActionChip(
              avatar: Icon(
                mqtt.isConnected ? Icons.cloud_done_rounded : Icons.cloud_off,
                size: 16,
                color: mqtt.isConnected ? AppTheme.ok : AppTheme.danger,
              ),
              label: Text(
                mqtt.isConnected ? 'MQTT OK' : 'Mất MQTT',
                style: const TextStyle(fontSize: 12),
              ),
              onPressed: () => mqtt.reconnect(),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => mqtt.reconnect(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
          children: [
            // Banner trạng thái chung
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: bannerColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color: bannerColor.withValues(alpha: 0.55),
                  width: 1.4,
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(bannerIcon, color: bannerColor, size: 32),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          st.alertHeadline,
                          style: TextStyle(
                            color: bannerColor,
                            fontSize: 17,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          st.alertSubtitle,
                          style: const TextStyle(
                            fontSize: 13,
                            color: AppTheme.textPrimary,
                            height: 1.35,
                          ),
                        ),
                        if (st.lastPacketAt != null) ...[
                          const SizedBox(height: 6),
                          Text(
                            'Cập nhật: ${timeFmt.format(st.lastPacketAt!)} · Gateway: ${st.statusLabel}',
                            style: const TextStyle(
                              fontSize: 11,
                              color: AppTheme.textMuted,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),

            // Điều khiển Còi & LED Gateway (topic Camfire)
            Card(
              color: sirenActive
                  ? AppTheme.danger.withValues(alpha: 0.12)
                  : AppTheme.surface,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 14,
                          height: 14,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: sirenActive ? AppTheme.danger : AppTheme.ok,
                            boxShadow: sirenActive
                                ? [
                                    BoxShadow(
                                      color: AppTheme.danger
                                          .withValues(alpha: 0.75),
                                      blurRadius: 10,
                                      spreadRadius: 2,
                                    ),
                                  ]
                                : null,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            st.camfireAlert
                                ? 'CÒI & LED ĐANG KÊU (Camfire = 1)'
                                : 'Còi (GPIO13) & LED (GPIO25) Gateway',
                            style: const TextStyle(
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          onPressed: onOpenCamera,
                          icon: const Icon(Icons.videocam_rounded, size: 18),
                          label: const Text('Camera AI'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      st.camfireAlert
                          ? 'Camera AI hoặc lệnh thủ công đang kích hoạt còi hú và LED đỏ trên Gateway.'
                          : 'Khi Camera AI NCNN phát hiện lửa, app tự gửi "1" lên topic MQTT Camfire để bật còi & LED.',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton.icon(
                            style: FilledButton.styleFrom(
                              backgroundColor: AppTheme.danger,
                            ),
                            onPressed: mqtt.isConnected
                                ? () => mqtt.publishCamfire(
                                      true,
                                      reason: 'Bật còi & LED thủ công từ App',
                                    )
                                : null,
                            icon: const Icon(Icons.notifications_active_rounded),
                            label: const Text('Bật Còi & LED'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: mqtt.isConnected
                                ? () => mqtt.publishCamfire(
                                      false,
                                      reason: 'Tắt Camfire từ App',
                                    )
                                : null,
                            icon: const Icon(Icons.volume_off_rounded),
                            label: const Text('Tắt Camfire (0)'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 14),

            // Node 1: Sạt lở & Cháy nổ
            _SectionCard(
              title: 'Node 1 · Sạt lở & Cháy nổ',
              online: st.slideOnline,
              children: [
                _MetricGrid(
                  items: [
                    _MetricItem(
                      label: 'Góc nghiêng',
                      value: '${st.tiltDeg.toStringAsFixed(1)}°',
                      alert: st.tiltDeg >= 12.0,
                      icon: Icons.screen_rotation_alt_rounded,
                    ),
                    _MetricItem(
                      label: 'Sạt lở đất',
                      value: st.slide ? 'CÓ SẠT LỞ' : 'Bình thường',
                      alert: st.slide,
                      icon: Icons.landslide_rounded,
                    ),
                    _MetricItem(
                      label: 'Lửa IR (Flame)',
                      value: st.flame ? 'PHÁT HIỆN LỬA' : 'Không',
                      alert: st.flame,
                      icon: Icons.local_fire_department_rounded,
                    ),
                    _MetricItem(
                      label: 'Khói MQ-2',
                      value: '${st.smokeRaw} (Lv ${st.fireLv})',
                      alert: st.fire,
                      icon: Icons.cloud_outlined,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Gia tốc (m/s²): ax=${st.ax.toStringAsFixed(2)} · ay=${st.ay.toStringAsFixed(2)} · az=${st.az.toStringAsFixed(2)} · Tin cậy cháy: ${st.fireConf}%',
                  style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
                ),
              ],
            ),
            const SizedBox(height: 14),

            // Node 2: Lũ lụt & Mưa
            _SectionCard(
              title: 'Node 2 · Lũ lụt & Mưa',
              online: st.floodOnline,
              children: [
                _MetricGrid(
                  items: [
                    _MetricItem(
                      label: 'Lượng mưa',
                      value: '${st.rainPct}%${st.heavyRain ? ' (Mưa to)' : ''}',
                      alert: st.heavyRain,
                      icon: Icons.water_drop_rounded,
                    ),
                    _MetricItem(
                      label: 'Khoảng cách nước',
                      value: '${st.distCm.toStringAsFixed(1)} cm',
                      alert: st.flood,
                      icon: Icons.waves_rounded,
                    ),
                    _MetricItem(
                      label: 'Cảnh báo lũ',
                      value: st.flood ? 'NGẬP LỤT' : 'An toàn',
                      alert: st.flood,
                      icon: Icons.flood_rounded,
                    ),
                  ],
                ),
              ],
            ),

            if (st.alertHistory.isNotEmpty) ...[
              const SizedBox(height: 14),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Nhật ký cảnh báo gần đây',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      const SizedBox(height: 10),
                      for (final e in st.alertHistory.take(8))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                timeFmt.format(e.time),
                                style: const TextStyle(
                                  fontSize: 11,
                                  fontFamily: 'monospace',
                                  color: AppTheme.textMuted,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  '${e.title} — ${e.detail}',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: e.level == ComboAlertLevel.danger
                                        ? AppTheme.danger
                                        : AppTheme.textPrimary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({
    required this.title,
    required this.online,
    required this.children,
  });

  final String title;
  final bool online;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: (online ? AppTheme.ok : AppTheme.textMuted)
                        .withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    online ? 'Online' : 'Offline',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: online ? AppTheme.ok : AppTheme.textMuted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _MetricItem {
  final String label;
  final String value;
  final bool alert;
  final IconData icon;

  const _MetricItem({
    required this.label,
    required this.value,
    required this.alert,
    required this.icon,
  });
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.items});
  final List<_MetricItem> items;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: items.map((m) {
        final color = m.alert ? AppTheme.danger : AppTheme.textPrimary;
        return Container(
          width: (MediaQuery.of(context).size.width - 76) / 2,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: m.alert
                ? AppTheme.danger.withValues(alpha: 0.14)
                : AppTheme.surfaceAlt,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: m.alert
                  ? AppTheme.danger.withValues(alpha: 0.5)
                  : AppTheme.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    m.icon,
                    size: 16,
                    color: m.alert ? AppTheme.danger : AppTheme.textMuted,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      m.label,
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                m.value,
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: color,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }
}
