import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:provider/provider.dart';

import 'core/alerts/combo_alert.dart';
import 'core/config.dart';
import 'core/theme/app_theme.dart';
import 'screens/home_shell.dart';
import 'screens/login_screen.dart';
import 'services/auth_service.dart';
import 'services/mqtt_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  await AppConfig.load();
  await ComboAlert.instance.init();

  final auth = AuthService();
  await auth.loadSession();

  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: auth),
        ChangeNotifierProvider(create: (_) => MqttService()),
      ],
      child: const ComboApp(),
    ),
  );
}

class ComboApp extends StatelessWidget {
  const ComboApp({super.key});

  @override
  Widget build(BuildContext context) {
    final loggedIn = context.select<AuthService, bool>((a) => a.isLoggedIn);
    return MaterialApp(
      title: 'SafeGuard Combo',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme(),
      home: loggedIn ? const HomeShell() : const LoginScreen(),
    );
  }
}
