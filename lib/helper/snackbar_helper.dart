import 'package:flutter/material.dart';

final posMessengerKey = GlobalKey<ScaffoldMessengerState>();

void showSafeSnackbar(
  String title,
  String message, {
  Duration duration = const Duration(seconds: 2),
  TextButton? mainButton,
}) {
  // Wait until the destination scaffold has attached after navigation.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final messenger = posMessengerKey.currentState;
    if (messenger == null || !messenger.mounted) return;
    messenger.showSnackBar(SnackBar(
      duration: duration,
      content: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
                Text(message),
              ],
            ),
          ),
          if (mainButton != null) mainButton,
        ],
      ),
    ));
  });
  WidgetsBinding.instance.ensureVisualUpdate();
}
