import 'package:flutter/material.dart';

/// "Steps 20" — blue label, black number.
class StepCounterWidget extends StatelessWidget {
  const StepCounterWidget({super.key, required this.steps});

  final int steps;

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(fontSize: 38, fontWeight: FontWeight.w900, height: 1.1);
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text('Steps', style: style.copyWith(color: const Color(0xFF0A3CFF))),
        const SizedBox(width: 14),
        Text('$steps', style: style.copyWith(color: Colors.black)),
      ],
    );
  }
}
