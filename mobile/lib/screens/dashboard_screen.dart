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
    final known = st.hasData;
    final sirenOn = st.camfireAlert;

    final Color statusColor;
    final IconData statusIcon;
    final String statusTitle;
    switch (level) {
      case ComboAlertLevel.danger:
        statusColor = AppTheme.danger;
        statusIcon = Icons.warning_amber_rounded;
        statusTitle = st.alertHeadline;
      case ComboAlertLevel.warn:
        statusColor = AppTheme.warn;
        statusIcon = Icons.report_problem_outlined;
        statusTitle = 'Cảnh báo sớm';
      case ComboAlertLevel.offline:
        statusColor = AppTheme.textMuted;
        statusIcon = mqtt.isConnected
            ? Icons.sensors_off_rounded
            : Icons.cloud_off_rounded;
        statusTitle = mqtt.isConnected ? 'Đang chờ gateway' : 'Mất kết nối';
      case ComboAlertLevel.ok:
        statusColor = AppTheme.ok;
        statusIcon = Icons.verified_rounded;
        statusTitle = 'Khu vực an toàn';
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'SafeGuard',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
            ),
            Text(
              st.packets == 0
                  ? '${st.chipId} · chưa có gói tin'
                  : '${st.chipId} · gói #${st.packets}',
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ],
        ),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: Center(
              child: _MqttPill(
                connected: mqtt.isConnected,
                onTap: mqtt.reconnect,
              ),
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () => mqtt.reconnect(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
          children: [
            _StatusHero(
              color: statusColor,
              icon: statusIcon,
              title: statusTitle,
              subtitle: st.alertSubtitle,
              updated: st.lastPacketAt == null
                  ? null
                  : 'Cập nhật ${timeFmt.format(st.lastPacketAt!)}',
            ),
            const SizedBox(height: 12),
            _SirenCard(
              active: sirenOn,
              enabled: mqtt.isConnected,
              onOpenCamera: onOpenCamera,
              onStart: () => mqtt.publishCamfire(
                true,
                reason: 'Bật còi & LED thủ công từ App',
              ),
              onStop: () => mqtt.publishCamfire(
                false,
                reason: 'Tắt Camfire từ App',
              ),
            ),
            const SizedBox(height: 18),
            _NodeCard(
              title: 'Sạt lở và cháy',
              hint: 'Node 1',
              online: st.slideOnline && !st.isStale,
              waiting: !known,
              items: [
                _Metric(
                  label: 'Độ nghiêng',
                  value: known ? '${st.tiltDeg.toStringAsFixed(1)}°' : '—',
                  alert: known && st.tiltDeg >= 12.0,
                  icon: Icons.screen_rotation_alt_rounded,
                ),
                _Metric(
                  label: 'Sạt lở',
                  value: !known ? '—' : (st.slide ? 'Có sạt' : 'Ổn định'),
                  alert: st.slide,
                  icon: Icons.landslide_rounded,
                ),
                _Metric(
                  label: 'Lửa hồng ngoại',
                  value: !known ? '—' : (st.flame ? 'Có lửa' : 'Không'),
                  alert: st.flame,
                  icon: Icons.local_fire_department_rounded,
                ),
                _Metric(
                  label: 'Khói',
                  value: !known ? '—' : '${st.smokeRaw} · mức ${st.fireLv}',
                  alert: st.fire,
                  icon: Icons.cloud_outlined,
                ),
              ],
              footer: known
                  ? 'Gia tốc ${st.ax.toStringAsFixed(2)}  ${st.ay.toStringAsFixed(2)}  ${st.az.toStringAsFixed(2)} m/s² · tin cậy cháy ${st.fireConf}%'
                  : null,
            ),
            const SizedBox(height: 12),
            _NodeCard(
              title: 'Mưa và ngập',
              hint: 'Node 2',
              online: st.floodOnline && !st.isStale,
              waiting: !known,
              items: [
                _Metric(
                  label: 'Mưa',
                  value: !known
                      ? '—'
                      : '${st.rainPct}%${st.heavyRain ? ' · mưa to' : ''}',
                  alert: st.heavyRain,
                  icon: Icons.water_drop_rounded,
                ),
                _Metric(
                  label: 'Mực nước',
                  value: !known ? '—' : '${st.distCm.toStringAsFixed(1)} cm',
                  alert: st.flood,
                  icon: Icons.waves_rounded,
                ),
                _Metric(
                  label: 'Ngập',
                  value: !known ? '—' : (st.flood ? 'Đang ngập' : 'Không ngập'),
                  alert: st.flood,
                  icon: Icons.flood_rounded,
                  wide: true,
                ),
              ],
            ),
            const SizedBox(height: 18),
            _LogCard(entries: st.alertHistory, timeFmt: timeFmt),
          ],
        ),
      ),
    );
  }
}

