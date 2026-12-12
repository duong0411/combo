import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/alerts/combo_alert.dart';
import '../core/theme/app_theme.dart';
import '../services/mqtt_service.dart';
import 'chip_id_screen.dart';
import 'dashboard_screen.dart';
import 'fire_camera_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key});

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ComboAlert.instance.requestPermission();
      context.read<MqttService>().connect();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: _tab,
        children: [
          DashboardScreen(
            onOpenCamera: () => setState(() => _tab = 1),
          ),
          FireCameraScreen(active: _tab == 1),
          const ChipIdScreen(),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        backgroundColor: AppTheme.bg,
        indicatorColor: AppTheme.primary.withValues(alpha: 0.22),
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: (i) => setState(() => _tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: 'Giám sát',
          ),
          NavigationDestination(
            icon: Icon(Icons.local_fire_department_outlined),
            selectedIcon: Icon(Icons.local_fire_department_rounded),
            label: 'Camera AI Lửa',
          ),
          NavigationDestination(
            icon: Icon(Icons.memory_outlined),
            selectedIcon: Icon(Icons.memory_rounded),
            label: 'Thiết bị',
          ),
        ],
      ),
    );
  }
}
