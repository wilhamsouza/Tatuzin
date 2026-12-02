import 'package:flutter/material.dart';

/// Brand constants. Render surfaces and semantic states through theme tokens.
abstract final class AppColors {
  static const primary = Color(0xFF7C3AED);
  static const primaryLight = Color(0xFF6D28D9);
  static const primaryAccent = Color(0xFFC4B5FD);
  static const primaryDim = Color(0xFFF5F3FF);
  static const primaryBorder = Color(0xFFDDD6FE);
  static const brandInk = Color(0xFF4C1D95);

  static const surface = Color(0xFFFFFFFF);
  static const surface2 = Color(0xFFF7F7F9);
  static const surface3 = Color(0xFFF0EFF3);
  static const border = Color(0xFF8A8794);
  static const borderLight = Color(0xFFE5E3EA);
  static const text1 = Color(0xFF24212B);
  static const text2 = Color(0xFF423C50);
  static const text3 = Color(0xFF625E6F);
  static const text4 = Color(0xFF777280);

  static const darkPage = Color(0xFF141316);
  static const darkSurface = Color(0xFF1C1B1F);
  static const darkRaised = Color(0xFF27262B);
  static const darkSunken = Color(0xFF323137);
  static const darkBorder = Color(0xFF827D8C);
  static const darkBorderSoft = Color(0xFF413D48);
  static const darkText = Color(0xFFF1EEF5);
  static const darkTextMuted = Color(0xFFC8C3D0);
  static const darkBrandSurface = Color(0xFF34244F);
  static const darkBrandInk = Color(0xFFEDE9FE);
  static const darkOnPrimary = Color(0xFF251147);

  static const success = Color(0xFF15803D);
  static const warning = Color(0xFF92400E);
  static const error = Color(0xFFB91C1C);
  static const info = Color(0xFF1D4ED8);
  static const successBackground = Color(0xFFF0FDF4);
  static const warningBackground = Color(0xFFFFFBEB);
  static const errorBackground = Color(0xFFFEF2F2);
  static const infoBackground = Color(0xFFEFF6FF);
  static const salesBackground = primaryDim;
  static const stockBackground = warningBackground;
}
