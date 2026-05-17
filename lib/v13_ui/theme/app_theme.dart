// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V13 — App Theme                                                      ║
// ║  ThemeData wired to Sora + DM Sans + JetBrains Mono                  ║
// ║  Dark-mode baseline from design tokens                                ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'design_tokens.dart';

/// Build the V13 ThemeData. Call once from MaterialApp.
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

    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: _V13PageTransitionBuilder(),
      },
    ),
  );
}

/// Custom fade + vertical-slide transition — no CupertinoPageRoute jank.
class _V13PageTransitionBuilder extends PageTransitionsBuilder {
  const _V13PageTransitionBuilder();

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
