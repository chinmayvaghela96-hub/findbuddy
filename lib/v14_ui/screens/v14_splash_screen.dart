// ╔══════════════════════════════════════════════════════════════════════════╗
// ║  V14 — Splash Screen                                                  ║
// ║  FGO engine warmup + shimmer loader + spring transition to Home       ║
// ║  Minimum 1.8s display — perception of quality                         ║
// ╚══════════════════════════════════════════════════════════════════════════╝

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../v13_ui/theme/design_tokens.dart';
import '../../v13_ui/painters/shimmer_painter.dart';
import '../effects/gradient_mesh_bg.dart';

class V14SplashScreen extends StatefulWidget {
  const V14SplashScreen({super.key});

  @override
  State<V14SplashScreen> createState() => _V14SplashScreenState();
}

class _V14SplashScreenState extends State<V14SplashScreen>
    with TickerProviderStateMixin {
  late final AnimationController _logoCtrl;
  late final AnimationController _textCtrl;
  late final AnimationController _shimmerCtrl;
  late final Animation<double> _logoScale;
  late final Animation<double> _logoFade;
  late final Animation<double> _textFade;
  late final Animation<Offset> _textSlide;

  @override
  void initState() {
    super.initState();

    // ── System UI ──
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.light,
      systemNavigationBarColor: Color(0xFF0A0D14),
    ));

    // ── Logo animation: scale 0.92→1.0 + fade ──
    _logoCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    _logoScale = Tween<double>(begin: 0.92, end: 1.0).animate(
      CurvedAnimation(parent: _logoCtrl, curve: Curves.easeOutCubic),
    );
    _logoFade = CurvedAnimation(
      parent: _logoCtrl,
      curve: const Interval(0.0, 0.6, curve: Curves.easeOut),
    );

    // ── Text animation: delayed fade + slide ──
    _textCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 700),
    );
    _textFade = CurvedAnimation(
      parent: _textCtrl,
      curve: Curves.easeOut,
    );
    _textSlide = Tween<Offset>(
      begin: const Offset(0, 12),
      end: Offset.zero,
    ).animate(CurvedAnimation(parent: _textCtrl, curve: Curves.easeOutCubic));

    // ── Shimmer ──
    _shimmerCtrl = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: Tok.anim.shimmerMs),
    )..repeat();

    // ── Orchestrate ──
    _logoCtrl.forward();
    Future.delayed(const Duration(milliseconds: 400), () {
      if (mounted) _textCtrl.forward();
    });

    // Navigate after minimum splash time
    Future.delayed(
      Duration(milliseconds: Tok.motion.splashMinMs),
      _navigateToHome,
    );
  }

  void _navigateToHome() {
    if (!mounted) return;
    Navigator.pushReplacementNamed(context, '/home');
  }

  @override
  void dispose() {
    _logoCtrl.dispose();
    _textCtrl.dispose();
    _shimmerCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Tok.color.base,
      body: Stack(
        children: [
          // ── Breathing gradient mesh ──
          const Positioned.fill(child: GradientMeshBg()),

          // ── Content ──
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // ── Logo mark ──
                FadeTransition(
                  opacity: _logoFade,
                  child: ScaleTransition(
                    scale: _logoScale,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // Shimmer behind logo
                        SizedBox(
                          width: 100,
                          height: 100,
                          child: AnimatedBuilder(
                            animation: _shimmerCtrl,
                            builder: (_, __) => CustomPaint(
                              painter: ShimmerPainter(
                                phase: _shimmerCtrl.value,
                              ),
                            ),
                          ),
                        ),
                        // Logo container
                        Container(
                          width: 72,
                          height: 72,
                          decoration: BoxDecoration(
                            color: Tok.color.raised,
                            borderRadius: Tok.radius.card,
                            border: Border.all(
                              color: Tok.color.border,
                              width: 0.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Tok.color.primary.withValues(alpha: 0.12),
                                blurRadius: 40,
                                spreadRadius: 8,
                              ),
                            ],
                          ),
                          child: Icon(
                            Icons.radar_rounded,
                            color: Tok.color.primary,
                            size: 32,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 28),

                // ── App name ──
                AnimatedBuilder(
                  animation: _textCtrl,
                  builder: (_, __) => Transform.translate(
                    offset: _textSlide.value,
                    child: Opacity(
                      opacity: _textFade.value,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Find My Friend',
                            style: Tok.type.displayMedium.copyWith(
                              fontWeight: FontWeight.w600,
                              letterSpacing: -0.8,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'offline spatial tracking',
                            style: Tok.type.label.copyWith(
                              color: Tok.color.textMuted,
                              letterSpacing: 2.5,
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
