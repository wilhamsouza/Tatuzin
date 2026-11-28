import 'package:flutter/material.dart';

import 'app_colors.dart';
import 'app_design_tokens.dart';

abstract final class AppTheme {
  static const primary = AppColors.primary;
  static const secondary = AppColors.primaryLight;
  static const background = AppColors.surface2;
  static const surface = AppColors.surface;
  static const onSurface = AppColors.text1;
  static const success = AppColors.success;
  static const error = AppColors.error;
  static const warning = AppColors.warning;

  static const layout = AppLayoutTokens(
    radiusSm: 8,
    radiusMd: 12,
    radiusLg: 16,
    radiusXl: 16,
    radiusSheet: 24,
    radiusPill: 999,
    space2: 4,
    space3: 6,
    space4: 8,
    space5: 10,
    space6: 12,
    space7: 14,
    space8: 16,
    space9: 18,
    space10: 20,
    space11: 24,
    pagePadding: 16,
    pagePaddingCompact: 12,
    sectionGap: 12,
    blockGap: 12,
    gridGap: 12,
    iconSm: 16,
    iconMd: 20,
    iconLg: 24,
    inputHeight: 48,
    actionHeight: 48,
    compactActionHeight: 48,
    quickActionHeight: 48,
    cardPadding: 16,
    compactCardPadding: 12,
    headerPadding: 16,
    bottomBarPadding: 12,
    sheetPadding: 16,
    shadowBlur: 12,
    shadowOffsetY: 4,
  );

  static ThemeData light() => _build(Brightness.light);
  static ThemeData dark() => _build(Brightness.dark);

