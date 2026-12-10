import 'package:flutter/material.dart';

/// Rounded pill button used for Start / Stop.
class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.background,
    required this.foreground,
    this.fontSize = 30,
    this.padding = const EdgeInsets.symmetric(horizontal: 34, vertical: 14),
  });

  final String label;
  final VoidCallback onPressed;
  final Color background;
  final Color foreground;
  final double fontSize;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: background,
      shape: const StadiumBorder(),
      child: InkWell(
        customBorder: const StadiumBorder(),
        onTap: onPressed,
        child: Padding(
          padding: padding,
          child: Text(label,
              style: TextStyle(fontSize: fontSize, fontWeight: FontWeight.w900, color: foreground)),
        ),
      ),
    );
  }
}
