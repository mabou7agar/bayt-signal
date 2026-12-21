import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'core/app_strings.dart';
import 'core/theme.dart';
import 'screens/home_screen.dart';
import 'services/notification_service.dart';
import 'services/system_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await NotificationService.initialize();

  final controller = SystemController();
  await controller.init();

  runApp(FatherHomeApp(controller: controller));
  WidgetsBinding.instance.addPostFrameCallback((_) {
    unawaited(
      NotificationService.requestPermissions()
          .then((_) => controller.registerCurrentFcmToken()),
    );
  });
}

class FatherHomeApp extends StatelessWidget {
  final SystemController controller;

  const FatherHomeApp({super.key, required this.controller});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<String?>(
      valueListenable: controller.language,
      child: HomeScreen(controller: controller),
      builder: (context, language, home) => MaterialApp(
        onGenerateTitle: (context) => context.tr('Bayt Signal'),
        locale: language == null ? null : Locale(language),
        supportedLocales: AppStrings.supportedLocales,
        localizationsDelegates: const [
          AppStrings.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme(),
        home: home,
      ),
    );
  }
}
