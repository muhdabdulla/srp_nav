import 'package:flutter/material.dart';

import 'pages/home_page.dart';
import 'services/sensor_service.dart';
import 'services/session_controller.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final sensors = SensorService();
  final session = SessionController(sensors);
  runApp(StepCheckApp(sensors: sensors, session: session));
}

class StepCheckApp extends StatelessWidget {
  const StepCheckApp({super.key, required this.sensors, required this.session});

  final SensorService sensors;
  final SessionController session;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Step Check',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF1E96D6)),
        scaffoldBackgroundColor: const Color(0xFFF2F2F2),
      ),
      home: HomePage(session: session),
    );
  }
}