class _MqttPill extends StatelessWidget {
  const _MqttPill({required this.connected, required this.onTap});

  final bool connected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = connected ? AppTheme.ok : AppTheme.danger;
    return Material(
      color: color.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                connected ? Icons.cloud_done_rounded : Icons.cloud_off_rounded,
                size: 15,
                color: color,
              ),
              const SizedBox(width: 6),
              Text(
                connected ? 'MQTT' : 'Mất MQTT',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StatusHero extends StatelessWidget {
  const _StatusHero({
    required this.color,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.updated,
  });

  final Color color;
  final IconData icon;
  final String title;
  final String subtitle;
  final String? updated;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(icon, color: color, size: 26),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: color == AppTheme.textMuted
                        ? AppTheme.textPrimary
                        : color,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  style: const TextStyle(
                    fontSize: 13,
                    color: AppTheme.textMuted,
                    height: 1.35,
                  ),
                ),
                if (updated != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    updated!,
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
    );
  }
}

class _SirenCard extends StatelessWidget {
  const _SirenCard({
    required this.active,
    required this.enabled,
    required this.onOpenCamera,
    required this.onStart,
    required this.onStop,
  });

  final bool active;
  final bool enabled;
  final VoidCallback onOpenCamera;
  final VoidCallback onStart;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final tone = active ? AppTheme.danger : AppTheme.ok;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
      decoration: BoxDecoration(
        color: active
            ? AppTheme.danger.withValues(alpha: 0.12)
            : AppTheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: active
              ? AppTheme.danger.withValues(alpha: 0.55)
              : AppTheme.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: tone,
                  boxShadow: active
                      ? [
                          BoxShadow(
                            color: AppTheme.danger.withValues(alpha: 0.7),
                            blurRadius: 8,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      active ? 'Còi đang kêu' : 'Còi đang tắt',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      active
                          ? 'Đèn và còi trên gateway đang bật'
                          : 'Tự bật khi camera nhận ra lửa',
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton.icon(
                onPressed: onOpenCamera,
                icon: const Icon(Icons.videocam_rounded, size: 18),
                label: const Text('Camera'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (active)
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.danger,
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: enabled ? onStop : null,
              icon: const Icon(Icons.volume_off_rounded),
              label: const Text('Tắt còi'),
            )
          else
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.danger,
                      side: BorderSide(
                        color: AppTheme.danger.withValues(alpha: 0.65),
                      ),
                      minimumSize: const Size.fromHeight(46),
                    ),
                    onPressed: enabled ? onStart : null,
                    icon: const Icon(
                      Icons.notifications_active_rounded,
                      size: 18,
                    ),
                    label: const Text('Bật còi'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.textPrimary,
                      side: const BorderSide(color: AppTheme.border),
                      minimumSize: const Size.fromHeight(46),
                    ),
                    onPressed: enabled ? onStop : null,
                    icon: const Icon(Icons.volume_off_rounded, size: 18),
                    label: const Text('Tắt còi'),
                  ),
                ),
              ],
            ),
          if (!enabled) ...[
            const SizedBox(height: 8),
            const Text(
              'Cần kết nối MQTT để bật hoặc tắt còi.',
              style: TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _Metric {
  const _Metric({
    required this.label,
    required this.value,
    required this.alert,
    required this.icon,
    this.wide = false,
  });

  final String label;
  final String value;
  final bool alert;
  final IconData icon;
  final bool wide;
}

class _NodeCard extends StatelessWidget {
  const _NodeCard({
    required this.title,
    required this.hint,
    required this.online,
    required this.waiting,
    required this.items,
    this.footer,
  });

  final String title;
  final String hint;
  final bool online;
  final bool waiting;
  final List<_Metric> items;
  final String? footer;

  @override
  Widget build(BuildContext context) {
    final hot = items.any((m) => m.alert);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: hot
              ? AppTheme.danger.withValues(alpha: 0.55)
              : AppTheme.border,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      hint,
                      style: const TextStyle(
                        fontSize: 11,
                        color: AppTheme.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              _Presence(online: online),
            ],
          ),
          if (!online) ...[
            const SizedBox(height: 8),
            Text(
              waiting
                  ? 'Chưa có số liệu. Gạch ngang không có nghĩa là an toàn.'
                  : 'Node đang offline. Số bên dưới là lần nhận gần nhất.',
              style: const TextStyle(
                fontSize: 12,
                color: AppTheme.textMuted,
                height: 1.3,
              ),
            ),
          ],
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (context, constraints) {
              final cell = (constraints.maxWidth - 10) / 2;
              return Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final m in items)
                    SizedBox(
                      width: m.wide ? constraints.maxWidth : cell,
                      child: _MetricTile(metric: m, dim: !online && !m.alert),
                    ),
                ],
              );
            },
          ),
          if (footer != null) ...[
            const SizedBox(height: 10),
            Text(
              footer!,
              style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
            ),
          ],
        ],
      ),
    );
  }
}

