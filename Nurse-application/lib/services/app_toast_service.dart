import 'package:flutter/material.dart';

enum ToastType { success, warning, error, info }

class AppToast {
  static void show(
    BuildContext context,
    String message, {
    ToastType type = ToastType.info,
  }) {
    // ScaffoldMessenger is the standard way to show SnackBars in Flutter.
    // We customize it to look like a floating toast.
    
    // 1. Dismiss any existing snackbars immediately
    ScaffoldMessenger.of(context).hideCurrentSnackBar();

    // 2. Define colors and icons based on type
    Color bgColor;
    Color textColor = const Color(0xFF1A1A2E);
    IconData icon;
    Color iconColor;

    switch (type) {
      case ToastType.success:
        bgColor = const Color(0xFFE8F5E9); // Soft green
        icon = Icons.check_circle_rounded;
        iconColor = const Color(0xFF2E7D32);
        break;
      case ToastType.warning:
        bgColor = const Color(0xFFFFF3E0); // Soft amber
        icon = Icons.warning_rounded;
        iconColor = const Color(0xFFE65100);
        break;
      case ToastType.error:
        bgColor = const Color(0xFFFFEBEE); // Soft red/pink
        icon = Icons.error_rounded;
        iconColor = const Color(0xFFC62828);
        break;
      case ToastType.info:
        bgColor = const Color(0xFFE3F2FD); // Soft blue
        icon = Icons.info_rounded;
        iconColor = const Color(0xFF1565C0);
        break;
    }

    // 3. Show the customized SnackBar
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(icon, color: iconColor, size: 24),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                message,
                style: TextStyle(
                  color: textColor,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: bgColor,
        behavior: SnackBarBehavior.floating,
        elevation: 6,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 24), // Floating at bottom
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(color: iconColor.withValues(alpha: 0.1), width: 1),
        ),
        duration: const Duration(milliseconds: 2500),
      ),
    );
  }
}
