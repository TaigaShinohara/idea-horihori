import 'dart:async';

import 'package:flutter/material.dart';

import 'app_config.dart';
import 'screens/home_screen.dart';
import 'store.dart';
import 'widgets/glass.dart';
import 'widgets/motion.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final store = IdeaStore();
  runApp(HorihoriApp(store: store));
  unawaited(store.load());
}

class HorihoriApp extends StatelessWidget {
  final IdeaStore store;
  const HorihoriApp({super.key, required this.store});

  static ThemeData oceanTheme() {
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme:
          ColorScheme.fromSeed(
            seedColor: kAccent,
            brightness: Brightness.dark,
          ).copyWith(
            primary: kAccent,
            onPrimary: kButtonInk,
            surface: kOcean,
            onSurface: const Color(0xFFE8F8FA),
            onSurfaceVariant: const Color(0xFFABCDD4),
            surfaceContainer: kPanel,
            outlineVariant: const Color(0xFF28505F),
          ),
      scaffoldBackgroundColor: Colors.transparent,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: kButtonFill,
          foregroundColor: kButtonInk,
        ),
      ),
      // 画面遷移は全画面で共通トークンに統一する（docs/MOTION.md）。
      // iOS はプラットフォーム標準（Cupertino）の作法を尊重して既定のまま。
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {TargetPlatform.android: AppPageTransitionsBuilder()},
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: AppConfig.appName,
      debugShowCheckedModeBanner: false,
      theme: oceanTheme(),
      home: HomeScreen(store: store),
    );
  }
}
