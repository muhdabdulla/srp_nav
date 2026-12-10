import 'package:flutter/material.dart';

import '../services/session_controller.dart';
import '../widgets/pill_button.dart';
import 'walk_page.dart';

class HomePage extends StatelessWidget {
  const HomePage({super.key, required this.session});

  final SessionController session;

  Future<void> _start(BuildContext context) async {
    session.startSession(); // resets state, starts sensors and recording
    await Navigator.of(context).push(MaterialPageRoute(
      builder: (_) => WalkPage(session: session),
    ));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Column(
        children: [
          Expanded(
            flex: 6,
            child: Container(
              width: double.infinity,
              alignment: Alignment.bottomCenter,
              padding: const EdgeInsets.only(bottom: 8),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.white, Color(0xFF1E96D6)],
                  stops: [0.1, 0.9],
                ),
                borderRadius: BorderRadius.only(
                  bottomLeft: Radius.circular(64),
                  bottomRight: Radius.circular(64),
                ),
              ),
              child: const Text(
                'Step\nCheck',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 60,
                  fontWeight: FontWeight.w900,
                  height: 1.05,
                ),
              ),
            ),
          ),
          Expanded(
            flex: 4,
            child: Center(
              child: PillButton(
                label: 'start',
                onPressed: () => _start(context),
                background: const Color(0xFFA5DCFB),
                foreground: const Color(0xFF4A6AB5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
