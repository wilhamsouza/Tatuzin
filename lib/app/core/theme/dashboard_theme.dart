import 'package:flutter/material.dart';

/// Kept for existing routes. Every module inherits the shared Tatuzin theme.
abstract final class DashboardTheme {
  static ThemeData of(BuildContext context) => Theme.of(context);
}