class _Presence extends StatelessWidget {
  const _Presence({required this.online});

  final bool online;

  @override
  Widget build(BuildContext context) {
    final color = online ? AppTheme.ok : AppTheme.textMuted;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        online ? 'Online' : 'Offline',
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}

class _MetricTile extends StatelessWidget {
  const _MetricTile({required this.metric, required this.dim});

  final _Metric metric;
  final bool dim;

  @override
  Widget build(BuildContext context) {
    final color = metric.alert
        ? AppTheme.danger
        : (dim ? AppTheme.textMuted : AppTheme.textPrimary);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: metric.alert
            ? AppTheme.danger.withValues(alpha: 0.14)
            : AppTheme.surfaceAlt,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            metric.icon,
            size: 16,
            color: metric.alert ? AppTheme.danger : AppTheme.textMuted,
          ),
          const SizedBox(height: 8),
          Text(
            metric.value,
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: color,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            metric.label,
            style: const TextStyle(fontSize: 12, color: AppTheme.textMuted),
          ),
        ],
      ),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({required this.entries, required this.timeFmt});

  final List<AlertLogEntry> entries;
  final DateFormat timeFmt;

  @override
  Widget build(BuildContext context) {
    final shown = entries.take(8).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Nhật ký',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
        ),
        const SizedBox(height: 10),
        if (shown.isEmpty)
          const Text(
            'Chưa có cảnh báo.',
            style: TextStyle(fontSize: 13, color: AppTheme.textMuted),
          )
        else
          for (final e in shown)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 62,
                    child: Text(
                      timeFmt.format(e.time),
                      style: const TextStyle(
                        fontSize: 12,
                        color: AppTheme.textMuted,
                      ),
                    ),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          e.title,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: e.level == ComboAlertLevel.danger
                                ? AppTheme.danger
                                : AppTheme.textPrimary,
                          ),
                        ),
                        if (e.detail.isNotEmpty)
                          Text(
                            e.detail,
                            style: const TextStyle(
                              fontSize: 12,
                              color: AppTheme.textMuted,
                              height: 1.3,
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
      ],
    );
  }
}
