// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — App Theme                                                      ║
// ║  ThemeData wired to Sora + DM Sans + JetBrains Mono                  ║
// ║  Dark-mode baseline from design tokens                                ║
// ║  Expanded: SnackBar, Dialog, BottomSheet, ScrollBehavior              ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'design_tokens.dart';

/// Build the V14 ThemeData. Call once from MaterialApp.
ThemeData buildV13Theme() {
  return ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: Tok.color.base,
    fontFamily: Tok.type.bodyFamily,

    colorScheme: ColorScheme.dark(
      primary: Tok.color.primary,
      secondary: Tok.color.aligned,
      surface: Tok.color.raised,
      error: Tok.color.danger,
      onPrimary: Tok.color.base,
      onSecondary: Tok.color.base,
      onSurface: Tok.color.textPrimary,
      onError: Tok.color.textPrimary,
    ),

    textTheme: TextTheme(
      displayLarge: Tok.type.displayLarge,
      displayMedium: Tok.type.displayMedium,
      headlineSmall: Tok.type.heading,
      bodyLarge: Tok.type.bodyLarge,
      bodyMedium: Tok.type.bodyMedium,
      labelSmall: Tok.type.label,
    ),

    appBarTheme: AppBarTheme(
      backgroundColor: Tok.color.base,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: Tok.type.heading,
      iconTheme: IconThemeData(color: Tok.color.textSecondary),
    ),

    // ── SnackBar ──
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Tok.color.raised,
      contentTextStyle: Tok.type.bodyMedium.copyWith(
        color: Tok.color.textPrimary,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: Tok.radius.button,
        side: BorderSide(color: Tok.color.border, width: 0.5),
      ),
      behavior: SnackBarBehavior.floating,
      elevation: 0,
    ),

    // ── Dialog ──
    dialogTheme: DialogThemeData(
      backgroundColor: Tok.color.raised,
      shape: RoundedRectangleBorder(
        borderRadius: Tok.radius.overlay,
        side: BorderSide(color: Tok.color.border, width: 0.5),
      ),
      elevation: 0,
      titleTextStyle: Tok.type.heading,
      contentTextStyle: Tok.type.bodyMedium.copyWith(
        color: Tok.color.textSecondary,
      ),
    ),

    // ── BottomSheet ──
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: Tok.color.raised,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topLeft: Radius.circular(20),
          topRight: Radius.circular(20),
        ),
      ),
      elevation: 0,
    ),

    // ── Input ──
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Tok.color.depressed,
      border: OutlineInputBorder(
        borderRadius: Tok.radius.input,
        borderSide: BorderSide(color: Tok.color.border, width: 0.5),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: Tok.radius.input,
        borderSide: BorderSide(color: Tok.color.border, width: 0.5),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: Tok.radius.input,
        borderSide: BorderSide(color: Tok.color.primary, width: 1.0),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: Tok.radius.input,
        borderSide: BorderSide(color: Tok.color.danger, width: 0.5),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      hintStyle: Tok.type.bodyMedium.copyWith(
        color: Tok.color.textMuted,
      ),
      labelStyle: Tok.type.bodyMedium,
    ),

    // ── Divider ──
    dividerTheme: DividerThemeData(
      color: Tok.color.border,
      thickness: 0.5,
      space: 0,
    ),

    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: _V14PageTransitionBuilder(),
      },
    ),
  );
}

/// Custom fade + vertical-slide transition — no CupertinoPageRoute jank.
class _V14PageTransitionBuilder extends PageTransitionsBuilder {
  const _V14PageTransitionBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    return FadeTransition(
      opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.03),
          end: Offset.zero,
        ).animate(CurvedAnimation(parent: animation, curve: Curves.easeOut)),
        child: child,
      ),
    );
  }
}