  static ThemeData _build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: primary,
          brightness: brightness,
        ).copyWith(
          primary: dark ? AppColors.primaryAccent : primary,
          onPrimary: dark ? AppColors.darkOnPrimary : AppColors.surface,
          primaryContainer: dark
              ? AppColors.darkBrandSurface
              : AppColors.primaryDim,
          onPrimaryContainer: dark
              ? AppColors.darkBrandInk
              : AppColors.brandInk,
          secondary: dark ? AppColors.primaryAccent : secondary,
          onSecondary: dark ? AppColors.darkOnPrimary : AppColors.surface,
          secondaryContainer: dark
              ? AppColors.darkBrandSurface
              : AppColors.primaryDim,
          onSecondaryContainer: dark
              ? AppColors.darkBrandInk
              : AppColors.brandInk,
          surface: dark ? AppColors.darkSurface : surface,
          onSurface: dark ? AppColors.darkText : onSurface,
          onSurfaceVariant: dark ? AppColors.darkTextMuted : AppColors.text3,
          surfaceContainerLowest: dark ? AppColors.darkPage : surface,
          surfaceContainerLow: dark
              ? AppColors.darkSurface
              : AppColors.surface2,
          surfaceContainer: dark ? AppColors.darkRaised : AppColors.surface3,
          surfaceContainerHigh: dark
              ? AppColors.darkRaised
              : AppColors.surface3,
          surfaceContainerHighest: dark
              ? AppColors.darkSunken
              : AppColors.borderLight,
          outline: dark ? AppColors.darkBorder : AppColors.border,
          outlineVariant: dark
              ? AppColors.darkBorderSoft
              : AppColors.borderLight,
          error: dark ? const Color(0xFFFCA5A5) : error,
          onError: dark ? const Color(0xFF450A0A) : AppColors.surface,
          errorContainer: dark
              ? const Color(0xFF451A1A)
              : AppColors.errorBackground,
          onErrorContainer: dark
              ? const Color(0xFFFECACA)
              : const Color(0xFF991B1B),
          tertiary: dark ? const Color(0xFF86EFAC) : success,
          onTertiary: dark ? const Color(0xFF052E16) : AppColors.surface,
          tertiaryContainer: dark
              ? const Color(0xFF143322)
              : AppColors.successBackground,
          onTertiaryContainer: dark
              ? const Color(0xFFBBF7D0)
              : const Color(0xFF166534),
        );
    final brand = AppTonePalette(
      base: scheme.primary,
      onBase: scheme.onPrimary,
      surface: scheme.primaryContainer,
      onSurface: scheme.onPrimaryContainer,
      border: dark ? const Color(0xFF75618E) : AppColors.primaryBorder,
    );
    final positive = AppTonePalette(
      base: scheme.tertiary,
      onBase: scheme.onTertiary,
      surface: scheme.tertiaryContainer,
      onSurface: scheme.onTertiaryContainer,
      border: dark ? const Color(0xFF37694A) : const Color(0xFFBBF7D0),
    );
    final negative = AppTonePalette(
      base: scheme.error,
      onBase: scheme.onError,
      surface: scheme.errorContainer,
      onSurface: scheme.onErrorContainer,
      border: dark ? const Color(0xFF8C4444) : const Color(0xFFFECACA),
    );
    final warning = AppTonePalette(
      base: dark ? const Color(0xFFFCD34D) : AppColors.warning,
      onBase: dark ? const Color(0xFF422006) : AppColors.surface,
      surface: dark ? const Color(0xFF3A2B12) : AppColors.warningBackground,
      onSurface: dark ? const Color(0xFFFDE68A) : AppColors.warning,
      border: dark ? const Color(0xFF846426) : const Color(0xFFFDE68A),
    );
    final info = AppTonePalette(
      base: dark ? const Color(0xFF93C5FD) : AppColors.info,
      onBase: dark ? const Color(0xFF172554) : AppColors.surface,
      surface: dark ? const Color(0xFF1B2A43) : AppColors.infoBackground,
      onSurface: dark ? const Color(0xFFBFDBFE) : AppColors.info,
      border: dark ? const Color(0xFF435F87) : const Color(0xFFBFDBFE),
    );
    final colors = AppColorTokens(
      pageBackground: dark ? AppColors.darkPage : background,
      cardBackground: scheme.surface,
      sectionBackground: scheme.surfaceContainerLow,
      raisedBackground: scheme.surfaceContainerHigh,
      sunkenBackground: scheme.surfaceContainerHighest,
      overlay: scheme.scrim.withValues(alpha: 0.54),
      outlineSoft: scheme.outlineVariant,
      outlineStrong: scheme.outline,
      shadowSoft: scheme.shadow.withValues(alpha: dark ? 0.24 : 0.06),
      brand: brand,
      info: info,
      success: positive,
      warning: warning,
      danger: negative,
      sales: brand,
      cashflowPositive: positive,
      cashflowNegative: negative,
      stockLow: warning,
      interactive: AppTonePalette(
        base: scheme.primary,
        onBase: scheme.onPrimary,
        surface: scheme.surfaceContainerLow,
        onSurface: scheme.onSurfaceVariant,
        border: scheme.outlineVariant,
      ),
      disabled: AppTonePalette(
        base: scheme.surfaceContainerHighest,
        onBase: scheme.onSurfaceVariant,
        surface: scheme.surfaceContainerHighest,
        onSurface: scheme.onSurfaceVariant,
        border: scheme.outlineVariant,
      ),
      selection: brand,
    );
    final base = ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: 'NotoSans',
      scaffoldBackgroundColor: colors.pageBackground,
      extensions: [colors, layout],
    );
    final text = base.textTheme.copyWith(
      headlineSmall: base.textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleLarge: base.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleSmall: base.textTheme.titleSmall?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      bodySmall: base.textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
        height: 1.4,
      ),
      labelLarge: base.textTheme.labelLarge?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(layout.radiusMd),
    );
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(layout.radiusMd),
      borderSide: BorderSide(color: scheme.outline),
    );
    final actionStyle = ButtonStyle(
      minimumSize: WidgetStatePropertyAll(Size(0, layout.actionHeight)),
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(
          horizontal: layout.space8,
          vertical: layout.space6,
        ),
      ),
      shape: WidgetStatePropertyAll(shape),
      textStyle: WidgetStatePropertyAll(text.labelLarge),
      iconSize: WidgetStatePropertyAll(layout.iconMd),
      elevation: const WidgetStatePropertyAll(0),
    );
    return base.copyWith(
      textTheme: text,
      iconTheme: IconThemeData(
        size: layout.iconMd,
        color: scheme.onSurfaceVariant,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: colors.pageBackground,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: text.titleLarge?.copyWith(color: scheme.onSurface),
      ),
      cardTheme: CardThemeData(
        color: colors.cardBackground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(layout.radiusLg),
          side: BorderSide(color: colors.outlineSoft),
        ),
      ),
      dividerTheme: DividerThemeData(
        color: colors.outlineSoft,
        thickness: 1,
        space: 1,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: colors.cardBackground,
        contentPadding: EdgeInsets.symmetric(
          horizontal: layout.space6,
          vertical: layout.space6,
        ),
        hintStyle: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        labelStyle: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
        prefixIconColor: scheme.onSurfaceVariant,
        suffixIconColor: scheme.onSurfaceVariant,
        border: border,
        enabledBorder: border,
        disabledBorder: border,
        focusedBorder: border.copyWith(
          borderSide: BorderSide(color: scheme.primary, width: 2),
        ),
        errorBorder: border.copyWith(
          borderSide: BorderSide(color: scheme.error),
        ),
        focusedErrorBorder: border.copyWith(
          borderSide: BorderSide(color: scheme.error, width: 2),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: actionStyle.copyWith(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? colors.disabled.surface
                : scheme.primary,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? colors.disabled.onSurface
                : scheme.onPrimary,
          ),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: actionStyle.copyWith(
          backgroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? colors.disabled.surface
                : scheme.primary,
          ),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.disabled)
                ? colors.disabled.onSurface
                : scheme.onPrimary,
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(style: actionStyle),
      textButtonTheme: TextButtonThemeData(style: actionStyle),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          minimumSize: const Size(48, 48),
          iconSize: layout.iconMd,
        ),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        backgroundColor: scheme.primary,
        foregroundColor: scheme.onPrimary,
        elevation: 2,
        shape: shape,
      ),
      chipTheme: base.chipTheme.copyWith(
        backgroundColor: colors.cardBackground,
        selectedColor: brand.surface,
        secondarySelectedColor: brand.surface,
        checkmarkColor: brand.onSurface,
        labelStyle: text.labelMedium?.copyWith(color: scheme.onSurface),
        secondaryLabelStyle: text.labelMedium?.copyWith(color: brand.onSurface),
        side: BorderSide(color: scheme.outline),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(layout.radiusPill),
        ),
        padding: EdgeInsets.symmetric(
          horizontal: layout.space4,
          vertical: layout.space2,
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: colors.cardBackground,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(layout.radiusLg),
        ),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: colors.cardBackground,
        surfaceTintColor: Colors.transparent,
        modalBarrierColor: colors.overlay,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(layout.radiusSheet),
          ),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: scheme.inverseSurface,
        contentTextStyle: text.bodyMedium?.copyWith(
          color: scheme.onInverseSurface,
        ),
        actionTextColor: scheme.inversePrimary,
        shape: shape,
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: colors.cardBackground,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        indicatorColor: brand.surface,
        iconTheme: WidgetStateProperty.resolveWith(
          (states) => IconThemeData(
            size: layout.iconLg,
            color: states.contains(WidgetState.selected)
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
        labelTextStyle: WidgetStatePropertyAll(text.labelSmall),
      ),
      navigationRailTheme: NavigationRailThemeData(
        backgroundColor: colors.cardBackground,
        indicatorColor: brand.surface,
        selectedIconTheme: IconThemeData(
          color: scheme.primary,
          size: layout.iconLg,
        ),
        unselectedIconTheme: IconThemeData(
          color: scheme.onSurfaceVariant,
          size: layout.iconLg,
        ),
      ),
      listTileTheme: ListTileThemeData(
        iconColor: scheme.primary,
        textColor: scheme.onSurface,
        selectedColor: brand.onSurface,
        selectedTileColor: brand.surface,
        contentPadding: EdgeInsets.symmetric(horizontal: layout.space6),
        shape: shape,
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: colors.cardBackground,
        surfaceTintColor: Colors.transparent,
      ),
      bottomNavigationBarTheme: BottomNavigationBarThemeData(
        backgroundColor: colors.cardBackground,
        selectedItemColor: scheme.primary,
        unselectedItemColor: scheme.onSurfaceVariant,
        elevation: 0,
        type: BottomNavigationBarType.fixed,
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStatePropertyAll(colors.sectionBackground),
        headingTextStyle: text.titleSmall,
        dataTextStyle: text.bodyMedium,
        dataRowMinHeight: 52,
      ),
    );
  }
}
