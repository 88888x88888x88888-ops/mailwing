import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'screens/mail_shell_screen.dart';
import 'services/email_image_proxy.dart';
import 'services/mail_store.dart';
import 'services/platform_bridge.dart';
import 'theme/app_theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows && !Platform.environment.containsKey('FLUTTER_TEST')) {
    try {
      await EmailImageProxyService.instance.ensureStarted();
    } catch (_) {
      // Graceful fallback to direct WebView2 loading if loopback bind fails
    }
  }
  runApp(const ProviderScope(child: MailWingApp()));
}

class MailWingApp extends ConsumerWidget {
  const MailWingApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isDark =
        ref.watch(mailStoreProvider.select((s) => s.settings.isDarkTheme));
    return MaterialApp(
      title: 'MailWing',
      debugShowCheckedModeBanner: false,
      theme: buildMailWingTheme(isDark: false),
      darkTheme: buildMailWingTheme(isDark: true),
      themeMode: isDark ? ThemeMode.dark : ThemeMode.light,
      home: _WindowThemeSync(isDark: isDark, child: const MailShellScreen()),
    );
  }
}

class _WindowThemeSync extends StatefulWidget {
  final bool isDark;
  final Widget child;

  const _WindowThemeSync({required this.isDark, required this.child});

  @override
  State<_WindowThemeSync> createState() => _WindowThemeSyncState();
}

class _WindowThemeSyncState extends State<_WindowThemeSync> {
  @override
  void initState() {
    super.initState();
    PlatformBridge.setWindowDarkMode(widget.isDark);
  }

  @override
  void didUpdateWidget(covariant _WindowThemeSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isDark != widget.isDark) {
      PlatformBridge.setWindowDarkMode(widget.isDark);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
