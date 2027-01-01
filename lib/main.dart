import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_displaymode/flutter_displaymode.dart';
import 'package:shared_preferences/shared_preferences.dart';

// ---------------------------------------------------------------------------
// Palette. Background + UI accent are fixed; the target color is the player's
// choice from settings.
// ---------------------------------------------------------------------------
const Color kBg = Color(0xFF12151A); // charcoal
const Color kFg = Color(0xFF3DF0B2); // mint (UI accent, default target color)

const List<Color> kTargetColors = [
  kFg,
  Color(0xFF2ED9FF), // cyan
  Color(0xFFFFD32A), // yellow
  Color(0xFFFFA502), // orange
  Color(0xFFFF4757), // red
  Color(0xFFFF6BD6), // magenta
  Color(0xFFF2F5F7), // white
];

// ---------------------------------------------------------------------------
// "Bold Esports" UI design system — chrome only (menus/HUD overlays). The
// gameplay arena keeps its own player-customizable colors. Display type is
// Chakra Petch italic, body is Rajdhani, numbers are JetBrains Mono (tabular).
// ---------------------------------------------------------------------------
const Color kUiBg = Color(0xFF08090E); // near-black chrome background
const Color kMint = Color(0xFF23F5C0); // primary accent (click modes)
const Color kCyan = Color(0xFF36E0FF); // secondary accent (tracking modes)
const Color kMag = Color(0xFFFF2E83); // alert / "new best"
const Color kUiText = Color(0xFFEAF6FF);
const Color kUiDim = Color(0x80DCEBF5); // ~50% dim text
const Color kOnAccent = Color(0xFF04130E); // text on a mint/cyan fill

// `track` is an em factor (letter-spacing = size * track) so spacing scales
// with the font size, matching the mockups.
TextStyle uiDisplay(double size,
        {Color color = kUiText,
        double track = 0.04,
        FontWeight weight = FontWeight.w700}) =>
    TextStyle(
        fontFamily: 'ChakraPetch',
        fontStyle: FontStyle.italic,
        fontSize: size,
        color: color,
        fontWeight: weight,
        letterSpacing: size * track);

TextStyle uiLabel(double size,
        {Color color = kUiText,
        double track = 0.14,
        FontWeight weight = FontWeight.w600}) =>
    TextStyle(
        fontFamily: 'Noto Sans CJK SC',
        fontSize: size,
        color: color,
        fontWeight: weight,
        letterSpacing: size * track);

TextStyle uiMono(double size,
        {Color color = kUiText, FontWeight weight = FontWeight.w700}) =>
    TextStyle(
        fontFamily: 'JetBrainsMono',
        fontSize: size,
        color: color,
        fontWeight: weight,
        fontFeatures: const [FontFeature.tabularFigures()]);

/// Clips a rect into a slanted/cut-corner shape (the B "tech panel" look):
/// the top edge starts [topLeft] px in, the bottom edge ends [bottomRight]
/// px short. Equal values give a parallelogram; a lone bottomRight cuts one
/// corner (used for cards).
class _AngleClip extends CustomClipper<Path> {
  const _AngleClip({this.topLeft = 0, this.bottomRight = 0});
  final double topLeft;
  final double bottomRight;
  @override
  Path getClip(Size s) => Path()
    ..moveTo(topLeft, 0)
    ..lineTo(s.width, 0)
    ..lineTo(s.width - bottomRight, s.height)
    ..lineTo(0, s.height)
    ..close();
  @override
  bool shouldReclip(_AngleClip old) =>
      old.topLeft != topLeft || old.bottomRight != bottomRight;
}

/// Tactile press feedback: a quick scale-down on tap. Wraps any tappable.
class _Pressable extends StatefulWidget {
  const _Pressable({required this.onTap, required this.child});
  final VoidCallback onTap;
  final Widget child;
  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  double _s = 1;
  void _set(double v) => setState(() => _s = v);
  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTapDown: (_) => _set(0.95),
      onTapUp: (_) {
        _set(1);
        widget.onTap();
      },
      onTapCancel: () => _set(1),
      child: AnimatedScale(
        scale: _s,
        duration: const Duration(milliseconds: 90),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// Filled, clipped, glowing CTA (PLAY / RETRY). Gradient mint→cyan by default.
class _GradientButton extends StatelessWidget {
  const _GradientButton({
    required this.label,
    required this.onTap,
    this.width = 300,
    this.height = 60,
    this.fontSize = 20,
  });
  final String label;
  final VoidCallback onTap;
  final double width, height, fontSize;

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      child: Container(
        decoration: BoxDecoration(boxShadow: [
          BoxShadow(
              color: kMint.withValues(alpha: .42),
              blurRadius: 30,
              spreadRadius: -6),
        ]),
        child: ClipPath(
          clipper: const _AngleClip(topLeft: 12, bottomRight: 12),
          child: Container(
            width: width,
            height: height,
            alignment: Alignment.center,
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                  begin: Alignment(-1, -.3),
                  end: Alignment(1, .3),
                  colors: [kMint, kCyan]),
            ),
            child: Text(label.toUpperCase(),
                style: uiDisplay(fontSize, color: kOnAccent, track: 0.28)),
          ),
        ),
      ),
    );
  }
}

/// Outlined, clipped secondary button (MENU / back actions).
class _GhostButton extends StatelessWidget {
  const _GhostButton({
    required this.label,
    required this.onTap,
    this.width = 200,
  });
  final String label;
  final VoidCallback onTap;
  final double width;

  @override
  Widget build(BuildContext context) {
    return _Pressable(
      onTap: onTap,
      child: ClipPath(
        clipper: const _AngleClip(topLeft: 10, bottomRight: 10),
        child: Container(
          width: width,
          height: 52,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: kMint.withValues(alpha: .05),
            border: Border.all(color: kMint.withValues(alpha: .32), width: 1.5),
          ),
          child: Text(label.toUpperCase(),
              style: uiDisplay(16,
                  color: kMint.withValues(alpha: .92), track: 0.2)),
        ),
      ),
    );
  }
}

/// Small clipped category tag (CLICK / TRACK).
class _Chip extends StatelessWidget {
  const _Chip(this.label, {this.color = kMint});
  final String label;
  final Color color;
  @override
  Widget build(BuildContext context) {
    return ClipPath(
      clipper: const _AngleClip(topLeft: 5, bottomRight: 5),
      child: Container(
        color: color,
        padding: const EdgeInsets.fromLTRB(9, 3, 9, 4),
        child: Text(label,
            style: uiLabel(11,
                color: kOnAccent, track: 0.18, weight: FontWeight.w700)),
      ),
    );
  }
}

/// Full-screen B backdrop: near-black with corner accent glows + scanlines.
/// Wraps every chrome screen (not the gameplay arena).
class _EsportsBackdrop extends StatelessWidget {
  const _EsportsBackdrop({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Stack(fit: StackFit.expand, children: [
        const Positioned.fill(
            child: RepaintBoundary(child: CustomPaint(painter: _BackdropPainter()))),
        child,
      ]);
}

class _BackdropPainter extends CustomPainter {
  const _BackdropPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final Rect r = Offset.zero & size;
    canvas.drawRect(r, Paint()..color = kUiBg);
    canvas.drawRect(
        r,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(1, -1),
            radius: 1.15,
            colors: [kCyan.withValues(alpha: .10), const Color(0x00000000)],
            stops: const [0, .55],
          ).createShader(r));
    canvas.drawRect(
        r,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-1, 1),
            radius: 1.15,
            colors: [kMag.withValues(alpha: .09), const Color(0x00000000)],
            stops: const [0, .55],
          ).createShader(r));
    final Paint sl = Paint()
      ..color = const Color(0xFFFFFFFF).withValues(alpha: .025)
      ..strokeWidth = 1;
    for (double y = 0; y < size.height; y += 3) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), sl);
    }
  }

  @override
  bool shouldRepaint(_BackdropPainter old) => false;
}

// Gameplay tuning.
const double kRoundSeconds = 60;
// 无畏契约手游：固定速度模式，水平灵敏度刻度 1-300（官方上限 300）。
// 标定：手游默认 TouchNoSight 实际存储值 1.22（UI 显示 122），
// 以「灵敏度 122 时，从屏幕中央滑到边缘（约短边 0.5 倍）转 180°」为基准：
//   rad / logical px = pi / (0.5 * shortestSide * sens / 122)
// 与手游社区通用的「滑到屏幕边缘刚好半周」验证法一致。
const double kMobileSensDefault = 122.0;
const double kMobileSensMax = 300.0;
const double kMobilePxPerTurn180 = 0.5;  // 中央→边缘的屏高比例
// 手游陀螺仪默认 GyroNoSight 存储 0.96（UI 显示 96），96 = 1:1 自然倾斜。
const double kMobileGyroDefault = 96.0;
const int kMaxTargets = 3;
const int kBardCount = 4; // BARDPILL: four small spheres on one wall
const double kGrowTime = 0.1;

// 3D tuning.
const double kCubeHalf = 0.5; // target cube half-extent (world units)
const double kBardR = 0.3; // BARDPILL sphere radius (world units) — small
const double kWiggleY = 0.0; // WIGGLE head height: eye level (screen center)
const double kLookSens = 0.0042; // radians per logical pixel of swipe
const double kPitchLimit = 1.1; // radians

// Gyro aim modes (AppSettings.gyroMode), the same set mobile shooters offer.
const int kGyroOff = 0;
const int kGyroAlways = 1;
const int kGyroWhileFiring = 2;
const double kNearPlane = 0.2;
// Bot target sizes/room are now tunable per scenario; see kTuneParams.

// The room: a large cube the player stands inside, eye at the origin,
// centered on the front wall. Targets spawn against the opposite wall.
const double kRoomHalfW = 7; // x in [-7, 7]
const double kRoomFloor = -1.7; // eye height 1.7 above the floor
const double kRoomCeil = 6.3;
const double kRoomFront = -1; // wall right behind the player
const double kRoomBack = 14; // target wall
// FLOAT 360 uses a room centered on the player so the sphere can orbit.
const double kFloatHalfD = 7.5; // room depth +/- around the player

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Android keeps apps at 60Hz unless they explicitly request a faster
  // display mode; ask for the highest the panel supports (90/120/144Hz).
  // No-op on iOS, where ProMotion is unlocked via Info.plist instead.
  if (Platform.isAndroid) {
    try {
      await FlutterDisplayMode.setHighRefreshRate();
    } catch (_) {
      // Device doesn't support mode switching; stay at default.
    }
  }
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const AimTrainerApp());
}

class AimTrainerApp extends StatelessWidget {
  const AimTrainerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '瞄准排位',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: kUiBg,
        colorScheme: const ColorScheme.dark(
          primary: kMint,
          secondary: kCyan,
          surface: kUiBg,
        ),
      ),
      home: const HomeFlow(),
    );
  }
}

// ---------------------------------------------------------------------------
// Screen flow: menu <-> settings, menu -> playing -> results
// ---------------------------------------------------------------------------
enum _Screen {
  menu,
  play,
  tuning,
  profile,
  ranks,
  settings,
  settingsCrosshair,
  settingsColors,
  settingsGeneral,
  hudEdit,
  playing,
  results,
}

const List<String> kScenarios = [
  '方块点击',
  '360°漫游',
  '横移反应',
  '一墙四靶',
  '360°瞬移',
  '微动追踪',
  '移动方块',
  '走位对枪',
  '三轨切换',
];

const List<String> kScenarioDesc = [
  '在远墙静态方块间甩枪切换，纯目标切换、精度与点击时机。',
  '追踪绕你 360° 缓慢漂移的球体，练平滑跟枪与移动预判。',
  '追踪左右变向、前后逼近的机器人，高压下练反应跟枪。',
  '快速点掉单面墙上的四个小球，练单发精度与目标快速切换。',
  '追踪瞬间跳向新方位的球体——无限加速度、零缓动，极限反应 360° 跟枪。',
  '准星咬住头部高度小球在极小范围内的抖动——慢速微调、频繁变向，练精密追踪。',
  '点掉远墙二维漂移的小方块，预判移动轨迹后点击。',
  '自己同时移动并对决横移机器人，用左摇杆绕圈保持角度——走位追踪。',
  '三条不同高度的胶囊左右滑动，按住开火打掉一条再切换——伤害累积不丢失。',
];

// ---------------------------------------------------------------------------
// Bot tuning parameters. Each is a live, persisted slider grouped by scenario
// (1 = FLOAT 360, 2 = REACTIVE). Dial them in the Tuning menu, then read the
// values back here to bake in a final default.
// ---------------------------------------------------------------------------
class TuneParam {
  const TuneParam(
      this.scenario, this.key, this.label, this.min, this.max, this.def);
  final int scenario;
  final String key;
  final String label;
  final double min;
  final double max;
  final double def;
}

const List<TuneParam> kTuneParams = [
  // FLOAT 360
  TuneParam(1, 'fl_orbit', '环绕速度', 0.5, 4.0, 1.4),
  TuneParam(1, 'fl_vert', '垂直速度', 0.0, 1.5, 0.65),
  TuneParam(1, 'fl_depth', '纵深速度', 0.0, 4.0, 2.6),
  TuneParam(1, 'fl_chmin', '变向间隔(秒)', 0.1, 2.0, 0.15),
  TuneParam(1, 'fl_chrange', '变向浮动(秒)', 0.0, 2.0, 0.65),
  TuneParam(1, 'fl_accel', '加速度', 0.5, 10.0, 4.3),
  TuneParam(1, 'fl_size', '目标大小', 0.1, 0.7, 0.33),
  TuneParam(1, 'fl_distmin', '最小距离', 2.0, 8.0, 6.0),
  TuneParam(1, 'fl_distmax', '最大距离', 2.0, 8.0, 6.0),
  // REACTIVE
  TuneParam(2, 're_strafe', '横移速度', 1.0, 12.0, 8.6),
  TuneParam(2, 're_depth', '纵深速度', 0.0, 8.0, 6.4),
  TuneParam(2, 're_chmin', '变向间隔(秒)', 0.05, 1.5, 0.22),
  TuneParam(2, 're_chrange', '变向浮动(秒)', 0.0, 2.0, 0.35),
  TuneParam(2, 're_accel', '加速度', 1.0, 15.0, 6.9),
  TuneParam(2, 're_size', '目标半径', 0.1, 0.6, 0.4),
  TuneParam(2, 're_height', '目标高度', 0.4, 2.5, 1.25),
  TuneParam(2, 're_room', '场地大小', 6.0, 24.0, 14.0),
  TuneParam(2, 're_distmin', '最小距离', 2.0, 14.0, 4.0),
  TuneParam(2, 're_distmax', '最大距离', 2.0, 18.0, 9.0),
  // REFLEX 360 — FLOAT's orbit model but with infinite acceleration (no accel
  // param: velocity snaps instantly). Target size defaults 10% above FLOAT's
  // 0.33. Snappier change cadence makes it juke more often.
  TuneParam(4, 'rx_orbit', '环绕速度', 0.5, 5.0, 0.7),
  TuneParam(4, 'rx_vert', '垂直速度', 0.0, 1.5, 0.52),
  TuneParam(4, 'rx_depth', '纵深速度', 0.0, 4.0, 1.4),
  TuneParam(4, 'rx_chmin', '变向间隔(秒)', 0.05, 2.0, 0.36),
  TuneParam(4, 'rx_chrange', '变向浮动(秒)', 0.0, 2.0, 0.22),
  TuneParam(4, 'rx_size', '目标大小', 0.1, 0.7, 0.35),
  TuneParam(4, 'rx_distmin', '最小距离', 2.0, 8.0, 7.0),
  TuneParam(4, 'rx_distmax', '最大距离', 2.0, 8.0, 7.0),
  // WIGGLE — a small sphere that jitters within a tiny 2D area at a fixed
  // distance (head-height), both axes wiggling independently. All sizing and
  // movement values are tunable here.
  TuneParam(5, 'wg_speed', '速度', 0.1, 4.0, 1.0),
  TuneParam(5, 'wg_amp', '范围', 0.1, 3.0, 1.02),
  TuneParam(5, 'wg_chmin', '变向间隔(秒)', 0.05, 1.0, 0.3),
  TuneParam(5, 'wg_chrange', '变向浮动(秒)', 0.0, 1.0, 0.33),
  TuneParam(5, 'wg_accel', '加速度', 1.0, 20.0, 7.0),
  TuneParam(5, 'wg_size', '目标大小', 0.1, 0.6, 0.17),
  TuneParam(5, 'wg_dist', '距离', 3.0, 10.0, 6.0),
  // DYNAMIC — small cubes drifting in 2D across the far wall, click to pop.
  // CUBE COUNT is a slider (rounded to a whole number when used).
  TuneParam(6, 'dc_count', '方块数量', 1.0, 8.0, 4.0),
  TuneParam(6, 'dc_size', '方块大小', 0.1, 1.0, 0.35),
  TuneParam(6, 'dc_speed', '速度', 0.0, 8.0, 2.5),
  TuneParam(6, 'dc_accel', '加速度', 0.5, 15.0, 4.0),
  TuneParam(6, 'dc_chmin', '变向间隔(秒)', 0.1, 3.0, 0.6),
  TuneParam(6, 'dc_chrange', '变向浮动(秒)', 0.0, 3.0, 0.9),
  // STRAFE — REACTIVE's orbiting pill, but the player moves too. The bot keys
  // deliberately mirror the re_* names so _bp() can resolve either set from
  // one implementation; the mv_p* keys are the player's own movement.
  TuneParam(7, 'mv_pspeed', '玩家速度', 1.0, 10.0, 7.5),
  TuneParam(7, 'mv_paccel', '玩家加速', 1.0, 20.0, 15.0),
  TuneParam(7, 'mv_bound', '移动半径', 1.0, 8.0, 3.7),
  TuneParam(7, 'mv_strafe', '机器人横移速度', 1.0, 12.0, 8.6),
  TuneParam(7, 'mv_depth', '机器人纵深速度', 0.0, 8.0, 5.0),
  TuneParam(7, 'mv_chmin', '变向间隔(秒)', 0.05, 1.5, 0.22),
  TuneParam(7, 'mv_chrange', '变向浮动(秒)', 0.0, 2.0, 0.35),
  TuneParam(7, 'mv_accel', '机器人加速度', 1.0, 15.0, 6.9),
  TuneParam(7, 'mv_size', '目标半径', 0.1, 0.6, 0.4),
  TuneParam(7, 'mv_height', '目标高度', 0.4, 2.5, 1.25),
  TuneParam(7, 'mv_room', '场地大小', 6.0, 24.0, 14.0),
  TuneParam(7, 'mv_distmin', '最小距离(≥边界)', 2.0, 14.0, 6.0),
  TuneParam(7, 'mv_distmax', '最大距离', 2.0, 18.0, 9.0),
  // SWITCH — three capsules at three elevations, each sliding left/right on
  // its own erratic schedule. Sizing defaults keep the lanes visually
  // separated and the bottom pill off the floor (kRoomFloor = -1.7):
  // spread + height + size = 1.2 + 0.28 + 0.22 = 1.7 exactly.
  TuneParam(8, 'sw_speed', '横移速度', 1.0, 14.0, 5.0),
  TuneParam(8, 'sw_accel', '加速度', 1.0, 20.0, 5.9),
  TuneParam(8, 'sw_chmin', '变向间隔(秒)', 0.05, 1.5, 0.17),
  TuneParam(8, 'sw_chrange', '变向浮动(秒)', 0.0, 2.0, 0.3),
  TuneParam(8, 'sw_size', '目标半径', 0.1, 0.6, 0.26),
  TuneParam(8, 'sw_height', '目标高度', 0.15, 1.0, 0.54),
  TuneParam(8, 'sw_dist', '距离', 4.0, 14.0, 7.5),
  TuneParam(8, 'sw_spread', '轨道间距', 0.4, 6.0, 4.0),
  TuneParam(8, 'sw_width', '移动宽度', 1.0, 7.0, 4.0),
  TuneParam(8, 'sw_kill', '击破时间(秒)', 0.2, 3.0, 0.4),
  TuneParam(8, 'sw_respawn', '重生时间(秒)', 0.2, 3.0, 1.0),
];

final Map<String, double> kTuneDefaults = {
  for (final TuneParam p in kTuneParams) p.key: p.def
};

/// A scenario's score only counts toward rank/best when its bot tuning is left
/// at the defaults. Modes with no tunable params (CUBES, BARDPILL) are always
/// ranked, since the loop finds nothing to compare.
bool tuningIsDefault(int scenario, Map<String, double> tune) {
  for (final TuneParam p in kTuneParams) {
    if (p.scenario != scenario) continue;
    if (((tune[p.key] ?? p.def) - p.def).abs() > 1e-6) return false;
  }
  return true;
}

const List<Color> kBorderColors = [Color(0xFF000000), ...kTargetColors];

// Arena (trainer) background choices — menu UI keeps its own fixed theme.
const List<Color> kBgColors = [
  kBg, // charcoal
  Color(0xFF0A0E1A), // midnight navy
  Color(0xFF000000), // black
  Color(0xFF14091F), // deep purple
  Color(0xFF14100B), // dark umber
  Color(0xFF0C1208), // olive black
  Color(0xFFF3EFE6), // paper (light)
];

// Default trainer palette: black arena, red targets, white accents.
const Color kDefaultArenaBg = Color(0xFF000000);
const Color kDefaultTarget = Color(0xFFFF4757);
const Color kDefaultAccent = Color(0xFFFFFFFF);

class AppSettings {
  Color targetColor = kDefaultTarget;
  Color arenaBg = kDefaultArenaBg; // trainer background
  Color arenaAccent = kDefaultAccent; // trainer grid/HUD accent
  Color crosshairColor = kDefaultAccent;
  double crosshairScale = 1.0; // overall multiplier on the whole crosshair
  double crosshairDot = 2.2; // center dot radius (px); 0 removes it
  double crosshairLength = 10; // length of the 4 lines (px); 0 removes them
  double crosshairWidth = 2.5; // stroke width of the 4 lines (px)
  double crosshairBorder = 0; // outline thickness (px); 0 removes it
  Color crosshairBorderColor = const Color(0xFF000000);
  double sensitivity = kMobileSensDefault; // 无畏契约手游水平灵敏度 1-300
  double fov = 50; // degrees across the screen's shortest side
  bool endlessMode = false; // 无限时间练习模式（不计排位）

  // Gyro aim. Sensitivity 1.0 is "natural": turning the phone 30° turns the
  // camera 30°.
  int gyroMode = kGyroOff;
  double gyroSensX = kMobileGyroDefault;
  double gyroSensY = kMobileGyroDefault;
  bool gyroInvertX = false;
  bool gyroInvertY = false;

  // HUD layout. Negative coords mean "default position" (bottom-right).
  double fireX = -1; // normalized 0..1 center of the FIRE button
  double fireY = -1;
  double fireScale = 1.0;
  double fireOpacity = 1.0;
  double stickX = -1; // normalized 0..1 center of the movement stick
  double stickY = -1;
  double stickScale = 1.0;
  double stickOpacity = 1.0;

  bool showFps = false;
  double volume = 1.0; // master SFX volume, 0..1
  int fpsLimit = 0; // frame cap in Hz; 0 = uncapped (native refresh)

  // Live bot-tuning values, keyed by TuneParam.key.
  final Map<String, double> tune = Map<String, double>.from(kTuneDefaults);

  double tv(String key) => tune[key] ?? kTuneDefaults[key]!;

  Future<void> load() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    targetColor =
        Color(prefs.getInt('target_color') ?? kDefaultTarget.toARGB32());
    arenaBg = Color(prefs.getInt('arena_bg') ?? kDefaultArenaBg.toARGB32());
    arenaAccent =
        Color(prefs.getInt('arena_accent') ?? kDefaultAccent.toARGB32());
    crosshairColor =
        Color(prefs.getInt('crosshair_color') ?? kDefaultAccent.toARGB32());
    crosshairScale = prefs.getDouble('crosshair_scale') ?? 1.0;
    crosshairDot = prefs.getDouble('crosshair_dot') ?? 2.2;
    crosshairLength = prefs.getDouble('crosshair_length') ?? 10;
    crosshairWidth = prefs.getDouble('crosshair_width') ?? 2.5;
    crosshairBorder = prefs.getDouble('crosshair_border') ?? 0;
    crosshairBorderColor =
        Color(prefs.getInt('crosshair_border_color') ?? 0xFF000000);
    sensitivity = prefs.getDouble('sensitivity') ?? kMobileSensDefault;
    // 旧版存档是 0.4-4.8 的通用倍率；升级到手游 1-300 刻度时按等效手感迁移一次。
    final int sensVersion = prefs.getInt('sens_scale_version') ?? 1;
    if (sensVersion < 2) {
      if (sensitivity <= 6.0) {
        sensitivity = sensitivity * kMobileSensDefault;
      }
      sensitivity = sensitivity.clamp(1.0, kMobileSensMax);
    }
    fov = prefs.getDouble('fov') ?? 50;
    gyroMode = prefs.getInt('gyro_mode') ?? kGyroOff;
    gyroSensX = prefs.getDouble('gyro_sens_x') ?? kMobileGyroDefault * 2.0 / 2.0;
    gyroSensY = prefs.getDouble('gyro_sens_y') ?? kMobileGyroDefault;
    if (sensVersion < 2) {
      gyroSensX = (gyroSensX <= 10.0 ? gyroSensX * kMobileGyroDefault : gyroSensX)
          .clamp(1.0, kMobileSensMax);
      gyroSensY = (gyroSensY <= 10.0 ? gyroSensY * kMobileGyroDefault : gyroSensY)
          .clamp(1.0, kMobileSensMax);
    }
    gyroInvertX = prefs.getBool('gyro_invert_x') ?? false;
    gyroInvertY = prefs.getBool('gyro_invert_y') ?? false;
    fireX = prefs.getDouble('fire_x') ?? -1;
    fireY = prefs.getDouble('fire_y') ?? -1;
    fireScale = prefs.getDouble('fire_scale') ?? 1.0;
    fireOpacity = prefs.getDouble('fire_opacity') ?? 1.0;
    stickX = prefs.getDouble('stick_x') ?? -1;
    stickY = prefs.getDouble('stick_y') ?? -1;
    stickScale = prefs.getDouble('stick_scale') ?? 1.0;
    stickOpacity = prefs.getDouble('stick_opacity') ?? 1.0;
    showFps = prefs.getBool('show_fps') ?? false;
    volume = prefs.getDouble('volume') ?? 1.0;
    fpsLimit = prefs.getInt('fps_limit') ?? 0;
    for (final TuneParam p in kTuneParams) {
      tune[p.key] = prefs.getDouble('tune_${p.key}') ?? p.def;
    }
  }

  Future<void> save() async {
    final SharedPreferences prefs = await SharedPreferences.getInstance();
    await prefs.setInt('target_color', targetColor.toARGB32());
    await prefs.setInt('arena_bg', arenaBg.toARGB32());
    await prefs.setInt('arena_accent', arenaAccent.toARGB32());
    await prefs.setInt('crosshair_color', crosshairColor.toARGB32());
    await prefs.setDouble('crosshair_scale', crosshairScale);
    await prefs.setDouble('crosshair_dot', crosshairDot);
    await prefs.setDouble('crosshair_length', crosshairLength);
    await prefs.setDouble('crosshair_width', crosshairWidth);
    await prefs.setDouble('crosshair_border', crosshairBorder);
    await prefs.setInt(
        'crosshair_border_color', crosshairBorderColor.toARGB32());
    await prefs.setDouble('sensitivity', sensitivity);
    await prefs.setInt('sens_scale_version', 2);
    await prefs.setDouble('fov', fov);
    await prefs.setInt('gyro_mode', gyroMode);
    await prefs.setDouble('gyro_sens_x', gyroSensX);
    await prefs.setDouble('gyro_sens_y', gyroSensY);
    await prefs.setBool('gyro_invert_x', gyroInvertX);
    await prefs.setBool('gyro_invert_y', gyroInvertY);
    await prefs.setDouble('fire_x', fireX);
    await prefs.setDouble('fire_y', fireY);
    await prefs.setDouble('fire_scale', fireScale);
    await prefs.setDouble('fire_opacity', fireOpacity);
    await prefs.setDouble('stick_x', stickX);
    await prefs.setDouble('stick_y', stickY);
    await prefs.setDouble('stick_scale', stickScale);
    await prefs.setDouble('stick_opacity', stickOpacity);
    await prefs.setBool('show_fps', showFps);
    await prefs.setDouble('volume', volume);
    await prefs.setInt('fps_limit', fpsLimit);
    for (final TuneParam p in kTuneParams) {
      await prefs.setDouble('tune_${p.key}', tv(p.key));
    }
  }
}

/// Shared crosshair renderer used by the game HUD and the settings preview.
/// Border is drawn first as a fatter pass underneath the main color.
void drawCrosshair(Canvas canvas, Offset center, AppSettings s) {
  final double sc = s.crosshairScale;
  final double gap = 6 * sc;
  final double thick = s.crosshairWidth * sc;
  final double len = s.crosshairLength * sc;
  final double dotR = s.crosshairDot * sc;
  final double bw = s.crosshairBorder * sc;

  if (len > 0.1) {
    final Paint stroke = Paint()
      ..color = s.crosshairColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = thick;
    final Paint border = Paint()
      ..color = s.crosshairBorderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = thick + 2 * bw;
    for (final (double dx, double dy) in [
      (1.0, 0.0),
      (-1.0, 0.0),
      (0.0, 1.0),
      (0.0, -1.0)
    ]) {
      final Offset dir = Offset(dx, dy);
      if (bw > 0.05) {
        canvas.drawLine(center + dir * (gap - bw),
            center + dir * (gap + len + bw), border);
      }
      canvas.drawLine(center + dir * gap, center + dir * (gap + len), stroke);
    }
  }
  if (dotR > 0.1) {
    if (bw > 0.05) {
      canvas.drawCircle(center, dotR + bw, Paint()..color = s.crosshairBorderColor);
    }
    canvas.drawCircle(center, dotR, Paint()..color = s.crosshairColor);
  }
}

/// Neutral fire button: plain gray ring and face with a bullet glyph.
/// Deliberately colorless and static — no accent tint, no press lighting.
void drawFireButton(Canvas canvas, Offset c, double r, double op) {
  final Paint face = Paint()
    ..color = const Color(0xFF54595F).withValues(alpha: 0.30 * op);
  final Paint ring = Paint()
    ..color = const Color(0xFF9AA0A6).withValues(alpha: 0.9 * op)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final Paint glyph = Paint()
    ..color = const Color(0xFFC2C7CD).withValues(alpha: op);
  canvas.drawCircle(c, r, face);
  canvas.drawCircle(c, r, ring);
  // Cartridge pointing up: ogive tip, straight body, slightly wider rim.
  final double h = r * 1.05, w = r * 0.42;
  final Path bullet = Path()
    ..moveTo(c.dx - w / 2, c.dy - h * 0.02)
    ..quadraticBezierTo(c.dx - w / 2, c.dy - h * 0.36, c.dx, c.dy - h * 0.5)
    ..quadraticBezierTo(
        c.dx + w / 2, c.dy - h * 0.36, c.dx + w / 2, c.dy - h * 0.02)
    ..lineTo(c.dx + w / 2, c.dy + h * 0.26)
    ..lineTo(c.dx - w / 2, c.dy + h * 0.26)
    ..close();
  canvas.drawPath(bullet, glyph);
  canvas.drawRect(
    Rect.fromLTRB(
        c.dx - w * 0.66, c.dy + h * 0.32, c.dx + w * 0.66, c.dy + h * 0.44),
    glyph,
  );
}

/// Movement stick: outer ring for the travel area, filled thumb at the current
/// input. Same deliberately colorless gray language as the fire button.
void drawMoveStick(Canvas canvas, Offset base, Offset thumb, double r,
    double op) {
  final Paint face = Paint()
    ..color = const Color(0xFF54595F).withValues(alpha: 0.22 * op);
  final Paint ring = Paint()
    ..color = const Color(0xFF9AA0A6).withValues(alpha: 0.75 * op)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2;
  final Paint knob = Paint()
    ..color = const Color(0xFFC2C7CD).withValues(alpha: 0.85 * op);
  final Paint knobRing = Paint()
    ..color = const Color(0xFF54595F).withValues(alpha: 0.9 * op)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  canvas.drawCircle(base, r, face);
  canvas.drawCircle(base, r, ring);
  final double kr = r * 0.42;
  canvas.drawCircle(thumb, kr, knob);
  canvas.drawCircle(thumb, kr, knobRing);
}

// Per-scenario score multiplier, indexed by scenario. Tracking modes
// (full-auto) are scaled so a Celestial-tier run (~60% uptime, full round)
// lands on the same ~400 as a Celestial CUBES run. BARDPILL is a click mode
// like CUBES, so it shares the 1.0 ladder. REFLEX 360 is full-auto tracking
// like FLOAT/REACTIVE, so it shares the 1.43 scale. WIGGLE is also full-auto
// tracking → 1.43. DYNAMIC is a click mode like CUBES → 1.0. See kRanks.
const List<double> kScoreScale = [
  1.0,
  1.43,
  1.43,
  1.0,
  1.43,
  1.43,
  1.0,
  1.43, // STRAFE: full-auto tracking like REACTIVE
  1.43, // SWITCH: full-auto tracking, scored per landed autofire tick
];

class RoundStats {
  int hits = 0;
  int misses = 0;
  double sumKillMs = 0;
  double scoreScale = 1.0; // set from kScoreScale at round start

  double get accuracy => hits + misses == 0 ? 0 : hits / (hits + misses);
  double get avgKillMs => hits == 0 ? 0 : sumKillMs / hits;

  /// Score formula: hits weighted by the square root of accuracy, then
  /// normalized per scenario so all modes share one rank ladder.
  int get score => (hits * math.sqrt(accuracy) * scoreScale).round();
}

// ---------------------------------------------------------------------------
// Rank ladder. Thresholds are on the hits*sqrt(accuracy) score.
// ---------------------------------------------------------------------------
class Rank {
  const Rank(this.name, this.threshold, this.color, this.blurb);

  final String name;
  final int threshold;
  final Color color;
  final String blurb;
}

const List<Rank> kRanks = [
  Rank('青铜', 20, Color(0xFFCD7F32),
      '刚起步，这个阶段准全靠信仰。'),
  Rank('白银', 40, Color(0xFFC8CDD4),
      '总能打中几个……路还很长。'),
  Rank('黄金', 62, Color(0xFFFFD24A),
      '普通手机玩家水平，能用而已。'),
  Rank('铂金', 88, Color(0xFF5CE1E6),
      '略高于平均，真正的练习从这里开始。'),
  Rank('钻石', 118, Color(0xFFB9E8FF),
      '不错，但离「强」还差几个段位。'),
  Rank('翡翠', 152, Color(0xFF2ECC71),
      '坚持训练已有回报，跻身前 10%。'),
  Rank('红宝石', 190, Color(0xFFE0356F),
      '半竞技水准，甩枪与跟枪已成本能。'),
  Rank('大师', 235, Color(0xFFB57BFF),
      '精英级，满压力下仍有赛事级枪法。'),
  Rank('宗师', 290, Color(0xFFFF5C5C),
      '令人畏惧，移动端顶尖瞄准者之一。'),
  Rank('星耀', 350, Color(0xFF8FD0FF),
      '逼近人类极限，多数人无法理解的反应速度。'),
  Rank('王者', 400, Color(0xFFEFFBFF),
      '巅峰，全球屈指可数。来证明吧。'),
];

// ---------------------------------------------------------------------------
// Tamper-evident best-score storage. Each best is written with an HMAC so a
// hand-edited prefs file (e.g. on a rooted device) fails verification and is
// rejected. This stops casual save-editing; it is not proof against someone
// who reverse-engineers the app to extract the key (see notes in chat).
// ---------------------------------------------------------------------------
const String _kScoreSecret =
    'aimranked.v1.7c1f9a2e-score-integrity-do-not-change';

String _scoreSig(String scenario, int value) =>
    Hmac(sha256, utf8.encode(_kScoreSecret))
        .convert(utf8.encode('$scenario:$value'))
        .toString();

int loadSignedBest(SharedPreferences prefs, String scenario) {
  final int? v = prefs.getInt('best_$scenario');
  if (v == null) return 0;
  final String? sig = prefs.getString('best_${scenario}_sig');
  // Missing or mismatched signature => unsigned/tampered => don't trust it.
  if (sig == null || sig != _scoreSig(scenario, v)) return 0;
  return v;
}

Future<void> saveSignedBest(
    SharedPreferences prefs, String scenario, int value) async {
  await prefs.setInt('best_$scenario', value);
  await prefs.setString('best_${scenario}_sig', _scoreSig(scenario, value));
}

/// Highest rank whose threshold the score meets, or null when unranked.
Rank? rankFor(int score) {
  Rank? earned;
  for (final Rank r in kRanks) {
    if (score >= r.threshold) earned = r;
  }
  return earned;
}

/// Next rank above the score, or null at the top.
Rank? nextRankFor(int score) {
  for (final Rank r in kRanks) {
    if (score < r.threshold) return r;
  }
  return null;
}

/// Procedural rank insignia — one geometric badge per tier, drawn in the
/// rank's color. No image assets; crisp at any size.
class RankBadge extends StatelessWidget {
  const RankBadge({super.key, required this.rank, this.size = 56});

  final Rank? rank; // null renders the unranked placeholder
  final double size;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      size: Size.square(size),
      painter: _RankBadgePainter(rank),
    );
  }
}

class _RankBadgePainter extends CustomPainter {
  _RankBadgePainter(this.rank);

  final Rank? rank;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double r = size.shortestSide / 2;

    if (rank == null) {
      // Unranked: dashed circle.
      final Paint p = Paint()
        ..color = kFg.withValues(alpha: .3)
        ..style = PaintingStyle.stroke
        ..strokeWidth = math.max(1.5, r * 0.07);
      final Rect rect = Rect.fromCircle(center: c, radius: r * 0.7);
      for (int i = 0; i < 12; i++) {
        canvas.drawArc(rect, i * math.pi / 6, math.pi / 9, false, p);
      }
      return;
    }

    final Color col = rank!.color;
    final Paint fill = Paint()..color = col;
    final Paint stroke = Paint()
      ..color = col
      ..style = PaintingStyle.stroke
      ..strokeWidth = math.max(2, r * 0.13)
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    switch (kRanks.indexOf(rank!)) {
      case 0: // Bronze: one chevron
        _chevrons(canvas, c, r, 1, stroke);
      case 1: // Silver: two chevrons
        _chevrons(canvas, c, r, 2, stroke);
      case 2: // Gold: three chevrons
        _chevrons(canvas, c, r, 3, stroke);
      case 3: // Platinum: winged diamond
        _diamond(canvas, c, r * 0.82, fill, stroke);
        for (final double s in [-1, 1]) {
          final Path wing = Path()
            ..moveTo(c.dx + s * r * 0.55, c.dy + r * 0.30)
            ..lineTo(c.dx + s * r * 0.92, c.dy)
            ..lineTo(c.dx + s * r * 0.55, c.dy - r * 0.30);
          canvas.drawPath(wing, stroke);
        }
      case 4: // Diamond: classic rhombus
        _diamond(canvas, c, r, fill, stroke);
      case 5: // Emerald: emerald-cut hexagon
        _hexagon(canvas, c, r, fill, stroke);
      case 6: // Ruby: faceted gemstone
        _gem(canvas, c, r, fill, stroke);
      case 7: // Master: star
        canvas.drawPath(_star(c, r * 0.72), fill);
      case 8: // Grandmaster: star in a ring
        canvas.drawPath(_star(c, r * 0.52), fill);
        canvas.drawCircle(c, r * 0.78, stroke);
      case 9: // Astra: four-point sparkle with twin glints
        canvas.drawPath(_sparkle(c, r * 0.8), fill);
        final Paint glint = Paint()..color = col;
        canvas.drawCircle(
            c + Offset(r * 0.55, -r * 0.55), r * 0.10, glint);
        canvas.drawCircle(
            c + Offset(-r * 0.55, r * 0.55), r * 0.07, glint);
      case 10: // Celestial: radiant star in a ring
        canvas.drawPath(_star(c, r * 0.42), fill);
        canvas.drawCircle(c, r * 0.62, stroke);
        final Paint ray = Paint()
          ..color = col
          ..strokeWidth = math.max(1.5, r * 0.08)
          ..strokeCap = StrokeCap.round;
        for (int i = 0; i < 8; i++) {
          final double a = i * math.pi / 4 + math.pi / 8;
          final Offset dir = Offset(math.cos(a), math.sin(a));
          canvas.drawLine(c + dir * r * 0.74, c + dir * r * 0.95, ray);
        }
    }
  }

  /// Four-pointed twinkle: outer points on the axes, pinched waist between.
  static Path _sparkle(Offset c, double r) {
    final Path path = Path();
    for (int i = 0; i < 8; i++) {
      final double radius = i.isEven ? r : r * 0.26;
      final double a = -math.pi / 2 + i * math.pi / 4;
      final Offset p = c + Offset(math.cos(a), math.sin(a)) * radius;
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    return path..close();
  }

  static void _hexagon(
      Canvas canvas, Offset c, double r, Paint fill, Paint stroke) {
    Path hex(double k) {
      final Path p = Path();
      for (int i = 0; i < 6; i++) {
        final double a = -math.pi / 2 + i * math.pi / 3;
        final Offset v = c + Offset(math.cos(a), math.sin(a)) * r * 0.68 * k;
        if (i == 0) {
          p.moveTo(v.dx, v.dy);
        } else {
          p.lineTo(v.dx, v.dy);
        }
      }
      return p..close();
    }

    canvas.drawPath(hex(1), stroke);
    canvas.drawPath(hex(0.5), fill);
  }

  static void _gem(
      Canvas canvas, Offset c, double r, Paint fill, Paint stroke) {
    // Classic gemstone: trapezoid crown over a triangular pavilion.
    final Path gem = Path()
      ..moveTo(c.dx - r * 0.38, c.dy - r * 0.52)
      ..lineTo(c.dx + r * 0.38, c.dy - r * 0.52)
      ..lineTo(c.dx + r * 0.68, c.dy - r * 0.10)
      ..lineTo(c.dx, c.dy + r * 0.62)
      ..lineTo(c.dx - r * 0.68, c.dy - r * 0.10)
      ..close();
    canvas.drawPath(gem, fill);
    // Dark facet line separating crown from pavilion.
    final Paint facet = Paint()
      ..color = const Color(0xAA000000)
      ..strokeWidth = math.max(1.2, r * 0.07);
    canvas.drawLine(Offset(c.dx - r * 0.68, c.dy - r * 0.10),
        Offset(c.dx + r * 0.68, c.dy - r * 0.10), facet);
  }

  static void _chevrons(
      Canvas canvas, Offset c, double r, int n, Paint stroke) {
    final double step = r * 0.38;
    final double top = c.dy - (n - 1) * step / 2 - r * 0.12;
    for (int i = 0; i < n; i++) {
      final double y = top + i * step;
      final Path chevron = Path()
        ..moveTo(c.dx - r * 0.55, y + r * 0.22)
        ..lineTo(c.dx, y - r * 0.18)
        ..lineTo(c.dx + r * 0.55, y + r * 0.22);
      canvas.drawPath(chevron, stroke);
    }
  }

  static void _diamond(
      Canvas canvas, Offset c, double r, Paint fill, Paint stroke) {
    Path rhombus(double k) => Path()
      ..moveTo(c.dx, c.dy - r * 0.72 * k)
      ..lineTo(c.dx + r * 0.52 * k, c.dy)
      ..lineTo(c.dx, c.dy + r * 0.72 * k)
      ..lineTo(c.dx - r * 0.52 * k, c.dy)
      ..close();
    canvas.drawPath(rhombus(1), stroke);
    canvas.drawPath(rhombus(0.45), fill);
  }

  static Path _star(Offset c, double r) {
    final Path path = Path();
    for (int i = 0; i < 10; i++) {
      final double radius = i.isEven ? r : r * 0.42;
      final double a = -math.pi / 2 + i * math.pi / 5;
      final Offset p = c + Offset(math.cos(a), math.sin(a)) * radius;
      if (i == 0) {
        path.moveTo(p.dx, p.dy);
      } else {
        path.lineTo(p.dx, p.dy);
      }
    }
    path.close();
    return path;
  }

  @override
  bool shouldRepaint(_RankBadgePainter oldDelegate) =>
      oldDelegate.rank != rank;
}

class HomeFlow extends StatefulWidget {
  const HomeFlow({super.key});

  @override
  State<HomeFlow> createState() => _HomeFlowState();
}

class _HomeFlowState extends State<HomeFlow> {
  final AppSettings _settings = AppSettings();
  _Screen _screen = _Screen.menu;
  RoundStats? _last;
  bool _lastRanked = true; // did the finished round count toward rank/best?
  final Map<int, int> _bests = {}; // best score per scenario index
  int _scenario = 0;
  int _round = 0; // bumped to force a fresh GameScreen on restart

  int get _best => _bests[_scenario] ?? 0;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      setState(() {
        for (int i = 0; i < kScenarios.length; i++) {
          _bests[i] = loadSignedBest(prefs, kScenarios[i]);
        }
      });
    });
    _settings.load().then((_) {
      if (mounted) setState(() {});
    });
  }

  void _saveSettings() {
    setState(() {});
    _settings.save();
  }

  void _onRoundFinished(RoundStats stats) {
    final bool ranked = tuningIsDefault(_scenario, _settings.tune);
    if (ranked && stats.score > _best) {
      _bests[_scenario] = stats.score;
      SharedPreferences.getInstance().then(
          (prefs) => saveSignedBest(prefs, kScenarios[_scenario], stats.score));
    }
    setState(() {
      _last = stats;
      _lastRanked = ranked;
      _screen = _Screen.results;
    });
  }

  @override
  Widget build(BuildContext context) {
    final bool isGame = _screen == _Screen.playing;
    final Widget content = switch (_screen) {
        _Screen.menu => _MenuScreen(
            topRank: rankFor(_bests.values.fold(0, (a, b) => math.max(a, b))),
            onPlay: () => setState(() {
              _settings.endlessMode = false;
              _screen = _Screen.play;
            }),
            onEndless: () => setState(() {
              _settings.endlessMode = true;
              _screen = _Screen.play;
            }),
            onTuning: () => setState(() => _screen = _Screen.tuning),
            onProfile: () => setState(() => _screen = _Screen.profile),
            onRanks: () => setState(() => _screen = _Screen.ranks),
            onSettings: () => setState(() => _screen = _Screen.settings),
          ),
        _Screen.play => _PlayScreen(
            bests: _bests,
            endless: _settings.endlessMode,
            onPick: (i) => setState(() {
              _scenario = i;
              _round++;
              _screen = _Screen.playing;
            }),
            onBack: () => setState(() => _screen = _Screen.menu),
          ),
        _Screen.tuning => _TuningScreen(
            settings: _settings,
            onChanged: _saveSettings,
            onBack: () => setState(() => _screen = _Screen.menu),
          ),
        _Screen.profile => _ProfileScreen(
            bests: _bests,
            onBack: () => setState(() => _screen = _Screen.menu),
          ),
        _Screen.ranks => _RanksScreen(
            current: rankFor(
                _bests.values.fold(0, (a, b) => math.max(a, b))),
            onBack: () => setState(() => _screen = _Screen.menu),
          ),
        _Screen.settings => _SettingsScreen(
            onCrosshair: () =>
                setState(() => _screen = _Screen.settingsCrosshair),
            onColors: () => setState(() => _screen = _Screen.settingsColors),
            onGeneral: () => setState(() => _screen = _Screen.settingsGeneral),
            onHud: () => setState(() => _screen = _Screen.hudEdit),
            onBack: () => setState(() => _screen = _Screen.menu),
          ),
        _Screen.settingsCrosshair => _CrosshairSettingsScreen(
            settings: _settings,
            onChanged: _saveSettings,
            onBack: () => setState(() => _screen = _Screen.settings),
          ),
        _Screen.settingsColors => _ColorsSettingsScreen(
            settings: _settings,
            onChanged: _saveSettings,
            onBack: () => setState(() => _screen = _Screen.settings),
          ),
        _Screen.settingsGeneral => _GeneralSettingsScreen(
            settings: _settings,
            onChanged: _saveSettings,
            onBack: () => setState(() => _screen = _Screen.settings),
          ),
        _Screen.hudEdit => _HudEditScreen(
            settings: _settings,
            onChanged: _saveSettings,
            onBack: () => setState(() => _screen = _Screen.settings),
          ),
        _Screen.playing => GameScreen(
            key: ValueKey<int>(_round),
            settings: _settings,
            scenario: _scenario,
            onFinished: _onRoundFinished,
            onQuit: () => setState(() => _screen = _Screen.menu),
            onRestart: () => setState(() => _round++),
          ),
        _Screen.results => _ResultsScreen(
            stats: _last!,
            best: _best,
            ranked: _lastRanked,
            onReplay: () => setState(() => _screen = _Screen.playing),
            onMenu: () => setState(() => _screen = _Screen.menu),
          ),
      };
    // The arena draws its own background; every chrome screen gets the B
    // backdrop (corner glows + scanlines) and cross-fades between screens.
    return Scaffold(
      backgroundColor: isGame ? const Color(0xFF000000) : kUiBg,
      body: isGame
          ? content
          : _EsportsBackdrop(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                switchInCurve: Curves.easeOut,
                child: KeyedSubtree(key: ValueKey<_Screen>(_screen), child: content),
              ),
            ),
    );
  }
}

// ---------------------------------------------------------------------------
// Game engine — 3D room, first-person camera, plain Dart advanced by a
// Ticker. No widget rebuilds in the per-frame path.
// ---------------------------------------------------------------------------
class TargetCube {
  TargetCube(this.x, this.y, this.z, this.born);

  double x; // world-space center (mutable: DYNAMIC cubes drift across the wall)
  double y;
  final double z;
  final double born; // game clock seconds at spawn
  // DYNAMIC clicking motion state (left at 0 by the static modes).
  double vx = 0, vy = 0; // current velocity in the wall plane
  double tvx = 0, tvy = 0; // velocity the easing chases
  double retargetT = 0; // time until the next heading change
}

/// SWITCH: one of the three lanes. A vertical capsule that slides left and
/// right on its own erratic schedule and banks damage until it dies. Damage
/// is never lost, so a kill can be chipped out across several visits.
class SwitchPill {
  SwitchPill(this.lane);

  final int lane; // +1 above eye level, 0 at eye level, -1 below
  double x = 0; // world X (the only axis it moves on)
  double vx = 0; // current velocity
  double tvx = 0; // velocity the easing chases
  double retargetT = 0; // time until the next heading change
  double damage = 0; // seconds of trigger-time banked toward the kill
  double respawnT = 0; // > 0 while dead and counting down

  bool get alive => respawnT <= 0;
}

class GameEngine extends ChangeNotifier {
  GameEngine({required this.onFinished});

  final void Function(RoundStats) onFinished;
  void Function()? onHit; // fired on a landed shot (for SFX)
  void Function()? onMiss; // fired on a missed shot (for SFX)
  final math.Random _rng = math.Random();
  final List<TargetCube> targets = <TargetCube>[];

  RoundStats stats = RoundStats();
  double clock = 0; // seconds since the round began
  bool endless = false; // no 60s cutoff; practice until manual exit
  bool started = false; // round begins on the first FIRE press
  bool running = true;
  bool paused = false;
  double _autoFireT = 0; // cooldown for held-trigger fire in tracking modes
  Size arena = Size.zero;
  int scenario = 0; // index into kScenarios

  // Bot tuning values, shared from AppSettings at round start.
  Map<String, double> tune = kTuneDefaults;
  double tv(String k) => tune[k] ?? kTuneDefaults[k]!;
  double get sphereR => switch (scenario) {
        4 => tv('rx_size'),
        5 => tv('wg_size'),
        _ => tv('fl_size'),
      };
  /// STRAFE reuses REACTIVE's bot wholesale but reads its own tuning group,
  /// so every bot parameter is resolved through this prefix.
  String get _botPrefix => scenario == 7 ? 'mv' : 're';
  double _bp(String name) => tv('${_botPrefix}_$name');

  double get pillR => _bp('size');
  double get pillHalfH => _bp('height');
  double get pillYC => kRoomFloor + pillHalfH + pillR;

  /// True while the player can walk around (STRAFE only).
  bool get hasMovement => scenario == 7;

  /// Radius of the circular floor area the player is confined to.
  double get moveBound => tv('mv_bound');

  /// The bot's closest legal approach. In STRAFE the player can reach anywhere
  /// inside moveBound, so the bot is pushed out past that ring by its own
  /// radius plus a little clearance — that is what makes contact impossible.
  double get botMinDist {
    final double lo = math.min(_bp('distmin'), _bp('distmax'));
    return hasMovement ? math.max(lo, moveBound + pillR + 0.25) : lo;
  }

  double get botMaxDist =>
      math.max(math.max(_bp('distmin'), _bp('distmax')), botMinDist);
  // Static-target modes keep a fixed number of targets on the wall.
  int get _targetCount => switch (scenario) {
        3 => kBardCount,
        6 => tv('dc_count').round().clamp(1, 8),
        _ => kMaxTargets,
      };

  // REACTIVE arena geometry, rebuilt from the tunable room size at setup.
  List<List<(double, double, double)>> reactiveWalls = const [];
  List<(double, double, double, double, double, double)> reactiveRoom =
      const [];
  List<(double, double, double, double, double, double)> reactiveFloor =
      const [];
  List<(double, double, double, double, double, double)> reactiveWallGrid =
      const [];

  /// Copy tuning from settings and (re)build geometry. Call at round start.
  void applyTuning(Map<String, double> t) {
    tune = t;
    // Keep the room comfortably outside the bot's furthest push so it can
    // never clip a wall.
    final double w = math.max(_bp('room'), botMaxDist + 2);
    reactiveWalls = buildWalls(w, -w, w);
    reactiveRoom = buildRoom(w, -w, w);
    reactiveFloor = buildFloorGrid(w, -w, w, 2);
    reactiveWallGrid = buildWallGrid(w, -w, w, 2);
    // The orbiting-sphere modes (FLOAT 360 / REFLEX 360) share the sAz/sEl/
    // sDist state; seed the distance from whichever mode is active.
    sDist = scenario == 4
        ? (tv('rx_distmin') + tv('rx_distmax')) / 2
        : (tv('fl_distmin') + tv('fl_distmax')) / 2;
    rDist = ((botMinDist + botMaxDist) / 2).clamp(botMinDist, botMaxDist);
    // SWITCH: the lanes are symmetric about eye level, so the room has to be
    // at least as tall as the outermost lane reaches — otherwise the bottom
    // pill sinks through the floor once LANE SPACING is raised. At the default
    // spacing this lands exactly on the stock room, so nothing visibly moves
    // until the player actually widens the lanes.
    final double reach = switchReach;
    final double sfloor = math.min(kRoomFloor, -reach - 0.3);
    final double sceil = math.max(kRoomCeil, reach + 0.3);
    final double shalf = math.max(tv('sw_width') + 2.5, kRoomHalfW);
    final double sback = math.max(tv('sw_dist') + 2.0, 6.0);
    switchWalls = buildWalls(shalf, kRoomFront, sback,
        floor: sfloor, ceil: sceil);
    switchRoom =
        buildRoom(shalf, kRoomFront, sback, floor: sfloor, ceil: sceil);
    // Spread the three lanes out undamaged so they don't start stacked.
    final double sw = tv('sw_width');
    for (int i = 0; i < switchPills.length; i++) {
      final SwitchPill p = switchPills[i];
      p.x = (i - 1) * sw * 0.6;
      p.vx = 0;
      p.tvx = 0;
      p.retargetT = 0;
      p.damage = 0;
      p.respawnT = 0;
    }
  }

  // FLOAT 360 state: one sphere wandering around the player in spherical
  // coordinates. Velocities ease toward freshly randomized targets, so the
  // motion accelerates and decelerates gradually — built for tracking.
  double sAz = 0, sEl = 0.12, sDist = 5.5; // position
  double vAz = 0, vEl = 0, vDist = 0; // current velocity
  double tAz = 0.6, tEl = 0, tDist = 0; // velocity the easing chases
  double _retargetT = 0;
  double _lastHitClock = 0;

  // WIGGLE state: a small sphere jittering inside a tiny 2D box at a fixed
  // distance. Each axis has its own velocity and retarget timer so the motion
  // isn't diagonal-locked — it reads like a head making small adjustments.
  double wX = 0, wY = 0; // offset from box center
  double wgVx = 0, wgVy = 0; // current velocity per axis
  double wgTVx = 0, wgTVy = 0; // velocity the easing chases
  double _wgTx = 0, _wgTy = 0; // per-axis retarget timers

  double get sphereX => scenario == 5 ? wX : sDist * math.cos(sEl) * math.sin(sAz);
  double get sphereY =>
      scenario == 5 ? kWiggleY + wY : sDist * math.sin(sEl);
  double get sphereZ =>
      scenario == 5 ? tv('wg_dist') : sDist * math.cos(sEl) * math.cos(sAz);

  // SWITCH state: three pills, one per elevation, alive independently.
  final List<SwitchPill> switchPills = <SwitchPill>[
    SwitchPill(1),
    SwitchPill(0),
    SwitchPill(-1),
  ];

  // SWITCH arena geometry, rebuilt at setup because the room has to grow
  // with LANE SPACING.
  List<List<(double, double, double)>> switchWalls = const [];
  List<(double, double, double, double, double, double)> switchRoom = const [];

  /// How far the outermost lane reaches from eye level, capsule tip included.
  double get switchReach =>
      tv('sw_spread') + tv('sw_height') + tv('sw_size');

  /// World Y of a lane's capsule center. Lane 0 sits at eye level.
  double laneY(SwitchPill p) => p.lane * tv('sw_spread');

  // REACTIVE state: a pill that orbit-strafes around the centered player and
  // pushes in/out. Erratic leg lengths, snappy accel/decel.
  double rAz = 0, rDist = 7; // position (azimuth, distance)
  double rvS = 0, rvD = 0; // strafe (linear u/s) and depth velocities
  double rtS = 0, rtD = 0; // velocities the easing chases
  double _rRetargetT = 0;

  double get rpX => rDist * math.sin(rAz);
  double get rpZ => rDist * math.cos(rAz);

  // HUD layout, copied from AppSettings at round start.
  double fireXNorm = -1;
  double fireYNorm = -1;
  double fireScale = 1.0;
  double fireOpacity = 1.0;
  // Movement stick (STRAFE only), same convention as the fire button.
  double stickXNorm = -1;
  double stickYNorm = -1;
  double stickScale = 1.0;
  double stickOpacity = 1.0;
  // Where the thumb went down: the stick floats to meet it, and the base is
  // drawn there while held. Null when idle.
  Offset? stickActiveBase;

  // First-person camera, starting square at the target wall.
  double yaw = 0;
  double pitch = 0;
  double sensitivity = 1.0;
  double fov = 50; // degrees

  // Eye position. Stays at the origin for every scenario except STRAFE, which
  // lets the player walk around — see _updateMovement.
  double camX = 0, camY = 0, camZ = 0;

  // STRAFE player movement. Velocity is world-space (not view-local) so that
  // turning the camera doesn't drag your momentum around with it; only the
  // *wish* vector is rotated by yaw.
  double mvVx = 0, mvVz = 0;
  Offset moveInput = Offset.zero; // stick vector in screen axes, |v| <= 1

  void setMoveInput(Offset v) {
    if (!running || paused) return;
    final double m = v.distance;
    moveInput = m > 1 ? v / m : v;
  }

  void stopMoving() {
    moveInput = Offset.zero;
    mvVx = 0;
    mvVz = 0;
  }

  // Transient feedback timer (seconds remaining).
  double hitT = 0; // hit marker after a kill
  bool firePressed = false;

  double fps = 0; // smoothed, fed by the ticker from raw frame deltas

  double get timeLeft =>
      endless ? double.infinity : (kRoundSeconds - clock).clamp(0, kRoundSeconds).toDouble();

  double get focal =>
      arena.shortestSide * 0.5 / math.tan(fov * math.pi / 360);

  // Fire button geometry (player-adjustable via Customise HUD).
  double get fireR =>
      (arena.shortestSide * 0.115 * fireScale).clamp(28.0, 200.0);
  Offset get fireCenter {
    if (fireXNorm < 0 || fireYNorm < 0) {
      return Offset(arena.width - fireR - 26, arena.height - fireR - 30);
    }
    return Offset(
      (fireXNorm * arena.width).clamp(fireR, arena.width - fireR),
      (fireYNorm * arena.height).clamp(fireR, arena.height - fireR),
    );
  }

  bool inFireButton(Offset p) => (p - fireCenter).distance <= fireR * 1.25;

  // Movement stick geometry — defaults to the bottom-left corner.
  double get stickR =>
      (arena.shortestSide * 0.16 * stickScale).clamp(40.0, 260.0);
  Offset get stickCenter {
    if (stickXNorm < 0 || stickYNorm < 0) {
      return Offset(stickR + 26, arena.height - stickR - 30);
    }
    return Offset(
      (stickXNorm * arena.width).clamp(stickR, arena.width - stickR),
      (stickYNorm * arena.height).clamp(stickR, arena.height - stickR),
    );
  }

  bool inMoveStick(Offset p) => (p - stickCenter).distance <= stickR * 1.4;

  // Pause button (top-right corner).
  Rect get pauseRect => Rect.fromLTWH(arena.width - 62, 14, 48, 48);
  bool inPauseButton(Offset p) => pauseRect.inflate(8).contains(p);

  void look(Offset delta) {
    if (!running || paused) return;
    // 固定速度 1:1 映射：灵敏度 40 时，滑过 0.5×屏幕短边 = 180°。
    // 竖向按手游垂直灵敏度惯例取水平 0.8 倍，避免抬枪过头。
    final double px = arena.shortestSide > 0 ? arena.shortestSide : 720.0;
    final double base = math.pi / (kMobilePxPerTurn180 * px * kMobileSensDefault);
    final double s = base * sensitivity.clamp(1.0, kMobileSensMax);
    yaw += delta.dx * s;
    pitch = (pitch - delta.dy * s * 0.8).clamp(-kPitchLimit, kPitchLimit);
    notifyListeners();
  }

  /// Gyro aim: radians turned, already in camera terms (yaw right, pitch up).
  /// No repaint request — gyro samples outpace frames, and update() repaints.
  void turn(double dYaw, double dPitch) {
    if (!running || paused) return;
    yaw += dYaw;
    pitch = (pitch + dPitch).clamp(-kPitchLimit, kPitchLimit);
  }

  /// World point -> camera space (x right, y up, z forward). Translates to the
  /// eye first, so everything downstream (projection, fog, near-plane clipping)
  /// follows the camera when it moves.
  (double, double, double) toCamera(double px, double py, double pz) {
    final double dx = px - camX, dy = py - camY, dz = pz - camZ;
    final double cy = math.cos(yaw), sy = math.sin(yaw);
    final double cp = math.cos(pitch), sp = math.sin(pitch);
    final double x1 = dx * cy - dz * sy;
    final double z1 = dx * sy + dz * cy;
    final double y2 = dy * cp - z1 * sp;
    final double z2 = dy * sp + z1 * cp;
    return (x1, y2, z2);
  }

  void update(double dt) {
    if (!running || paused) return;
    if (hitT > 0) hitT -= dt;
    if (!started) {
      // Pre-round: targets are already placed and visible, just frozen.
      // Spawn them already grown (born in the past) so they stay full-size
      // through the first shot instead of collapsing to a zero-size pop-in.
      if ((scenario == 0 || scenario == 3 || scenario == 6) &&
          arena != Size.zero) {
        while (targets.length < _targetCount) {
          final TargetCube c = _spawn();
          targets.add(TargetCube(c.x, c.y, c.z, -kGrowTime));
        }
      }
      notifyListeners();
      return;
    }
    clock += dt;
    if (scenario == 1) {
      _updateFloat(dt);
    } else if (scenario == 2) {
      _updateReactive(dt);
    } else if (scenario == 4) {
      _updateReflex(dt);
    } else if (scenario == 5) {
      _updateWiggle(dt);
    } else if (scenario == 7) {
      // Move the player first, then the bot, so the bot's clamp sees this
      // frame's eye position.
      _updateMovement(dt);
      _updateReactive(dt);
    } else if (scenario == 8) {
      _updateSwitch(dt);
    } else if (arena != Size.zero) {
      // CUBES / BARDPILL / DYNAMIC: keep the wall stocked with N targets.
      if (scenario == 6) _moveDynamic(dt);
      while (targets.length < _targetCount) {
        targets.add(_spawn());
      }
    }
    // Tracking modes (FLOAT/REACTIVE/REFLEX/WIGGLE/STRAFE/SWITCH): a held
    // trigger fires full-auto. Click modes (CUBES/BARDPILL/DYNAMIC) fire one
    // shot per press.
    if ((scenario == 1 ||
            scenario == 2 ||
            scenario == 4 ||
            scenario == 5 ||
            scenario == 7 ||
            scenario == 8) &&
        firePressed) {
      _autoFireT -= dt;
      if (_autoFireT <= 0) {
        shoot();
      }
    }
    if (!endless && clock >= kRoundSeconds) {
      running = false;
      onFinished(stats);
    }
    notifyListeners();
  }

  void _updateFloat(double dt) {
    _retargetT -= dt;
    if (_retargetT <= 0) {
      _retargetT = tv('fl_chmin') + _rng.nextDouble() * tv('fl_chrange');
      tAz = (_rng.nextDouble() * 2 - 1) * tv('fl_orbit'); // rad/s
      tEl = (_rng.nextDouble() * 2 - 1) * tv('fl_vert');
      tDist = (_rng.nextDouble() * 2 - 1) * tv('fl_depth');
    }
    // Ease current velocity toward the target velocity. Punchier acceleration
    // makes the sphere lunge into headings and brake harder.
    final double k = math.min(1, dt * tv('fl_accel'));
    vAz += (tAz - vAz) * k;
    vEl += (tEl - vEl) * k;
    vDist += (tDist - vDist) * k;
    sAz += vAz * dt;
    sEl += vEl * dt;
    sDist += vDist * dt;
    // Soft bounds: clamp and send the wander target back inward.
    if (sEl > 0.55) {
      sEl = 0.55;
      tEl = -tEl.abs();
    } else if (sEl < -0.15) {
      sEl = -0.15;
      tEl = tEl.abs();
    }
    final double dlo = math.min(tv('fl_distmin'), tv('fl_distmax'));
    final double dhi = math.max(tv('fl_distmin'), tv('fl_distmax'));
    if (sDist > dhi) {
      sDist = dhi;
      tDist = -tDist.abs();
    } else if (sDist < dlo) {
      sDist = dlo;
      tDist = tDist.abs();
    }
  }

  /// REFLEX 360: same spherical orbit as FLOAT, but velocity snaps to each new
  /// heading instantly (infinite acceleration) — no easing — so the sphere
  /// changes direction without any wind-up, demanding pure reflex tracking.
  void _updateReflex(double dt) {
    _retargetT -= dt;
    if (_retargetT <= 0) {
      _retargetT = tv('rx_chmin') + _rng.nextDouble() * tv('rx_chrange');
      tAz = (_rng.nextDouble() * 2 - 1) * tv('rx_orbit');
      tEl = (_rng.nextDouble() * 2 - 1) * tv('rx_vert');
      tDist = (_rng.nextDouble() * 2 - 1) * tv('rx_depth');
    }
    // Infinite acceleration: velocity equals the target heading immediately.
    vAz = tAz;
    vEl = tEl;
    vDist = tDist;
    sAz += vAz * dt;
    sEl += vEl * dt;
    sDist += vDist * dt;
    if (sEl > 0.55) {
      sEl = 0.55;
      tEl = -tEl.abs();
    } else if (sEl < -0.15) {
      sEl = -0.15;
      tEl = tEl.abs();
    }
    final double dlo = math.min(tv('rx_distmin'), tv('rx_distmax'));
    final double dhi = math.max(tv('rx_distmin'), tv('rx_distmax'));
    if (sDist > dhi) {
      sDist = dhi;
      tDist = -tDist.abs();
    } else if (sDist < dlo) {
      sDist = dlo;
      tDist = tDist.abs();
    }
  }

  /// WIGGLE: a small sphere making slow micro-movements within a tiny 2D box at
  /// a fixed distance. X and Y wiggle independently (separate timers) and bounce
  /// off the box edges — head-like jitter for precision tracking.
  void _updateWiggle(double dt) {
    final double sp = tv('wg_speed');
    final double amp = tv('wg_amp');
    final double k = math.min(1, dt * tv('wg_accel'));
    // X axis
    _wgTx -= dt;
    if (_wgTx <= 0) {
      _wgTx = tv('wg_chmin') + _rng.nextDouble() * tv('wg_chrange');
      wgTVx = (_rng.nextBool() ? 1 : -1) * sp;
    }
    // Y axis — independent timer so motion isn't locked to a diagonal.
    _wgTy -= dt;
    if (_wgTy <= 0) {
      _wgTy = tv('wg_chmin') + _rng.nextDouble() * tv('wg_chrange');
      wgTVy = (_rng.nextBool() ? 1 : -1) * sp;
    }
    wgVx += (wgTVx - wgVx) * k;
    wgVy += (wgTVy - wgVy) * k;
    wX += wgVx * dt;
    wY += wgVy * dt;
    if (wX > amp) {
      wX = amp;
      wgTVx = -wgTVx.abs();
    } else if (wX < -amp) {
      wX = -amp;
      wgTVx = wgTVx.abs();
    }
    if (wY > amp) {
      wY = amp;
      wgTVy = -wgTVy.abs();
    } else if (wY < -amp) {
      wY = -amp;
      wgTVy = wgTVy.abs();
    }
  }

  /// DYNAMIC clicking: drift every cube around the far wall in 2D. Each cube
  /// eases toward a randomized heading, re-rolls it on a timer, and bounces off
  /// the wall bounds. Speed/accel/size/cadence are all tunable (dc_*).
  void _moveDynamic(double dt) {
    final double sp = tv('dc_speed');
    final double half = tv('dc_size');
    final double k = math.min(1, dt * tv('dc_accel'));
    final double xb = kRoomHalfW - 1.0 - half;
    final double ylo = kRoomFloor + 0.8 + half;
    final double yhi = kRoomCeil - 0.8 - half;
    for (final TargetCube t in targets) {
      t.retargetT -= dt;
      if (t.retargetT <= 0) {
        t.retargetT = tv('dc_chmin') + _rng.nextDouble() * tv('dc_chrange');
        final double ang = _rng.nextDouble() * 2 * math.pi;
        t.tvx = math.cos(ang) * sp;
        t.tvy = math.sin(ang) * sp;
      }
      t.vx += (t.tvx - t.vx) * k;
      t.vy += (t.tvy - t.vy) * k;
      t.x += t.vx * dt;
      t.y += t.vy * dt;
      if (t.x > xb) {
        t.x = xb;
        t.tvx = -t.tvx.abs();
        t.vx = -t.vx.abs();
      } else if (t.x < -xb) {
        t.x = -xb;
        t.tvx = t.tvx.abs();
        t.vx = t.vx.abs();
      }
      if (t.y > yhi) {
        t.y = yhi;
        t.tvy = -t.tvy.abs();
        t.vy = -t.vy.abs();
      } else if (t.y < ylo) {
        t.y = ylo;
        t.tvy = t.tvy.abs();
        t.vy = t.vy.abs();
      }
    }
  }

  /// STRAFE player movement. Same easing kernel the bots use
  /// (v += (wish - v) * min(1, dt*accel)), so acceleration, top speed and the
  /// slide-to-stop on release all read like the rest of the game.
  void _updateMovement(double dt) {
    // Stick -> wish velocity in strafe/forward, then rotated into world XZ.
    // This file's yaw convention: forward = (sin, cos), right = (cos, -sin).
    final double top = tv('mv_pspeed');
    final double wishS = moveInput.dx * top;
    final double wishD = -moveInput.dy * top;
    final double sy = math.sin(yaw), cy = math.cos(yaw);
    final double wx = wishD * sy + wishS * cy;
    final double wz = wishD * cy - wishS * sy;
    final double k = math.min(1, dt * tv('mv_paccel'));
    mvVx += (wx - mvVx) * k;
    mvVz += (wz - mvVz) * k;
    camX += mvVx * dt;
    camZ += mvVz * dt;
    // Confine the player to a circle around spawn. Cancel only the outward
    // radial velocity so you slide along the ring instead of sticking to it.
    final double r = moveBound;
    final double d = math.sqrt(camX * camX + camZ * camZ);
    if (d > r && d > 1e-9) {
      final double nx = camX / d, nz = camZ / d;
      camX = nx * r;
      camZ = nz * r;
      final double radial = mvVx * nx + mvVz * nz;
      if (radial > 0) {
        mvVx -= radial * nx;
        mvVz -= radial * nz;
      }
    }
  }

  /// SWITCH: three capsules at three elevations, each sliding left and right
  /// on its own erratic schedule. Damage banks while the trigger is held on a
  /// pill and is never lost, so a kill can be chipped out over several visits.
  void _updateSwitch(double dt) {
    final double w = tv('sw_width');
    final double top = tv('sw_speed');
    final double k = math.min(1, dt * tv('sw_accel'));
    for (final SwitchPill p in switchPills) {
      if (!p.alive) {
        p.respawnT -= dt;
        if (p.respawnT <= 0) {
          // Fresh pill: clean slate, new spot on the lane, new heading.
          p.damage = 0;
          p.x = (_rng.nextDouble() * 2 - 1) * w;
          p.vx = 0;
          p.retargetT = 0;
        }
        continue;
      }
      p.retargetT -= dt;
      if (p.retargetT <= 0) {
        // Erratic legs: random duration, full commit — only the direction
        // is random, so a pill never dawdles at low speed.
        p.retargetT = tv('sw_chmin') + _rng.nextDouble() * tv('sw_chrange');
        p.tvx = (_rng.nextBool() ? 1 : -1) * top;
      }
      p.vx += (p.tvx - p.vx) * k;
      p.x += p.vx * dt;
      if (p.x > w) {
        p.x = w;
        p.tvx = -p.tvx.abs();
        p.vx = -p.vx.abs();
      } else if (p.x < -w) {
        p.x = -w;
        p.tvx = p.tvx.abs();
        p.vx = p.vx.abs();
      }
    }
    // Bank damage on whatever the crosshair is holding, but only under a
    // held trigger — the same gate the full-auto scoring uses.
    if (!firePressed) return;
    final int i = aimedSwitchPill;
    if (i < 0) return;
    final SwitchPill p = switchPills[i];
    p.damage += dt;
    if (p.damage >= tv('sw_kill')) {
      p.respawnT = tv('sw_respawn');
      hitT = 0.25; // kill marker, a touch longer than a landed shot
      HapticFeedback.mediumImpact();
    }
  }

  void _updateReactive(double dt) {
    _rRetargetT -= dt;
    if (_rRetargetT <= 0) {
      // Erratic legs: random duration means random strafe distances —
      // short jukes through committed runs. Strafe and depth are picked
      // with identical (uniform, symmetric) probability.
      _rRetargetT = _bp('chmin') + _rng.nextDouble() * _bp('chrange');
      final double topStrafe = _bp('strafe'); // linear world units/s
      final double topDepth = _bp('depth');
      // Strafe legs always commit to full speed — only the direction is
      // random, so the pill never dawdles at low velocity.
      rtS = (_rng.nextBool() ? 1 : -1) * topStrafe;
      rtD = (_rng.nextBool() ? 1 : -1) *
          (0.4 + _rng.nextDouble() * 0.6) *
          topDepth;
    }
    // Snappy easing: hits top speed (and stops) fast.
    final double k = math.min(1, dt * _bp('accel'));
    rvS += (rtS - rvS) * k;
    rvD += (rtD - rvD) * k;
    rAz += rvS / rDist * dt; // constant linear strafe speed at any distance
    rDist += rvD * dt;
    final double dlo = botMinDist;
    final double dhi = math.max(botMaxDist, dlo);
    if (rDist > dhi) {
      rDist = dhi;
      rtD = -rtD.abs();
    } else if (rDist < dlo) {
      rDist = dlo;
      rtD = rtD.abs();
    }
  }

  /// Ray-capsule test against a vertical capsule centered at (wx, wyc, wz).
  /// Returns the distance along the ray at closest approach, or -1 on a miss,
  /// so callers with several capsules can take the nearest. Works entirely in
  /// eye-relative space, so it stays correct once the player can move
  /// (STRAFE); with the eye at the origin it is unchanged.
  double _hitCapsuleAt(double fx, double fy, double fz, double wx, double wyc,
      double wz, double r, double halfH) {
    final double dd = fx * fx + fz * fz;
    if (dd < 1e-9) return -1; // looking straight up/down
    final double ax = wx - camX, az = wz - camZ;
    // Closest approach of the ray to the capsule's vertical axis, in XZ.
    final double t = (ax * fx + az * fz) / dd;
    if (t < 0) return -1;
    final double ex = ax - fx * t, ez = az - fz * t;
    if (ex * ex + ez * ez > r * r) return -1;
    final double yAt = fy * t;
    final double yLo = wyc - halfH - camY;
    final double yHi = wyc + halfH - camY;
    if (yAt >= yLo && yAt <= yHi) return t;
    // Near an end: test the cap sphere.
    final double cy = yAt < yLo ? yLo : yHi;
    final double dot = ax * fx + cy * fy + az * fz;
    final double d2 = ax * ax + cy * cy + az * az - dot * dot;
    return dot > 0 && d2 <= r * r ? dot : -1;
  }

  /// REACTIVE / STRAFE: the single orbiting pill.
  bool _hitPill(double fx, double fy, double fz) =>
      _hitCapsuleAt(fx, fy, fz, rpX, pillYC, rpZ, pillR, pillHalfH) >= 0;

  /// Index of the live SWITCH pill under the given ray, nearest first;
  /// -1 when the ray misses all of them.
  int _switchPillAt(double fx, double fy, double fz) {
    final double z = tv('sw_dist');
    final double r = tv('sw_size');
    final double hh = tv('sw_height');
    int best = -1;
    double bestT = double.infinity;
    for (int i = 0; i < switchPills.length; i++) {
      final SwitchPill p = switchPills[i];
      if (!p.alive) continue;
      final double t = _hitCapsuleAt(fx, fy, fz, p.x, laneY(p), z, r, hh);
      if (t >= 0 && t < bestT) {
        best = i;
        bestT = t;
      }
    }
    return best;
  }

  /// The live SWITCH pill the crosshair is currently on, or -1.
  int get aimedSwitchPill {
    final double cp = math.cos(pitch);
    return _switchPillAt(
        cp * math.sin(yaw), math.sin(pitch), cp * math.cos(yaw));
  }

  /// Quick grow-in on spawn (0..1); targets then live until shot. Pre-round
  /// targets stand at full size so the player sees them before starting.
  double _grow(TargetCube t) {
    final double age = started ? clock - t.born : kGrowTime;
    return Curves.easeOutBack.transform((age / kGrowTime).clamp(0.0, 1.0));
  }

  // CUBES uses a fixed half-extent; DYNAMIC's is tunable.
  double halfOf(TargetCube t) =>
      (scenario == 6 ? tv('dc_size') : kCubeHalf) * _grow(t);
  double bardRadiusOf(TargetCube t) => kBardR * _grow(t); // BARDPILL radius

  /// Targets spawn against the wall opposite the player. CUBES uses big cubes,
  /// BARDPILL small spheres, DYNAMIC small cubes that then drift in 2D.
  TargetCube _spawn() {
    final bool bard = scenario == 3;
    final bool dyn = scenario == 6;
    final double half = bard ? kBardR : (dyn ? tv('dc_size') : kCubeHalf);
    final double z = kRoomBack - half - 0.3;
    final double sep = bard ? 1.5 : (dyn ? 1.4 : 2.2); // min center separation
    final double xspan = kRoomHalfW - (bard ? 1.2 : (dyn ? 1.2 : 2.0));
    double x = 0, y = 1.5;
    for (int i = 0; i < 24; i++) {
      x = (_rng.nextDouble() * 2 - 1) * xspan;
      y = kRoomFloor + 1.0 + _rng.nextDouble() * (kRoomCeil - kRoomFloor - 2.5);
      final bool clear = targets.every((t) {
        final double dx = x - t.x, dy = y - t.y;
        return dx * dx + dy * dy > sep * sep;
      });
      if (clear) break;
    }
    return TargetCube(x, y, z, clock);
  }

  /// Ray-AABB slab test from the crosshair; nearest hit wins.
  void _registerHit(double bornClock) {
    stats.hits++;
    stats.sumKillMs += (clock - bornClock) * 1000;
    hitT = 0.18;
    HapticFeedback.lightImpact();
    onHit?.call();
  }

  void _registerMiss() {
    stats.misses++;
    onMiss?.call();
  }

  void shoot() {
    if (!running || paused) return;
    // The first trigger pull starts the clock AND counts as a real shot.
    started = true;
    _autoFireT = 0.1; // full-auto cadence (10 rounds/s) while held
    HapticFeedback.selectionClick();
    if (scenario == 2 || scenario == 7) {
      final double cp2 = math.cos(pitch);
      final bool hit =
          _hitPill(cp2 * math.sin(yaw), math.sin(pitch), cp2 * math.cos(yaw));
      if (hit) {
        _registerHit(_lastHitClock);
        _lastHitClock = clock;
      } else {
        _registerMiss();
      }
      notifyListeners();
      return;
    }
    if (scenario == 8) {
      // Scored like the other tracking modes: every autofire tick that lands
      // on a live pill is a hit. The kill itself is banked in _updateSwitch.
      final double cp8 = math.cos(pitch);
      final bool hit = _switchPillAt(
              cp8 * math.sin(yaw), math.sin(pitch), cp8 * math.cos(yaw)) >=
          0;
      if (hit) {
        _registerHit(_lastHitClock);
        _lastHitClock = clock;
      } else {
        _registerMiss();
      }
      notifyListeners();
      return;
    }
    if (scenario == 1 || scenario == 4 || scenario == 5) {
      // Ray-sphere: does the forward ray pass within the sphere's radius?
      final (double cx, double cyy, double cz) =
          toCamera(sphereX, sphereY, sphereZ);
      if (cz > kNearPlane && math.sqrt(cx * cx + cyy * cyy) <= sphereR) {
        _registerHit(_lastHitClock);
        _lastHitClock = clock;
      } else {
        _registerMiss();
      }
      notifyListeners();
      return;
    }
    final double cp = math.cos(pitch);
    final double fx = cp * math.sin(yaw);
    final double fy = math.sin(pitch);
    final double fz = cp * math.cos(yaw);
    if (scenario == 3) {
      // Ray-sphere against each target; nearest along the ray wins.
      int hitIdx = -1;
      double hitT = double.infinity;
      for (int i = 0; i < targets.length; i++) {
        final TargetCube t = targets[i];
        final double ox = t.x - camX, oy = t.y - camY, oz = t.z - camZ;
        final double tc = ox * fx + oy * fy + oz * fz; // dist along ray
        if (tc <= kNearPlane) continue;
        final double r = bardRadiusOf(t);
        final double perp2 = (ox * ox + oy * oy + oz * oz) - tc * tc;
        if (perp2 <= r * r && tc < hitT) {
          hitIdx = i;
          hitT = tc;
        }
      }
      if (hitIdx >= 0) {
        final TargetCube t = targets.removeAt(hitIdx);
        _registerHit(t.born);
        targets.add(_spawn());
      } else {
        _registerMiss();
      }
      notifyListeners();
      return;
    }
    int best = -1;
    double bestT = double.infinity;
    for (int i = 0; i < targets.length; i++) {
      final TargetCube t = targets[i];
      final double h = halfOf(t);
      double tmin = -double.infinity, tmax = double.infinity;
      bool miss = false;
      for (final (double o, double d) in [
        (t.x - camX, fx),
        (t.y - camY, fy),
        (t.z - camZ, fz)
      ]) {
        if (d.abs() < 1e-9) {
          if (o - h > 0 || o + h < 0) {
            miss = true;
            break;
          }
          continue;
        }
        double t1 = (o - h) / d, t2 = (o + h) / d;
        if (t1 > t2) (t1, t2) = (t2, t1);
        tmin = math.max(tmin, t1);
        tmax = math.min(tmax, t2);
      }
      if (!miss && tmax >= math.max(tmin, 0) && tmin < bestT) {
        best = i;
        bestT = tmin;
      }
    }
    if (best >= 0) {
      final TargetCube t = targets.removeAt(best);
      _registerHit(t.born);
      targets.add(_spawn());
    } else {
      _registerMiss();
    }
    notifyListeners();
  }
}

// ---------------------------------------------------------------------------
// Gyro aim. The native side (MainActivity.kt / AppDelegate.swift) reads the
// OS's bias-corrected rotation rate, integrates it with sensor timestamps and
// maps it to screen axes for the current landscape orientation, then streams
// [dYaw, dPitch, dt] — so Dart only filters, scales and applies it.
// ---------------------------------------------------------------------------
class GyroInput {
  static const EventChannel _channel = EventChannel('aimranked/gyro');

  StreamSubscription<dynamic>? _sub;
  final GyroFilter filter = GyroFilter();

  bool get active => _sub != null;

  void start(void Function(double dYaw, double dPitch) onTurn) {
    if (_sub != null) return;
    filter.reset();
    _sub = _channel.receiveBroadcastStream().listen(
      (dynamic e) {
        final List<dynamic> v = e as List<dynamic>;
        final (double y, double p) = filter.apply((v[0] as num).toDouble(),
            (v[1] as num).toDouble(), (v[2] as num).toDouble());
        onTurn(y, p);
      },
      // No gyroscope, or the platform side is missing: aim stays touch-only.
      onError: (Object _) => stop(),
      cancelOnError: true,
    );
  }

  void stop() {
    _sub?.cancel();
    _sub = null;
  }
}

/// Soft tiered smoothing, the standard gyro treatment (as in Steam Input and
/// JoyShockMapper): tiny rotations — sensor noise and hand tremor — go through
/// a short moving average so a steady hold doesn't shimmer, while anything
/// above the threshold passes straight through with no added latency. The
/// blend is gradual, so there is no dead zone and no step when crossing it.
class GyroFilter {
  static const double threshold = 0.08; // rad/s (~4.6°/s)
  static const double smoothTime = 0.05; // s, the average's time constant

  double _sYaw = 0, _sPitch = 0;

  void reset() {
    _sYaw = 0;
    _sPitch = 0;
  }

  (double, double) apply(double dYaw, double dPitch, double dt) {
    if (dt <= 0) return (0, 0);
    final double ry = dYaw / dt, rp = dPitch / dt;
    final double mag = math.sqrt(ry * ry + rp * rp);
    // 0 below threshold/2, 1 above threshold, linear between.
    final double direct =
        ((mag - threshold * 0.5) / (threshold * 0.5)).clamp(0.0, 1.0);
    final double k = math.min(1.0, dt / smoothTime);
    _sYaw += (ry * (1 - direct) - _sYaw) * k;
    _sPitch += (rp * (1 - direct) - _sPitch) * k;
    return ((ry * direct + _sYaw) * dt, (rp * direct + _sPitch) * dt);
  }
}

// ---------------------------------------------------------------------------
// Low-latency SFX. The fix for full-auto frame drops: each clip is decoded
// ONCE up front (setSource), and a shot just rewinds + replays a preloaded
// player — no per-shot asset resolution or decode. A small round-robin lets
// rapid hits overlap. Fire-and-forget; errors swallowed. Hit=glass, miss=deeppop.
// ---------------------------------------------------------------------------
class SoundFx {
  // Hit is a trimmed WAV: the source mp3 had ~90ms of quiet swell before the
  // transient plus mp3 decoder priming, which made hits feel late. WAV has no
  // decoder priming and the clip is cut to the punch (4ms fade-in, no click).
  static const String hitAsset = 'sounds/dragon-studio-hit.wav';
  static const String missAsset = 'sounds/u_8e8ungop1x-pop-268648.mp3';

  final List<AudioPlayer> _hit = [];
  final List<AudioPlayer> _miss = [];
  int _hi = 0;
  int _mi = 0;
  bool ready = false;

  // Hits should punch through; misses stay subtle so spammed full-auto misses
  // don't drown out the hit feedback. These are the base mix; `master` (the
  // user's SFX-volume setting, 0..1) scales both. Set master before init().
  static const double hitVolume = 1.0;
  static const double missVolume = 0.3;
  double master = 1.0;

  // We are a game making short blips, NOT a music app. audioplayers defaults to
  // contentType.music + usageType.media + AUDIOFOCUS_GAIN, which tells Android
  // "I am now the sole source of audio" — so Spotify et al. get paused the
  // instant the first shot fires and never come back. Declaring sonification /
  // game with NO focus request means our SFX mix over whatever the user is
  // playing. iOS `ambient` is the equivalent: plays over other audio and is
  // silenced by the ringer switch, which is what you want for game feedback.
  static final AudioContext _mixContext = AudioContext(
    android: const AudioContextAndroid(
      contentType: AndroidContentType.sonification,
      usageType: AndroidUsageType.game,
      audioFocus: AndroidAudioFocus.none,
    ),
    // `ambient` mixes with others inherently; the plugin asserts if you also
    // pass mixWithOthers explicitly, so the option set stays empty.
    iOS: AudioContextIOS(category: AVAudioSessionCategory.ambient),
  );

  Future<void> init() async {
    // Deliberately NOT AudioPlayer.global.setAudioContext: on Android that
    // method is the one that writes device-global AudioManager state
    // (`audioManager.mode` and `isSpeakerphoneOn`), which forces an audio route
    // change that can stutter or stop whatever else is playing. The per-player
    // call in _make only touches our own player, and the focus manager re-reads
    // the player's own context on every play(), so mixing is fully preserved.
    // Build each player independently so one failure can't silence the whole
    // game. Any player that comes up means we're "ready".
    for (int i = 0; i < 4; i++) {
      final AudioPlayer? p = await _make(hitAsset, hitVolume);
      if (p != null) _hit.add(p);
    }
    for (int i = 0; i < 3; i++) {
      final AudioPlayer? p = await _make(missAsset, missVolume);
      if (p != null) _miss.add(p);
    }
    ready = _hit.isNotEmpty || _miss.isNotEmpty;
  }

  // mediaPlayer mode (not lowLatency): lowLatency routes through Android
  // SoundPool, where seek() is unsupported and rejects — which killed our
  // rewind-and-replay and produced total silence on real devices. mediaPlayer
  // supports seek; the FPS cost only came from per-shot decode, which we avoid
  // by decoding once here (setSource) and reusing the player.
  Future<AudioPlayer?> _make(String asset, double volume) async {
    try {
      final AudioPlayer p = AudioPlayer();
      // Every player installs a FramePositionUpdater that schedules a frame
      // callback and makes a getCurrentPosition platform call on EVERY frame
      // while it plays. We never read position, so across seven players that is
      // pure method-channel traffic competing with the render loop.
      p.positionUpdater = null;
      await p.setAudioContext(_mixContext);
      await p.setReleaseMode(ReleaseMode.stop);
      await p.setPlayerMode(PlayerMode.mediaPlayer);
      await p.setVolume((volume * master).clamp(0.0, 1.0));
      await p.setSource(AssetSource(asset)); // decode/prepare once
      return p;
    } catch (_) {
      return null; // no audio backend (e.g. tests) — that player stays silent
    }
  }

  // One fire-and-forget method-channel message, and the sound is on its way.
  //
  // This used to be `seek(0).then((_) => resume())`, which is why hits sounded
  // late: audioplayers' seek() does not complete until Android's MediaPlayer
  // fires OnSeekComplete back over the event channel, so every shot paid two
  // full Dart<->platform round trips plus a real seek before the first sample —
  // while the hit marker is set synchronously and paints on the next frame.
  //
  // The seek was redundant anyway. Under ReleaseMode.stop the plugin's
  // onCompletion() already calls stop(), which does pause() + seek(0) natively,
  // so a finished player is sitting at position 0 with playing == false and
  // resume() alone replays it from the top.
  void _trigger(AudioPlayer p) {
    p.resume().catchError((_) {});
  }

  void hit() {
    if (!ready || _hit.isEmpty) return;
    _trigger(_hit[_hi]);
    _hi = (_hi + 1) % _hit.length;
  }

  void miss() {
    if (!ready || _miss.isEmpty) return;
    _trigger(_miss[_mi]);
    _mi = (_mi + 1) % _miss.length;
  }

  void dispose() {
    for (final AudioPlayer p in [..._hit, ..._miss]) {
      p.dispose();
    }
    _hit.clear();
    _miss.clear();
  }
}

// ---------------------------------------------------------------------------
// Game screen — raw pointer routing: one finger swipes to aim while another
// presses FIRE. Listener avoids the gesture-arena delay entirely.
// ---------------------------------------------------------------------------
class GameScreen extends StatefulWidget {
  const GameScreen({
    super.key,
    required this.settings,
    required this.scenario,
    required this.onFinished,
    required this.onQuit,
    required this.onRestart,
  });

  final AppSettings settings;
  final int scenario;
  final void Function(RoundStats) onFinished;
  final VoidCallback onQuit;
  final VoidCallback onRestart;

  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final GameEngine _game;
  late final Ticker _ticker;
  final SoundFx _sfx = SoundFx();
  final GyroInput _gyro = GyroInput();
  Duration _prev = Duration.zero;

  int? _lookPointer;
  int? _firePointer;
  int? _movePointer;
  Offset _lastLook = Offset.zero;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _sfx.master = widget.settings.volume;
    _sfx.init();
    _game = GameEngine(onFinished: widget.onFinished)
      ..scenario = widget.scenario
      ..sensitivity = widget.settings.sensitivity
      ..endless = widget.settings.endlessMode
      ..fov = widget.settings.fov
      ..fireXNorm = widget.settings.fireX
      ..fireYNorm = widget.settings.fireY
      ..fireScale = widget.settings.fireScale
      ..fireOpacity = widget.settings.fireOpacity
      ..stickXNorm = widget.settings.stickX
      ..stickYNorm = widget.settings.stickY
      ..stickScale = widget.settings.stickScale
      ..stickOpacity = widget.settings.stickOpacity
      ..onHit = _sfx.hit
      ..onMiss = _sfx.miss;
    _game.stats.scoreScale = kScoreScale[widget.scenario];
    _game.applyTuning(widget.settings.tune);
    _ticker = createTicker(_tick)..start();
    _startGyro();
  }

  void _startGyro() {
    final AppSettings s = widget.settings;
    if (s.gyroMode == kGyroOff) return;
    final double sx = s.gyroInvertX ? -s.gyroSensX : s.gyroSensX;
    final double sy = s.gyroInvertY ? -s.gyroSensY : s.gyroSensY;
    _gyro.start((double dYaw, double dPitch) {
      if (s.gyroMode == kGyroWhileFiring && !_game.firePressed) {
        _gyro.filter.reset();
        return;
      }
      final double gx = sx / kMobileGyroDefault;
      final double gy = sy / kMobileGyroDefault;
      _game.turn(dYaw * gx, dPitch * gy);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Auto-pause when the app loses focus (notification, call, app switch)
    // so a round isn't ruined in the background.
    if (state != AppLifecycleState.resumed &&
        _game.running &&
        _game.started &&
        !_game.paused) {
      _setPaused(true);
    }
    // Don't hold the sensor in the background (pre-round has no auto-pause).
    if (state == AppLifecycleState.resumed) {
      if (!_game.paused) _startGyro();
    } else {
      _gyro.stop();
    }
  }

  void _tick(Duration elapsed) {
    final double dt =
        (elapsed - _prev).inMicroseconds / Duration.microsecondsPerSecond;
    // Optional FPS cap: let vsync keep ticking but skip processing until the
    // target frame interval has elapsed (0 = uncapped/native refresh). The
    // small epsilon stops a cap that matches the panel — e.g. 60 on 60Hz —
    // from landing just short and halving to 30. `_prev` only advances on the
    // frames we actually render, so dt stays true wall-time for the physics.
    final int limit = widget.settings.fpsLimit;
    if (limit > 0 && dt < 1.0 / limit - 0.0005) return;
    _prev = elapsed;
    if (dt > 0 && dt < 0.5) {
      _game.fps += (1 / dt - _game.fps) * 0.1;
    }
    // Clamp dt so a dropped frame or app pause can't teleport the clock.
    _game.update(dt.clamp(0.0, 1 / 15));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _gyro.stop();
    _game.dispose();
    _sfx.dispose();
    super.dispose();
  }

  void _setPaused(bool v) {
    setState(() {
      _game.paused = v;
      if (v) {
        _movePointer = null;
        _game.stickActiveBase = null;
        _game.stopMoving();
        _ticker.stop();
        _gyro.stop();
      } else {
        _prev = Duration.zero;
        _ticker.start();
        _startGyro();
      }
    });
  }

  void _down(PointerDownEvent e) {
    if (_game.inPauseButton(e.localPosition)) {
      _setPaused(true);
      return;
    }
    if (_game.inFireButton(e.localPosition) && _firePointer == null) {
      _firePointer = e.pointer;
      _game.firePressed = true;
      _game.shoot();
    } else if (_game.hasMovement &&
        _movePointer == null &&
        _game.inMoveStick(e.localPosition)) {
      // Claimed before the look fallback, exactly like the fire button.
      _movePointer = e.pointer;
      _game.stickActiveBase = e.localPosition;
      _game.setMoveInput(Offset.zero);
    } else if (_lookPointer == null) {
      _lookPointer = e.pointer;
      _lastLook = e.localPosition;
    }
  }

  void _move(PointerMoveEvent e) {
    if (e.pointer == _lookPointer) {
      _game.look(e.localPosition - _lastLook);
      _lastLook = e.localPosition;
    } else if (e.pointer == _movePointer) {
      final Offset base = _game.stickActiveBase ?? _game.stickCenter;
      _game.setMoveInput((e.localPosition - base) / _game.stickR);
    }
  }

  void _up(int pointer) {
    if (pointer == _lookPointer) _lookPointer = null;
    if (pointer == _firePointer) {
      _firePointer = null;
      _game.firePressed = false;
    }
    if (pointer == _movePointer) {
      _movePointer = null;
      _game.stickActiveBase = null;
      _game.stopMoving();
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _down,
          onPointerMove: _move,
          onPointerUp: (e) => _up(e.pointer),
          onPointerCancel: (e) => _up(e.pointer),
          child: CustomPaint(
            painter: _GamePainter(_game, widget.settings),
            size: Size.infinite,
            willChange: true,
          ),
        ),
        if (_game.paused)
          Container(
            color: kBg.withValues(alpha: 0.88),
            child: Center(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('已暂停', style: _fgStyle(24, spacing: 8)),
                    const SizedBox(height: 28),
                    SizedBox(
                      width: 240,
                      child: OutlinedButton(
                        style: _buttonStyle(),
                        onPressed: () => _setPaused(false),
                        child: const Text('继续'),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: 240,
                      child: OutlinedButton(
                        style: _buttonStyle(),
                        onPressed: widget.onRestart,
                        child: const Text('重开'),
                      ),
                    ),
                    const SizedBox(height: 16),
                    SizedBox(
                      width: 240,
                      child: OutlinedButton(
                        style: _buttonStyle(),
                        onPressed: widget.onQuit,
                        child: const Text('菜单'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// TextPainter that only re-lays-out when its string changes.
class _CachedText {
  _CachedText(this.fontSize,
      {this.weight = FontWeight.w700,
      this.color = kFg,
      this.fontFamily,
      this.italic = false,
      this.track = 1.5});

  final double fontSize;
  final FontWeight weight;
  final Color color;
  final String? fontFamily;
  final bool italic;
  final double track;
  String? _last;
  TextPainter? _tp;

  TextPainter of(String s) {
    if (s != _last) {
      _tp = TextPainter(
        text: TextSpan(
          text: s,
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            fontWeight: weight,
            fontFamily: fontFamily,
            fontStyle: italic ? FontStyle.italic : FontStyle.normal,
            fontFeatures: const [FontFeature.tabularFigures()],
            letterSpacing: track,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      _last = s;
    }
    return _tp!;
  }
}

// Room geometry builders (top-level so the engine can rebuild the REACTIVE
// room from its tunable size). zf/zb are the near/far depth planes.
List<List<(double, double, double)>> buildWalls(double w, double zf, double zb,
    {double floor = kRoomFloor, double ceil = kRoomCeil}) {
  final double f = floor, c = ceil;
  return [
    [(-w, f, zf), (w, f, zf), (w, f, zb), (-w, f, zb)], // floor
    [(-w, c, zf), (w, c, zf), (w, c, zb), (-w, c, zb)], // ceiling
    [(-w, f, zf), (-w, f, zb), (-w, c, zb), (-w, c, zf)], // left wall
    [(w, f, zf), (w, f, zb), (w, c, zb), (w, c, zf)], // right wall
    [(-w, f, zb), (w, f, zb), (w, c, zb), (-w, c, zb)], // target wall
    [(-w, f, zf), (w, f, zf), (w, c, zf), (-w, c, zf)], // behind player
  ];
}

List<(double, double, double, double, double, double)> buildRoom(
    double w, double zf, double zb,
    {double floor = kRoomFloor, double ceil = kRoomCeil}) {
  final double f = floor, c = ceil;
  final lines = <(double, double, double, double, double, double)>[];
  for (final (double y1, double y2) in [(f, f), (c, c)]) {
    lines.add((-w, y1, zf, w, y2, zf));
    lines.add((-w, y1, zb, w, y2, zb));
    lines.add((-w, y1, zf, -w, y2, zb));
    lines.add((w, y1, zf, w, y2, zb));
  }
  for (final double x in [-w, w]) {
    lines.add((x, f, zf, x, c, zf));
    lines.add((x, f, zb, x, c, zb));
  }
  return lines;
}

/// Floor-plane grid lines (constant y = floor) across [-w..w] x [zf..zb],
/// at the given spacing. Used as a horizontal reference in REACTIVE.
List<(double, double, double, double, double, double)> buildFloorGrid(
    double w, double zf, double zb, double spacing,
    {double floor = kRoomFloor}) {
  final double f = floor;
  final lines = <(double, double, double, double, double, double)>[];
  for (double x = -w; x <= w + 1e-6; x += spacing) {
    lines.add((x, f, zf, x, f, zb));
  }
  for (double z = zf; z <= zb + 1e-6; z += spacing) {
    lines.add((-w, f, z, w, f, z));
  }
  return lines;
}

/// Vertical floor-to-ceiling lines on all four walls of the [-w..w] box, at the
/// given spacing. In REACTIVE the camera yaws to track an orbiting target;
/// these fixed verticals sweep across the view and reverse when the target
/// changes direction, giving the reversal cue a flat wall can't.
List<(double, double, double, double, double, double)> buildWallGrid(
    double w, double zf, double zb, double spacing,
    {double floor = kRoomFloor, double ceil = kRoomCeil}) {
  final double f = floor, c = ceil;
  final lines = <(double, double, double, double, double, double)>[];
  // Front (z=zf) and back (z=zb) walls: verticals stepped along x.
  for (double x = -w; x <= w + 1e-6; x += spacing) {
    lines.add((x, f, zf, x, c, zf));
    lines.add((x, f, zb, x, c, zb));
  }
  // Left (x=-w) and right (x=w) walls: verticals stepped along z.
  for (double z = zf; z <= zb + 1e-6; z += spacing) {
    lines.add((-w, f, z, -w, c, z));
    lines.add((w, f, z, w, c, z));
  }
  return lines;
}

final List<List<(double, double, double)>> _wallsCubes =
    buildWalls(kRoomHalfW, kRoomFront, kRoomBack);
final List<List<(double, double, double)>> _wallsFloat =
    buildWalls(kRoomHalfW, -kFloatHalfD, kFloatHalfD);
final List<(double, double, double, double, double, double)> _roomCubes =
    buildRoom(kRoomHalfW, kRoomFront, kRoomBack);
final List<(double, double, double, double, double, double)> _roomFloat =
    buildRoom(kRoomHalfW, -kFloatHalfD, kFloatHalfD);

class _GamePainter extends CustomPainter {
  _GamePainter(this.game, this.settings) : super(repaint: game) {
    _cubeFill.color = settings.targetColor;
    _fxStroke
      ..color = settings.crosshairColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = settings.crosshairWidth;
    _bgPaint.color = settings.arenaBg;
    _accentFill.color = settings.arenaAccent;
    _edgePaint
      ..color = settings.arenaAccent.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    _gridPaint
      ..color = settings.arenaAccent.withValues(alpha: 0.14)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    // Wall verticals a touch brighter than the floor grid — the fog darkens the
    // walls, so the reference lines need more contrast to read while tracking.
    _wallGridPaint
      ..color = settings.arenaAccent.withValues(alpha: 0.22)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    _cubeEdge.color = settings.arenaBg;
    // The movement boundary reads brighter than the floor grid — it is a rule
    // the player has to feel, not just scenery.
    _boundPaint
      ..color = settings.arenaAccent.withValues(alpha: 0.42)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    // Distance-fog endpoints and per-face cube shades, derived from the
    // player's arena/target colors.
    _fogNear = Color.lerp(settings.arenaBg, settings.arenaAccent, 0.22)!;
    _fogFar = Color.lerp(settings.arenaBg, const Color(0xFF000000), 0.65)!;
    _shadeTop =
        Color.lerp(const Color(0xFF000000), settings.targetColor, 0.85)!;
    _shadeBottom =
        Color.lerp(const Color(0xFF000000), settings.targetColor, 0.55)!;
    _shadeSide =
        Color.lerp(const Color(0xFF000000), settings.targetColor, 0.68)!;
    _sphereFill.color = settings.targetColor;
    _pillCore
      ..color = settings.targetColor
      ..strokeCap = StrokeCap.round;
    _pillOutline
      ..color = settings.arenaBg
      ..strokeCap = StrokeCap.round;
    // SWITCH: undamaged body sits dimmed so banked damage reads as a bright
    // fill — but not so dim that an untouched pill is hard to track against
    // the arena background.
    _pillDim
      ..color = settings.targetColor.withValues(alpha: 0.58)
      ..strokeCap = StrokeCap.round;
    _pauseBar.color = settings.arenaAccent;
    // Precompute the active room's wall geometry and per-corner fog colors.
    // Fog depends only on distance to the eye, and in the fixed-camera modes
    // the camera only rotates (which preserves distance) — so corner colors
    // are constant per round. STRAFE moves the eye, so it recolors per frame
    // (_dynamicFog) and skips this table.
    _walls = switch (game.scenario) {
      // CUBES / BARDPILL / DYNAMIC: player faces a fixed far wall.
      0 || 3 || 6 => _wallsCubes,
      8 => game.switchWalls, // SWITCH: room grows with LANE SPACING
      2 || 7 => game.reactiveWalls, // REACTIVE + STRAFE: tunable room
      _ => _wallsFloat,
    };
    _wallCornerColors = _dynamicFog
        ? const []
        : [
            for (final List<(double, double, double)> wall in _walls)
              [
                for (final (double x, double y, double z) in wall)
                  _fogColorFor(math.sqrt(x * x + y * y + z * z))
              ]
          ];
  }

  /// STRAFE moves the eye, so per-corner fog must be recomputed every frame
  /// instead of read from the per-round table.
  late final bool _dynamicFog = game.hasMovement;

  late final Color _fogNear;
  late final Color _fogFar;
  late final Color _shadeTop;
  late final Color _shadeBottom;
  late final Color _shadeSide;
  late final List<List<(double, double, double)>> _walls;
  late final List<List<Color>> _wallCornerColors;

  final GameEngine game;
  final AppSettings settings;
  final Paint _fxStroke = Paint();
  final Paint _bgPaint = Paint();
  final Paint _accentFill = Paint();
  final Paint _edgePaint = Paint();
  final Paint _gridPaint = Paint();
  final Paint _wallGridPaint = Paint();
  final Paint _cubeFill = Paint();
  final Paint _sphereFill = Paint();
  final Paint _pillCore = Paint();
  final Paint _pillOutline = Paint();
  final Paint _pillDim = Paint();
  final Paint _pauseBar = Paint();
  final Paint _cubeEdge = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2
    ..strokeJoin = StrokeJoin.round;

  // Reused per-frame scratch buffers for the batched wall fill (#2): cleared
  // and refilled each frame so there's no allocation churn beyond Vertices.
  final List<(double, double, double)> _camBuf = [];
  final List<(double, double, double)> _clipPos = [];
  final List<Color> _clipCol = [];
  final List<Offset> _projBuf = [];
  final List<Offset> _wallPts = [];
  final List<Color> _wallCols = [];

  Color _fogColorFor(double d) =>
      Color.lerp(_fogNear, _fogFar, ((d - 2) / 14).clamp(0, 1))!;

  late final _CachedText _scoreText = _CachedText(23,
      weight: FontWeight.w800,
      color: settings.arenaAccent,
      fontFamily: 'JetBrainsMono',
      track: 0.5);
  late final _CachedText _timeText = _CachedText(23,
      weight: FontWeight.w800,
      color: settings.arenaAccent,
      fontFamily: 'JetBrainsMono',
      track: 0.5);
  late final _CachedText _promptText = _CachedText(22,
      weight: FontWeight.w700,
      color: settings.arenaAccent,
      fontFamily: 'ChakraPetch',
      italic: true,
      track: 4);
  late final _CachedText _fpsText = _CachedText(13,
      weight: FontWeight.w700,
      color: settings.arenaAccent,
      fontFamily: 'JetBrainsMono',
      track: 0.5);

  /// Fog-shaded room surfaces. Near-plane clipped, then all walls batched into
  /// a single triangle-list draw call. Corner fog colors are precomputed (they
  /// don't change as the camera rotates); only clip-generated vertices, which
  /// appear when a wall straddles the near plane, are colored per frame — using
  /// the exact same formula, so the result is pixel-identical to per-wall fans.
  void _paintWalls(Canvas canvas, Size size) {
    final double cx = size.width / 2, cy = size.height / 2, fo = game.focal;
    _wallPts.clear();
    _wallCols.clear();
    for (int wi = 0; wi < _walls.length; wi++) {
      final List<(double, double, double)> wall = _walls[wi];
      final int n = wall.length;
      _camBuf.clear();
      for (final (double x, double y, double z) in wall) {
        _camBuf.add(game.toCamera(x, y, z));
      }
      // Camera-space length IS the eye distance (rotation preserves length),
      // so a moving eye can recolor straight from _camBuf.
      final List<Color> cornerCols = _dynamicFog
          ? [
              for (final (double x, double y, double z) in _camBuf)
                _fogColorFor(math.sqrt(x * x + y * y + z * z))
            ]
          : _wallCornerColors[wi];
      // Sutherland-Hodgman clip against z = kNearPlane, carrying colors.
      _clipPos.clear();
      _clipCol.clear();
      for (int i = 0; i < n; i++) {
        final (double, double, double) a = _camBuf[i];
        final (double, double, double) b = _camBuf[(i + 1) % n];
        final bool aIn = a.$3 > kNearPlane, bIn = b.$3 > kNearPlane;
        if (aIn) {
          _clipPos.add(a);
          _clipCol.add(cornerCols[i]);
        }
        if (aIn != bIn) {
          final double t = (kNearPlane - a.$3) / (b.$3 - a.$3);
          final double px = a.$1 + (b.$1 - a.$1) * t;
          final double py = a.$2 + (b.$2 - a.$2) * t;
          _clipPos.add((px, py, kNearPlane));
          _clipCol.add(_fogColorFor(
              math.sqrt(px * px + py * py + kNearPlane * kNearPlane)));
        }
      }
      final int m = _clipPos.length;
      if (m < 3) continue;
      _projBuf.clear();
      for (final (double x, double y, double z) in _clipPos) {
        _projBuf.add(Offset(cx + fo * x / z, cy - fo * y / z));
      }
      // Fan -> triangles, appended to the shared batch (preserves draw order).
      for (int i = 1; i < m - 1; i++) {
        _wallPts.add(_projBuf[0]);
        _wallCols.add(_clipCol[0]);
        _wallPts.add(_projBuf[i]);
        _wallCols.add(_clipCol[i]);
        _wallPts.add(_projBuf[i + 1]);
        _wallCols.add(_clipCol[i + 1]);
      }
    }
    if (_wallPts.length >= 3) {
      canvas.drawVertices(
        ui.Vertices(ui.VertexMode.triangles, _wallPts, colors: _wallCols),
        BlendMode.dst,
        _wallPaint,
      );
    }
  }

  static final Paint _wallPaint = Paint();
  final Paint _boundPaint = Paint();

  // Cube faces: outward normal axis (0=x,1=y,2=z), sign, and the four corner
  // indices (bit layout: x<<2 | y<<1 | z).
  static const List<(int, double, int, int, int, int)> _faces = [
    (0, 1, 4, 5, 7, 6),
    (0, -1, 0, 1, 3, 2),
    (1, 1, 2, 3, 7, 6),
    (1, -1, 0, 1, 5, 4),
    (2, 1, 1, 3, 7, 5),
    (2, -1, 0, 2, 6, 4),
  ];

  void _worldLine(Canvas canvas, Size size, double ax, double ay, double az,
      double bx, double by, double bz, Paint paint) {
    var (x1, y1, z1) = game.toCamera(ax, ay, az);
    var (x2, y2, z2) = game.toCamera(bx, by, bz);
    if (z1 <= kNearPlane && z2 <= kNearPlane) return;
    // Clip the behind-camera endpoint to the near plane.
    if (z1 <= kNearPlane) {
      final double f = (kNearPlane - z1) / (z2 - z1);
      x1 += (x2 - x1) * f;
      y1 += (y2 - y1) * f;
      z1 = kNearPlane;
    } else if (z2 <= kNearPlane) {
      final double f = (kNearPlane - z2) / (z1 - z2);
      x2 += (x1 - x2) * f;
      y2 += (y1 - y2) * f;
      z2 = kNearPlane;
    }
    final double cx = size.width / 2, cy = size.height / 2, fo = game.focal;
    canvas.drawLine(
      Offset(cx + fo * x1 / z1, cy - fo * y1 / z1),
      Offset(cx + fo * x2 / z2, cy - fo * y2 / z2),
      paint,
    );
  }

  /// Convex quad with rounded corners (radius relative to its shortest edge).
  static Path _roundedQuad(List<Offset> p) {
    double minLen = double.infinity;
    for (int i = 0; i < 4; i++) {
      final double len = (p[(i + 1) % 4] - p[i]).distance;
      if (len < minLen) minLen = len;
    }
    final double r = minLen * 0.25;
    final Path path = Path();
    for (int i = 0; i < 4; i++) {
      final Offset prev = p[(i + 3) % 4];
      final Offset cur = p[i];
      final Offset next = p[(i + 1) % 4];
      final Offset inV = cur - prev;
      final Offset outV = next - cur;
      final double inLen = inV.distance, outLen = outV.distance;
      if (inLen < 1e-3 || outLen < 1e-3) continue;
      final Offset a = cur - inV / inLen * math.min(r, inLen / 2);
      final Offset b = cur + outV / outLen * math.min(r, outLen / 2);
      if (i == 0) {
        path.moveTo(a.dx, a.dy);
      } else {
        path.lineTo(a.dx, a.dy);
      }
      path.quadraticBezierTo(cur.dx, cur.dy, b.dx, b.dy);
    }
    path.close();
    return path;
  }

  void _paintCube(Canvas canvas, Size size, TargetCube t) {
    final double h = game.halfOf(t);
    if (h <= 0.01) return;
    final List<Offset> pts = List.filled(8, Offset.zero);
    final double cx = size.width / 2, cy = size.height / 2, fo = game.focal;
    for (int i = 0; i < 8; i++) {
      final double wx = t.x + ((i & 4) != 0 ? h : -h);
      final double wy = t.y + ((i & 2) != 0 ? h : -h);
      final double wz = t.z + ((i & 1) != 0 ? h : -h);
      final (double px, double py, double pz) = game.toCamera(wx, wy, wz);
      if (pz <= kNearPlane) return; // cube partly behind camera: skip
      pts[i] = Offset(cx + fo * px / pz, cy - fo * py / pz);
    }
    for (final (int axis, double sign, int a, int b, int c, int d) in _faces) {
      // Visible when the camera is on the normal's side of the face.
      final double centerOnAxis = switch (axis) {
        0 => t.x - game.camX,
        1 => t.y - game.camY,
        _ => t.z - game.camZ,
      };
      if (sign * centerOnAxis + h >= 0) continue;
      // Fake lighting: face brightness by orientation.
      _cubeFill.color = switch ((axis, sign > 0)) {
        (2, false) => settings.targetColor, // facing the player
        (1, true) => _shadeTop,
        (1, false) => _shadeBottom,
        _ => _shadeSide,
      };
      final Path face =
          _roundedQuad([pts[a], pts[b], pts[c], pts[d]]);
      canvas.drawPath(face, _cubeFill);
      canvas.drawPath(face, _cubeEdge);
    }
  }

  /// STRAFE: the circle on the floor the player cannot walk past, drawn as a
  /// ring of short world-space segments so it perspective-projects correctly.
  void _paintBoundRing(Canvas canvas, Size size) {
    const int seg = 48;
    final double r = game.moveBound;
    const double y = kRoomFloor + 0.02; // just above the floor to avoid z-fight
    for (int i = 0; i < seg; i++) {
      final double a0 = i * 2 * math.pi / seg;
      final double a1 = (i + 1) * 2 * math.pi / seg;
      _worldLine(canvas, size, r * math.cos(a0), y, r * math.sin(a0),
          r * math.cos(a1), y, r * math.sin(a1), _boundPaint);
    }
  }

  /// FLOAT 360 target: a single flat-colored disc with a thin dark outline.
  void _paintSphere(Canvas canvas, Size size) {
    final (double px, double py, double pz) =
        game.toCamera(game.sphereX, game.sphereY, game.sphereZ);
    if (pz <= kNearPlane) return;
    final double cx = size.width / 2, cy = size.height / 2;
    final double r = game.focal * game.sphereR / pz;
    final Offset c = Offset(cx + game.focal * px / pz, cy - game.focal * py / pz);
    canvas.drawCircle(c, r, _sphereFill);
    canvas.drawCircle(c, r, _cubeEdge);
  }

  /// BARDPILL target: a small flat sphere on the wall, with a thin dark
  /// silhouette outline like the cubes.
  void _paintBardSphere(Canvas canvas, Size size, TargetCube t) {
    final (double px, double py, double pz) = game.toCamera(t.x, t.y, t.z);
    if (pz <= kNearPlane) return;
    final double cx = size.width / 2, cy = size.height / 2, fo = game.focal;
    final double r = fo * game.bardRadiusOf(t) / pz;
    final Offset c = Offset(cx + fo * px / pz, cy - fo * py / pz);
    canvas.drawCircle(c, r, _sphereFill);
    canvas.drawCircle(c, r, _cubeEdge);
  }

  /// REACTIVE target: capsule rendered as a round-capped line — a single
  /// flat body color with a thin dark silhouette outline.
  void _paintPill(Canvas canvas, Size size) {
    final (double x1, double y1, double z1) =
        game.toCamera(game.rpX, game.pillYC + game.pillHalfH, game.rpZ);
    final (double x2, double y2, double z2) =
        game.toCamera(game.rpX, game.pillYC - game.pillHalfH, game.rpZ);
    if (z1 <= kNearPlane || z2 <= kNearPlane) return;
    final double cx = size.width / 2, cy = size.height / 2, fo = game.focal;
    final Offset top = Offset(cx + fo * x1 / z1, cy - fo * y1 / z1);
    final Offset bottom = Offset(cx + fo * x2 / z2, cy - fo * y2 / z2);
    final double r = fo * game.pillR * 2 / (z1 + z2);
    canvas.drawLine(top, bottom, _pillOutline..strokeWidth = 2 * r + 4);
    canvas.drawLine(top, bottom, _pillCore..strokeWidth = 2 * r);
  }

  /// SWITCH targets: three capsules at three elevations. Each is drawn dim
  /// and fills from the bottom with banked damage, so how close a pill is to
  /// dying is readable at a glance without extra HUD.
  void _paintSwitchPills(Canvas canvas, Size size) {
    final double z = game.tv('sw_dist');
    final double r = game.tv('sw_size');
    final double hh = game.tv('sw_height');
    final double killT = game.tv('sw_kill');
    final double cx = size.width / 2, cy = size.height / 2, fo = game.focal;
    for (final SwitchPill p in game.switchPills) {
      if (!p.alive) continue;
      final double yc = game.laneY(p);
      final (double x1, double y1, double z1) =
          game.toCamera(p.x, yc + hh, z);
      final (double x2, double y2, double z2) =
          game.toCamera(p.x, yc - hh, z);
      if (z1 <= kNearPlane || z2 <= kNearPlane) continue;
      final Offset top = Offset(cx + fo * x1 / z1, cy - fo * y1 / z1);
      final Offset bottom = Offset(cx + fo * x2 / z2, cy - fo * y2 / z2);
      final double pr = fo * r * 2 / (z1 + z2);
      canvas.drawLine(top, bottom, _pillOutline..strokeWidth = 2 * pr + 4);
      canvas.drawLine(top, bottom, _pillDim..strokeWidth = 2 * pr);
      final double frac = killT <= 0 ? 1.0 : (p.damage / killT).clamp(0.0, 1.0);
      if (frac <= 0.001) continue;
      // Damage reads as a level rising up the capsule. Drawing a short
      // round-capped line would instead render a blob at the base (a
      // zero-length round cap is a full circle) and spill past the
      // silhouette, so clip the whole capsule to everything below the
      // waterline and redraw it bright.
      final Offset axis = top - bottom;
      final double len = axis.distance;
      if (len < 1e-3) continue;
      final Offset u = axis / len; // unit vector, bottom -> top
      final Offset perp = Offset(-u.dy, u.dx);
      // Lerp between the capsule's true tips (cap centers pushed out by the
      // radius) so 0 lights nothing and 1 lights all of it.
      final Offset water = Offset.lerp(bottom - u * pr, top + u * pr, frac)!;
      final double big = size.width + size.height;
      final Path below = Path()
        ..moveTo(water.dx + perp.dx * big, water.dy + perp.dy * big)
        ..lineTo(water.dx - perp.dx * big, water.dy - perp.dy * big)
        ..lineTo(water.dx - perp.dx * big - u.dx * big,
            water.dy - perp.dy * big - u.dy * big)
        ..lineTo(water.dx + perp.dx * big - u.dx * big,
            water.dy + perp.dy * big - u.dy * big)
        ..close();
      canvas.save();
      canvas.clipPath(below);
      canvas.drawLine(top, bottom, _pillCore..strokeWidth = 2 * pr);
      canvas.restore();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    game.arena = size;
    canvas.drawRect(Offset.zero & size, _bgPaint);
    _paintWalls(canvas, size);

    // REACTIVE / STRAFE: a dim floor grid plus vertical wall lines, so both
    // depth and the orbiting target's direction changes are readable against
    // fixed refs. Under movement they also carry the parallax.
    if (game.scenario == 2 || game.scenario == 7) {
      for (final (double ax, double ay, double az, double bx, double by,
          double bz) in game.reactiveFloor) {
        _worldLine(canvas, size, ax, ay, az, bx, by, bz, _gridPaint);
      }
      for (final (double ax, double ay, double az, double bx, double by,
          double bz) in game.reactiveWallGrid) {
        _worldLine(canvas, size, ax, ay, az, bx, by, bz, _wallGridPaint);
      }
    }

    // STRAFE: mark the circle the player is confined to, otherwise the limit
    // is an invisible wall.
    if (game.hasMovement) _paintBoundRing(canvas, size);

    // The room edge lines.
    for (final (double ax, double ay, double az, double bx, double by,
        double bz) in (switch (game.scenario) {
      0 || 3 || 6 => _roomCubes,
      8 => game.switchRoom,
      2 || 7 => game.reactiveRoom,
      _ => _roomFloat,
    })) {
      _worldLine(canvas, size, ax, ay, az, bx, by, bz, _edgePaint);
    }

    final double cx = size.width / 2, cy = size.height / 2;

    if (settings.showFps && game.fps > 0) {
      final TextPainter fps = _fpsText.of('${game.fps.round()} FPS');
      fps.paint(canvas, Offset(20, size.height - fps.height - 16));
    }

    if (!game.started) {
      final TextPainter tp = _promptText.of('点击开火键开始');
      tp.paint(canvas, Offset(cx - tp.width / 2, cy - tp.height / 2 - 70));
    }

    if (game.scenario == 1 || game.scenario == 4 || game.scenario == 5) {
      _paintSphere(canvas, size);
    } else if (game.scenario == 2 || game.scenario == 7) {
      _paintPill(canvas, size);
    } else if (game.scenario == 8) {
      _paintSwitchPills(canvas, size);
    } else {
      // Static targets, far-to-near (they share a wall plane, so
      // center-distance ordering is fine).
      final List<TargetCube> ordered = List.of(game.targets)
        ..sort((a, b) {
          final double da = a.x * a.x + a.y * a.y + a.z * a.z;
          final double db = b.x * b.x + b.y * b.y + b.z * b.z;
          return db.compareTo(da);
        });
      final bool bard = game.scenario == 3;
      for (final TargetCube t in ordered) {
        if (bard) {
          _paintBardSphere(canvas, size, t);
        } else {
          _paintCube(canvas, size, t);
        }
      }
    }

    // Crosshair per player settings.
    final Offset center = Offset(cx, cy);
    drawCrosshair(canvas, center, settings);

    // X-shaped hit marker after a kill: crosshair color, half its size.
    if (game.hitT > 0) {
      final double r1 =
          (6 + settings.crosshairLength) * 0.5 * settings.crosshairScale;
      final double r0 = r1 * 0.35;
      for (final (double dx, double dy) in [
        (1.0, 1.0),
        (-1.0, 1.0),
        (1.0, -1.0),
        (-1.0, -1.0)
      ]) {
        final Offset dir = Offset(dx, dy) / math.sqrt2;
        canvas.drawLine(center + dir * r0, center + dir * r1, _fxStroke);
      }
    }

    // HUD: time bar, score top-left, clock top-center, pause top-right.
    final TextPainter score = _scoreText.of('${game.stats.score}');
    score.paint(canvas, const Offset(20, 18));
    final String clockText;
    if (game.endless) {
      final int secs = game.clock.floor();
      clockText = '∞ ${(secs ~/ 60).toString().padLeft(2, '0')}:${(secs % 60).toString().padLeft(2, '0')}';
    } else {
      final double frac = game.timeLeft / kRoundSeconds;
      canvas.drawRect(Rect.fromLTWH(0, 0, size.width * frac, 4), _accentFill);
      clockText = game.timeLeft.ceil().toString();
    }
    final TextPainter time = _timeText.of(clockText);
    time.paint(canvas, Offset((size.width - time.width) / 2, 18));

    _paintPauseButton(canvas);
    _paintFireButton(canvas);
    if (game.hasMovement) _paintMoveStick(canvas);
  }

  void _paintMoveStick(Canvas canvas) {
    final double op = game.stickOpacity.clamp(0.0, 1.0);
    if (op <= 0.01) return; // fully transparent: invisible but still usable
    final double r = game.stickR;
    final Offset base = game.stickActiveBase ?? game.stickCenter;
    drawMoveStick(canvas, base, base + game.moveInput * r, r, op);
  }

  void _paintPauseButton(Canvas canvas) {
    final Rect r = game.pauseRect;
    const double barW = 6, barH = 22;
    final Offset c = r.center;
    canvas.drawRect(
        Rect.fromCenter(
            center: c - const Offset(6.5, 0), width: barW, height: barH),
        _pauseBar);
    canvas.drawRect(
        Rect.fromCenter(
            center: c + const Offset(6.5, 0), width: barW, height: barH),
        _pauseBar);
  }

  void _paintFireButton(Canvas canvas) {
    final double op = game.fireOpacity.clamp(0.0, 1.0);
    if (op <= 0.01) return; // fully transparent: invisible but still tappable
    drawFireButton(canvas, game.fireCenter, game.fireR, op);
  }

  @override
  bool shouldRepaint(_GamePainter oldDelegate) =>
      oldDelegate.game != game ||
      oldDelegate._cubeFill.color != _cubeFill.color;
}

// ---------------------------------------------------------------------------
// Static screens — zero animation, zero CPU while idle.
// ---------------------------------------------------------------------------
ButtonStyle _buttonStyle() => OutlinedButton.styleFrom(
      foregroundColor: kMint,
      backgroundColor: kMint.withValues(alpha: .05),
      side: BorderSide(color: kMint.withValues(alpha: .55), width: 1.5),
      padding: const EdgeInsets.symmetric(horizontal: 36, vertical: 15),
      textStyle: const TextStyle(
        fontFamily: 'ChakraPetch',
        fontStyle: FontStyle.italic,
        fontSize: 17,
        fontWeight: FontWeight.w700,
        letterSpacing: 3,
      ),
      // Cut top-right / bottom-left for the B "tech panel" parallelogram look.
      shape: const BeveledRectangleBorder(
        borderRadius: BorderRadius.only(
          topRight: Radius.circular(12),
          bottomLeft: Radius.circular(12),
        ),
      ),
    );

// Body/label text for the chrome: Rajdhani, light on the dark backdrop. `size`
// and `spacing` (logical px) keep the original call sites working.
TextStyle _fgStyle(double size,
        {FontWeight weight = FontWeight.w600, double spacing = 2}) =>
    TextStyle(
      fontFamily: 'Noto Sans CJK SC',
      color: kUiText,
      fontSize: size,
      fontWeight: weight,
      letterSpacing: spacing,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

class _MenuScreen extends StatelessWidget {
  const _MenuScreen({
    required this.topRank,
    required this.onPlay,
    required this.onEndless,
    required this.onTuning,
    required this.onProfile,
    required this.onRanks,
    required this.onSettings,
  });

  final Rank? topRank;
  final VoidCallback onPlay;
  final VoidCallback onEndless;
  final VoidCallback onTuning;
  final VoidCallback onProfile;
  final VoidCallback onRanks;
  final VoidCallback onSettings;

  Widget _navButton(String label, VoidCallback onTap) => _Pressable(
        onTap: onTap,
        child: ClipPath(
          clipper: const _AngleClip(topLeft: 7, bottomRight: 7),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 9),
            decoration: BoxDecoration(
              color: kMint.withValues(alpha: .05),
              border: Border.all(color: kMint.withValues(alpha: .22), width: 1),
            ),
            child: Text(label,
                style: uiLabel(13,
                    color: const Color(0xFFBFEFE4),
                    track: 0.18,
                    weight: FontWeight.w700)),
          ),
        ),
      );

  Widget _bar() => Container(
        width: 30,
        height: 3,
        decoration: BoxDecoration(color: kMag, boxShadow: [
          BoxShadow(color: kMag.withValues(alpha: .6), blurRadius: 8),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final Color rankColor = topRank?.color ?? kUiDim;
    // No horizontal inset: a cutout sits on one short edge, so insetting only
    // that side would push the centered menu off the display's true center.
    return SafeArea(
      left: false,
      right: false,
      child: Center(
        // Scale the whole menu down uniformly when the screen is too short.
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 10),
              const _Logo(size: 72, color: kMint, glow: true),
              const SizedBox(height: 16),
              ShaderMask(
                shaderCallback: (r) => const LinearGradient(
                  colors: [Color(0xFFEAFFF8), kMint, kCyan],
                  stops: [0, .6, 1],
                ).createShader(r),
                child: Text('瞄准排位',
                    style: uiDisplay(50,
                        color: const Color(0xFFFFFFFF), track: 0.06)),
              ),
              const SizedBox(height: 14),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _bar(),
                  const SizedBox(width: 14),
                  if (topRank != null) ...[
                    RankBadge(rank: topRank, size: 20),
                    const SizedBox(width: 10),
                  ],
                  Text(topRank?.name ?? '不计段位',
                      style: uiLabel(15,
                          color: rankColor,
                          track: 0.4,
                          weight: FontWeight.w700)),
                  const SizedBox(width: 14),
                  _bar(),
                ],
              ),
              const SizedBox(height: 28),
              _GradientButton(
                  label: '开始训练',
                  onTap: onPlay,
                  width: 330,
                  height: 64,
                  fontSize: 22),
              const SizedBox(height: 14),
              _GradientButton(
                  label: '无限时间练习',
                  onTap: onEndless,
                  width: 330,
                  height: 54,
                  fontSize: 18),
              const SizedBox(height: 22),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _navButton('个人资料', onProfile),
                  const SizedBox(width: 10),
                  _navButton('段位', onRanks),
                  const SizedBox(width: 10),
                  _navButton('靶机调参', onTuning),
                  const SizedBox(width: 10),
                  _navButton('设置', onSettings),
                ],
              ),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Play — scenario browser. Each card shows the mode, its description, and the
// player's best/rank, and starts a round on tap.
// ---------------------------------------------------------------------------
class _PlayScreen extends StatelessWidget {
  const _PlayScreen({
    required this.bests,
    required this.endless,
    required this.onPick,
    required this.onBack,
  });

  final Map<int, int> bests;
  final bool endless;
  final ValueChanged<int> onPick;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader(endless ? '无限时间练习' : '开始训练', onBack),
          if (endless)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text('不限时 · 不计入排位 · 暂停后回菜单结束',
                  style: _fgStyle(12, weight: FontWeight.w400, spacing: 2)),
            ),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      for (int i = 0; i < kScenarios.length; i++) _card(i),
                      const SizedBox(height: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Click modes (CUBES / BARDPILL / DYNAMIC) are mint; tracking modes cyan.
  static bool _isClick(int i) => i == 0 || i == 3 || i == 6;

  Widget _card(int i) {
    final int best = bests[i] ?? 0;
    final Rank? rank = rankFor(best);
    final bool click = _isClick(i);
    final Color accent = click ? kMint : kCyan;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
      child: _Pressable(
        onTap: () => onPick(i),
        child: ClipPath(
          clipper: const _AngleClip(bottomRight: 18),
          child: Container(
            padding: const EdgeInsets.fromLTRB(20, 16, 24, 16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.centerLeft,
                end: Alignment.centerRight,
                colors: [
                  accent.withValues(alpha: .09),
                  accent.withValues(alpha: .02),
                ],
              ),
              border: Border(left: BorderSide(color: accent, width: 3)),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(kScenarios[i],
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: uiDisplay(22, track: 0.05)),
                          ),
                          const SizedBox(width: 12),
                          _Chip(click ? '点击' : '追踪', color: accent),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        kScenarioDesc[i],
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: uiLabel(13,
                            color: kUiDim, track: 0.0, weight: FontWeight.w500),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          RankBadge(rank: rank, size: 20),
                          const SizedBox(width: 10),
                          Text('$best', style: uiMono(15)),
                          const SizedBox(width: 6),
                          Text('最佳',
                              style: uiLabel(11, color: kUiDim, track: 0.22)),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 14),
                Icon(Icons.play_arrow, color: accent, size: 34),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Tuning — live sliders for every bot parameter, grouped by scenario. Dial
// to taste; values persist so you can read them back and bake in a default.
// ---------------------------------------------------------------------------
class _TuningScreen extends StatefulWidget {
  const _TuningScreen({
    required this.settings,
    required this.onChanged,
    required this.onBack,
  });

  final AppSettings settings;
  final VoidCallback onChanged;
  final VoidCallback onBack;

  @override
  State<_TuningScreen> createState() => _TuningScreenState();
}

class _TuningScreenState extends State<_TuningScreen> {
  Widget _paramSlider(TuneParam p) {
    final double v = widget.settings.tv(p.key);
    final String shown =
        (p.max <= 3 ? v.toStringAsFixed(2) : v.toStringAsFixed(1));
    return Column(
      children: [
        _settingsSliderRow(p.label, shown),
        SliderTheme(
          data: SliderThemeData(
            activeTrackColor: kFg,
            inactiveTrackColor: kFg.withValues(alpha: .2),
            thumbColor: kFg,
            overlayColor: kFg.withValues(alpha: .12),
            trackHeight: 2,
          ),
          child: Slider(
            value: v.clamp(p.min, p.max),
            min: p.min,
            max: p.max,
            onChanged: (nv) {
              setState(() => widget.settings.tune[p.key] = nv);
            },
            onChangeEnd: (_) => widget.onChanged(),
          ),
        ),
      ],
    );
  }

  /// Restore one scenario's params, leaving every other scenario alone. Useful
  /// because rank eligibility is per-scenario: you can be experimenting in
  /// SWITCH and want REACTIVE back to ranked without losing your experiment.
  void _resetScenario(int scenario) {
    setState(() {
      for (final TuneParam p in kTuneParams) {
        if (p.scenario == scenario) widget.settings.tune[p.key] = p.def;
      }
    });
    widget.onChanged();
  }

  Widget _group(String title, int scenario) {
    // Doubles as a rank-eligibility indicator: dimmed and inert means this
    // scenario is already at defaults, so its scores count.
    final bool isDefault = tuningIsDefault(scenario, widget.settings.tune);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 8),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: Text(title,
                    style: TextStyle(
                      color: kFg,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 5,
                    )),
              ),
              TextButton(
                onPressed: isDefault ? null : () => _resetScenario(scenario),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: Text(
                  '重置',
                  style: uiLabel(11,
                      color: isDefault ? kFg.withValues(alpha: .3) : kMag,
                      track: 0.2,
                      weight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        for (final TuneParam p in kTuneParams.where((p) => p.scenario == scenario))
          _paramSlider(p),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader('靶机调参', widget.onBack),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 14, 16, 6),
                        child: Text(
                          '仅默认参数下的成绩计入段位，自定义调参仅供练习。',
                          textAlign: TextAlign.center,
                          style: uiLabel(12, color: kMag, track: 0.14),
                        ),
                      ),
                      _group('360°漫游', 1),
                      _group('横移反应', 2),
                      _group('360°瞬移', 4),
                      _group('微动追踪', 5),
                      _group('移动方块', 6),
                      _group('走位对枪', 7),
                      _group('三轨切换', 8),
                      const SizedBox(height: 14),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            for (final TuneParam p in kTuneParams) {
                              widget.settings.tune[p.key] = p.def;
                            }
                          });
                          widget.onChanged();
                        },
                        child: Text('重置全部场景',
                            style: _fgStyle(13,
                                weight: FontWeight.w500, spacing: 3)),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsScreen extends StatelessWidget {
  const _SettingsScreen({
    required this.onCrosshair,
    required this.onColors,
    required this.onGeneral,
    required this.onHud,
    required this.onBack,
  });

  final VoidCallback onCrosshair;
  final VoidCallback onColors;
  final VoidCallback onGeneral;
  final VoidCallback onHud;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    Widget section(String label, VoidCallback onTap) => Padding(
          padding: const EdgeInsets.only(bottom: 14),
          child: SizedBox(
            width: 280,
            child: OutlinedButton(
              style: _buttonStyle(),
              onPressed: onTap,
              child: Text(label),
            ),
          ),
        );

    return SafeArea(
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 16),
              Text('设置', style: _fgStyle(24, spacing: 8)),
              const SizedBox(height: 22),
              section('准星', onCrosshair),
              section('配色', onColors),
              section('界面布局', onHud),
              section('通用', onGeneral),
              const SizedBox(height: 6),
              TextButton(
                onPressed: onBack,
                child: Text('返回',
                    style: _fgStyle(14, weight: FontWeight.w500, spacing: 4)),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
}

// Shared widgets for the settings sub-screens. ------------------------------

Widget _settingsLabel(String s) =>
    Text(s, style: _fgStyle(13, weight: FontWeight.w400, spacing: 4));

Widget _settingsSlider(
    double value, double min, double max, ValueChanged<double> set) {
  return SliderTheme(
    data: SliderThemeData(
      activeTrackColor: kFg,
      inactiveTrackColor: kFg.withValues(alpha: .2),
      thumbColor: kFg,
      overlayColor: kFg.withValues(alpha: .12),
      trackHeight: 2,
    ),
    child: Slider(value: value.clamp(min, max), min: min, max: max, onChanged: set),
  );
}

Widget _settingsSliderRow(String label, String value) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [_settingsLabel(label), Text(value, style: _fgStyle(13))],
    ),
  );
}

/// An outlined option chip; the selected one gets a solid, thicker border.
Widget _settingsChoice(String label, bool selected, VoidCallback onTap) {
  return GestureDetector(
    onTap: onTap,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        border: Border.all(
          color: selected ? kFg : kFg.withValues(alpha: .35),
          width: selected ? 2 : 1,
        ),
      ),
      child: Text(label, style: _fgStyle(13)),
    ),
  );
}

/// A label with an ON/OFF chip on the right.
Widget _settingsToggleRow(String label, bool value, VoidCallback onTap) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _settingsLabel(label),
        _settingsChoice(value ? 'ON' : '关', value, onTap),
      ],
    ),
  );
}

/// A back bar used by every sub-screen.
Widget _settingsHeader(String title, VoidCallback onBack) {
  return Row(
    children: [
      IconButton(
        onPressed: onBack,
        icon: const Icon(Icons.chevron_left, color: kMint, size: 32),
      ),
      Expanded(
        child: Center(
            child: Text(title,
                style: uiDisplay(19, track: 0.22))),
      ),
      const SizedBox(width: 46), // balance the back button
    ],
  );
}

/// Full RGB color editor: preview swatch plus three channel sliders.
class _RgbPicker extends StatelessWidget {
  const _RgbPicker({
    required this.label,
    required this.color,
    required this.onPick,
  });

  final String label;
  final Color color;
  final ValueChanged<Color> onPick;

  @override
  Widget build(BuildContext context) {
    final int r = (color.r * 255).round();
    final int g = (color.g * 255).round();
    final int b = (color.b * 255).round();

    Widget channel(String name, int v, Color Function(int) compose) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          children: [
            SizedBox(width: 16, child: Text(name, style: _fgStyle(12))),
            Expanded(
              child: _settingsSlider(
                  v.toDouble(), 0, 255, (nv) => onPick(compose(nv.round()))),
            ),
            SizedBox(
                width: 34,
                child: Text('$v',
                    textAlign: TextAlign.right, style: _fgStyle(12))),
          ],
        ),
      );
    }

    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _settingsLabel(label),
            const SizedBox(width: 12),
            Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: color,
                border: Border.all(color: kFg.withValues(alpha: .35)),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        channel('R', r, (v) => Color.fromARGB(255, v, g, b)),
        channel('G', g, (v) => Color.fromARGB(255, r, v, b)),
        channel('B', b, (v) => Color.fromARGB(255, r, g, v)),
      ],
    );
  }
}

// Crosshair section: pinned live preview, everything crosshair in one place.
class _CrosshairSettingsScreen extends StatelessWidget {
  const _CrosshairSettingsScreen({
    required this.settings,
    required this.onChanged,
    required this.onBack,
  });

  final AppSettings settings;
  final VoidCallback onChanged;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final AppSettings s = settings;
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader('准星', onBack),
          // Preview stays pinned while the controls scroll beneath it.
          Container(
            width: 220,
            height: 72,
            decoration: BoxDecoration(
              color: s.arenaBg,
              border: Border.all(color: kFg.withValues(alpha: .25)),
            ),
            child: CustomPaint(
              painter: _CrosshairPreviewPainter(
                s.crosshairColor,
                s.crosshairDot,
                s.crosshairLength,
                s.crosshairWidth,
                s.crosshairBorder,
                s.crosshairBorderColor,
                s.crosshairScale,
                s,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    children: [
                      _settingsSliderRow(
                          '缩放', '${(s.crosshairScale * 100).round()}%'),
                      _settingsSlider(s.crosshairScale, 0.5, 2.5, (v) {
                        s.crosshairScale = v;
                        onChanged();
                      }),
                      _settingsSliderRow(
                          '中心点大小', s.crosshairDot.toStringAsFixed(1)),
                      _settingsSlider(s.crosshairDot, 0, 8, (v) {
                        s.crosshairDot = v;
                        onChanged();
                      }),
                      _settingsSliderRow(
                          '长度', s.crosshairLength.toStringAsFixed(0)),
                      _settingsSlider(s.crosshairLength, 0, 30, (v) {
                        s.crosshairLength = v;
                        onChanged();
                      }),
                      _settingsSliderRow(
                          '宽度', s.crosshairWidth.toStringAsFixed(1)),
                      _settingsSlider(s.crosshairWidth, 1, 8, (v) {
                        s.crosshairWidth = v;
                        onChanged();
                      }),
                      _settingsSliderRow('描边粗细',
                          s.crosshairBorder.toStringAsFixed(1)),
                      _settingsSlider(s.crosshairBorder, 0, 4, (v) {
                        s.crosshairBorder = v;
                        onChanged();
                      }),
                      const SizedBox(height: 12),
                      _RgbPicker(
                        label: '准星颜色',
                        color: s.crosshairColor,
                        onPick: (c) {
                          s.crosshairColor = c;
                          onChanged();
                        },
                      ),
                      const SizedBox(height: 16),
                      _RgbPicker(
                        label: '描边颜色',
                        color: s.crosshairBorderColor,
                        onPick: (c) {
                          s.crosshairBorderColor = c;
                          onChanged();
                        },
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// Colors section: target and arena colors, each fully RGB-adjustable.
class _ColorsSettingsScreen extends StatelessWidget {
  const _ColorsSettingsScreen({
    required this.settings,
    required this.onChanged,
    required this.onBack,
  });

  final AppSettings settings;
  final VoidCallback onChanged;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final AppSettings s = settings;
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader('配色', onBack),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      _RgbPicker(
                        label: '目标颜色',
                        color: s.targetColor,
                        onPick: (c) {
                          s.targetColor = c;
                          onChanged();
                        },
                      ),
                      const SizedBox(height: 16),
                      _RgbPicker(
                        label: '场地背景',
                        color: s.arenaBg,
                        onPick: (c) {
                          s.arenaBg = c;
                          onChanged();
                        },
                      ),
                      const SizedBox(height: 16),
                      _RgbPicker(
                        label: '场地强调色',
                        color: s.arenaAccent,
                        onPick: (c) {
                          s.arenaAccent = c;
                          onChanged();
                        },
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// General section: sensitivity, gyro aim and diagnostics.
class _GeneralSettingsScreen extends StatelessWidget {
  const _GeneralSettingsScreen({
    required this.settings,
    required this.onChanged,
    required this.onBack,
  });

  final AppSettings settings;
  final VoidCallback onChanged;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final AppSettings s = settings;
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader('通用', onBack),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    children: [
                      const SizedBox(height: 8),
                      _settingsSliderRow(
                          '无畏契约手游·水平灵敏度', '${s.sensitivity.round()} / 300'),
                      _settingsSlider(s.sensitivity, 1, kMobileSensMax, (v) {
                        s.sensitivity = v.roundToDouble();
                        onChanged();
                      }),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          '固定速度 1:1：水平 122（手游默认值）时中央滑到屏幕边缘约转 180°，与手游「固定速度」模式一致',
                          style: _fgStyle(11, weight: FontWeight.w400, spacing: 1),
                        ),
                      ),
                      _settingsSliderRow('视野角', '${s.fov.round()}°'),
                      _settingsSlider(s.fov, 40, 120, (v) {
                        s.fov = v;
                        onChanged();
                      }),
                      _settingsSliderRow(
                          '音效音量', '${(s.volume * 100).round()}%'),
                      _settingsSlider(s.volume, 0.0, 1.0, (v) {
                        s.volume = v;
                        onChanged();
                      }),
                      const SizedBox(height: 20),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: _settingsLabel('陀螺仪'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              for (final (int mode, String label) in const [
                                (kGyroOff, '关'),
                                (kGyroAlways, '始终开启'),
                                (kGyroWhileFiring, '仅开火时'),
                              ])
                                _settingsChoice(label, s.gyroMode == mode, () {
                                  s.gyroMode = mode;
                                  onChanged();
                                }),
                            ],
                          ),
                        ),
                      ),
                      if (s.gyroMode != kGyroOff) ...[
                        const SizedBox(height: 14),
                        _settingsSliderRow('陀螺仪水平',
                            '${s.gyroSensX.round()} / 300'),
                        _settingsSlider(s.gyroSensX, 1, kMobileSensMax, (v) {
                          s.gyroSensX = v.roundToDouble();
                          onChanged();
                        }),
                        _settingsSliderRow('陀螺仪垂直',
                            '${s.gyroSensY.round()} / 300'),
                        _settingsSlider(s.gyroSensY, 1, kMobileSensMax, (v) {
                          s.gyroSensY = v.roundToDouble();
                          onChanged();
                        }),
                        const SizedBox(height: 6),
                        _settingsToggleRow('水平反转', s.gyroInvertX,
                            () {
                          s.gyroInvertX = !s.gyroInvertX;
                          onChanged();
                        }),
                        const SizedBox(height: 10),
                        _settingsToggleRow('垂直反转', s.gyroInvertY, () {
                          s.gyroInvertY = !s.gyroInvertY;
                          onChanged();
                        }),
                      ],
                      const SizedBox(height: 20),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: _settingsLabel('帧率上限'),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            for (final int hz in const [0, 60, 90, 120, 144, 240])
                              _settingsChoice(
                                  hz == 0 ? '关' : '$hz', s.fpsLimit == hz, () {
                                s.fpsLimit = hz;
                                onChanged();
                              }),
                          ],
                        ),
                      ),
                      const SizedBox(height: 20),
                      _settingsToggleRow('帧率显示', s.showFps, () {
                        s.showFps = !s.showFps;
                        onChanged();
                      }),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// HUD editor — drag the FIRE button anywhere; sliders for size and opacity.
// Future HUD buttons get edited here the same way.
// ---------------------------------------------------------------------------
class _HudEditScreen extends StatefulWidget {
  const _HudEditScreen({
    required this.settings,
    required this.onChanged,
    required this.onBack,
  });

  final AppSettings settings;
  final VoidCallback onChanged;
  final VoidCallback onBack;

  @override
  State<_HudEditScreen> createState() => _HudEditScreenState();
}

class _HudEditScreenState extends State<_HudEditScreen> {
  Widget _sliderRow(String label, String value, double v, double min,
      double max, ValueChanged<double> set) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          SizedBox(
              width: 90,
              child: Text(label,
                  style: _fgStyle(11, weight: FontWeight.w400, spacing: 2))),
          Expanded(
            child: _settingsSlider(v, min, max, (nv) {
              set(nv);
              setState(() {});
              widget.onChanged();
            }),
          ),
          SizedBox(width: 44, child: Text(value, style: _fgStyle(11))),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final AppSettings s = widget.settings;
    final Size size = MediaQuery.sizeOf(context);
    final double r =
        (size.shortestSide * 0.115 * s.fireScale).clamp(28.0, 200.0);
    final Offset c = (s.fireX < 0 || s.fireY < 0)
        ? Offset(size.width - r - 26, size.height - r - 30)
        : Offset(
            (s.fireX * size.width).clamp(r, size.width - r),
            (s.fireY * size.height).clamp(r, size.height - r),
          );
    // Keep the button findable in the editor even at zero opacity.
    final double op = math.max(s.fireOpacity, 0.25);
    final double sr =
        (size.shortestSide * 0.16 * s.stickScale).clamp(40.0, 260.0);
    final Offset sc = (s.stickX < 0 || s.stickY < 0)
        ? Offset(sr + 26, size.height - sr - 30)
        : Offset(
            (s.stickX * size.width).clamp(sr, size.width - sr),
            (s.stickY * size.height).clamp(sr, size.height - sr),
          );
    final double sop = math.max(s.stickOpacity, 0.25);

    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: Container(color: kBg)),
        // The draggable FIRE button.
        Positioned(
          left: c.dx - r,
          top: c.dy - r,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) {
              setState(() {
                s.fireX = ((c.dx + d.delta.dx) / size.width).clamp(0.0, 1.0);
                s.fireY = ((c.dy + d.delta.dy) / size.height).clamp(0.0, 1.0);
              });
            },
            onPanEnd: (_) => widget.onChanged(),
            child: CustomPaint(
              size: Size.square(r * 2),
              painter: _FireButtonPreviewPainter(op),
            ),
          ),
        ),
        // The draggable movement stick (STRAFE).
        Positioned(
          left: sc.dx - sr,
          top: sc.dy - sr,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) {
              setState(() {
                s.stickX = ((sc.dx + d.delta.dx) / size.width).clamp(0.0, 1.0);
                s.stickY = ((sc.dy + d.delta.dy) / size.height).clamp(0.0, 1.0);
              });
            },
            onPanEnd: (_) => widget.onChanged(),
            child: CustomPaint(
              size: Size.square(sr * 2),
              painter: _StickPreviewPainter(sop),
            ),
          ),
        ),
        // Control panel.
        SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 16),
              Text('自定义布局', style: _fgStyle(18, spacing: 6)),
              const SizedBox(height: 6),
              Text('拖动控件调整位置',
                  style: _fgStyle(11, weight: FontWeight.w400, spacing: 2)),
              const SizedBox(height: 12),
              _sliderRow('开火键大小', '${(s.fireScale * 100).round()}%',
                  s.fireScale, 0.6, 1.8, (v) => s.fireScale = v),
              _sliderRow('开火键透明度', '${(s.fireOpacity * 100).round()}%',
                  s.fireOpacity, 0.0, 1.0, (v) => s.fireOpacity = v),
              _sliderRow('摇杆大小', '${(s.stickScale * 100).round()}%',
                  s.stickScale, 0.6, 1.8, (v) => s.stickScale = v),
              _sliderRow(
                  '摇杆透明度',
                  '${(s.stickOpacity * 100).round()}%',
                  s.stickOpacity,
                  0.0,
                  1.0,
                  (v) => s.stickOpacity = v),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  TextButton(
                    onPressed: () {
                      setState(() {
                        s.fireX = -1;
                        s.fireY = -1;
                        s.fireScale = 1.0;
                        s.fireOpacity = 1.0;
                        s.stickX = -1;
                        s.stickY = -1;
                        s.stickScale = 1.0;
                        s.stickOpacity = 1.0;
                      });
                      widget.onChanged();
                    },
                    child: Text('重置',
                        style:
                            _fgStyle(13, weight: FontWeight.w500, spacing: 4)),
                  ),
                  const SizedBox(width: 24),
                  TextButton(
                    onPressed: widget.onBack,
                    child: Text('完成',
                        style:
                            _fgStyle(13, weight: FontWeight.w500, spacing: 4)),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// Movement-stick preview for the HUD editor: base ring with the thumb
/// resting at center.
class _StickPreviewPainter extends CustomPainter {
  _StickPreviewPainter(this.opacity);

  final double opacity;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    drawMoveStick(canvas, c, c, size.shortestSide / 2, opacity);
  }

  @override
  bool shouldRepaint(_StickPreviewPainter oldDelegate) =>
      oldDelegate.opacity != opacity;
}

class _FireButtonPreviewPainter extends CustomPainter {
  _FireButtonPreviewPainter(this.opacity);

  final double opacity;

  @override
  void paint(Canvas canvas, Size size) => drawFireButton(
      canvas, size.center(Offset.zero), size.shortestSide / 2, opacity);

  @override
  bool shouldRepaint(_FireButtonPreviewPainter oldDelegate) =>
      oldDelegate.opacity != opacity;
}

class _CrosshairPreviewPainter extends CustomPainter {
  // The value fields exist only so shouldRepaint can detect changes to the
  // (mutable, shared) settings object between frames.
  _CrosshairPreviewPainter(this.color, this.dot, this.length, this.width,
      this.border, this.borderColor, this.scale, this.settings);

  final Color color;
  final double dot;
  final double length;
  final double width;
  final double border;
  final Color borderColor;
  final double scale;
  final AppSettings settings;

  @override
  void paint(Canvas canvas, Size size) {
    drawCrosshair(canvas, size.center(Offset.zero), settings);
  }

  @override
  bool shouldRepaint(_CrosshairPreviewPainter oldDelegate) =>
      oldDelegate.color != color ||
      oldDelegate.dot != dot ||
      oldDelegate.length != length ||
      oldDelegate.width != width ||
      oldDelegate.border != border ||
      oldDelegate.borderColor != borderColor ||
      oldDelegate.scale != scale;
}

class _ResultsScreen extends StatelessWidget {
  const _ResultsScreen({
    required this.stats,
    required this.best,
    required this.ranked,
    required this.onReplay,
    required this.onMenu,
  });

  final RoundStats stats;
  final int best;
  final bool ranked;
  final VoidCallback onReplay;
  final VoidCallback onMenu;

  @override
  Widget build(BuildContext context) {
    final bool isBest = ranked && stats.score >= best && stats.score > 0;
    final Rank? rank = rankFor(stats.score);
    final Rank? next = nextRankFor(stats.score);
    final Color rankColor = rank?.color ?? kUiDim;
    return SafeArea(
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(height: 18),
              if (isBest)
                ClipPath(
                  clipper: const _AngleClip(topLeft: 8, bottomRight: 8),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(16, 7, 16, 8),
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                          colors: [Color(0xFFFFC83D), Color(0xFFFF8A3D)]),
                    ),
                    child: Text('★ 新纪录',
                        style: uiDisplay(15,
                            color: const Color(0xFF1A0C12), track: 0.16)),
                  ),
                )
              else if (!ranked)
                ClipPath(
                  clipper: const _AngleClip(topLeft: 8, bottomRight: 8),
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(16, 7, 16, 8),
                    decoration: BoxDecoration(
                      border: Border.all(color: kMag, width: 1.4),
                      color: kMag.withValues(alpha: 0.12),
                    ),
                    child: Text('⚠ 自定义调参 · 不计段位',
                        style: uiDisplay(14, color: kMag, track: 0.16)),
                  ),
                )
              else
                Text('本局结束',
                    style: uiDisplay(18, color: kUiDim, track: 0.2)),
              const SizedBox(height: 18),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      ShaderMask(
                        shaderCallback: (r) => const LinearGradient(
                          colors: [Color(0xFFFFFFFF), kMint, kCyan],
                          stops: [0, .55, 1],
                        ).createShader(r),
                        child: TweenAnimationBuilder<double>(
                          tween:
                              Tween(begin: 0, end: stats.score.toDouble()),
                          duration: const Duration(milliseconds: 650),
                          curve: Curves.easeOutCubic,
                          builder: (c, v, _) => Text('${v.round()}',
                              style: uiMono(96,
                                  color: const Color(0xFFFFFFFF),
                                  weight: FontWeight.w800)),
                        ),
                      ),
                      Text('得分', style: uiLabel(13, color: kUiDim, track: 0.5)),
                    ],
                  ),
                  const SizedBox(width: 34),
                  // Existing per-rank badge art, kept as-is — revealed with a
                  // scale-in pop.
                  TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: 1),
                    duration: const Duration(milliseconds: 520),
                    curve: Curves.easeOutBack,
                    builder: (c, t, child) => Opacity(
                      opacity: t.clamp(0.0, 1.0),
                      child: Transform.scale(scale: 0.7 + 0.3 * t, child: child),
                    ),
                    child: Column(
                      children: [
                        RankBadge(rank: rank, size: 92),
                        const SizedBox(height: 8),
                        Text(rank?.name ?? '不计段位',
                            style: uiLabel(16,
                                color: rankColor,
                                track: 0.28,
                                weight: FontWeight.w700)),
                      ],
                    ),
                  ),
                ],
              ),
              if (!ranked) ...[
                const SizedBox(height: 10),
                Text('将调参恢复默认即可计入此模式段位',
                    style: uiLabel(12, color: kMag, track: 0.22)),
              ] else if (next != null) ...[
                const SizedBox(height: 10),
                Text('下一级：${next.name}（${next.threshold} 分）',
                    style: uiLabel(12, color: kUiDim, track: 0.22)),
              ],
              const SizedBox(height: 22),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _statTile('命中', '${stats.hits}', kUiText),
                  const SizedBox(width: 12),
                  _statTile('命中率',
                      '${(stats.accuracy * 100).toStringAsFixed(0)}%', kCyan),
                  const SizedBox(width: 12),
                  _statTile('平均毫秒', stats.avgKillMs.toStringAsFixed(0), kMag),
                ],
              ),
              const SizedBox(height: 24),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _GhostButton(label: '菜单', onTap: onMenu, width: 170),
                  const SizedBox(width: 16),
                  _GradientButton(
                      label: '再来一局',
                      onTap: onReplay,
                      width: 200,
                      height: 56,
                      fontSize: 18),
                ],
              ),
              const SizedBox(height: 18),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statTile(String label, String value, Color color) {
    return ClipPath(
      clipper: const _AngleClip(topLeft: 6, bottomRight: 6),
      child: Container(
        width: 150,
        padding: const EdgeInsets.symmetric(vertical: 13),
        decoration: BoxDecoration(
          color: color.withValues(alpha: .06),
          border: Border(top: BorderSide(color: color, width: 2)),
        ),
        child: Column(
          children: [
            Text(value, style: uiMono(24, color: color)),
            const SizedBox(height: 5),
            Text(label, style: uiLabel(11, color: kUiDim, track: 0.24)),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Ranks showcase — the full ladder, badges, and what each tier means. The
// player's current rank (best across scenarios) is highlighted.
// ---------------------------------------------------------------------------
class _RanksScreen extends StatelessWidget {
  const _RanksScreen({required this.current, required this.onBack});

  final Rank? current;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader('段位', onBack),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    children: [
                      const SizedBox(height: 4),
                      for (final Rank r in kRanks.reversed) _rankRow(r),
                      const SizedBox(height: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _rankRow(Rank r) {
    final bool isCurrent = r == current;
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 5),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        border: Border.all(
          color: isCurrent ? r.color : kFg.withValues(alpha: .18),
          width: isCurrent ? 2 : 1,
        ),
      ),
      child: Row(
        children: [
          RankBadge(rank: r, size: 46),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      r.name,
                      style: TextStyle(
                        color: r.color,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 4,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text('${r.threshold}+',
                        style: _fgStyle(12, weight: FontWeight.w400)),
                    if (isCurrent) ...[
                      const Spacer(),
                      Text('你',
                          style: TextStyle(
                            color: r.color,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 3,
                          )),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  r.blurb,
                  style: TextStyle(
                    color: kFg.withValues(alpha: .75),
                    fontSize: 12,
                    height: 1.3,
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

// ---------------------------------------------------------------------------
// Profile — rank and best score for every scenario.
// ---------------------------------------------------------------------------
class _ProfileScreen extends StatelessWidget {
  const _ProfileScreen({required this.bests, required this.onBack});

  final Map<int, int> bests;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          _settingsHeader('个人资料', onBack),
          Expanded(
            child: SingleChildScrollView(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 460),
                  child: Column(
                    children: [
                      const SizedBox(height: 12),
                      for (int i = 0; i < kScenarios.length; i++)
                        _scenarioCard(i),
                      const SizedBox(height: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _scenarioCard(int i) {
    final int best = bests[i] ?? 0;
    final Rank? rank = rankFor(best);
    final Rank? next = nextRankFor(best);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 8),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        border: Border.all(color: kFg.withValues(alpha: .3)),
      ),
      child: Row(
        children: [
          RankBadge(rank: rank, size: 64),
          const SizedBox(width: 20),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(kScenarios[i], style: _fgStyle(18, spacing: 5)),
                const SizedBox(height: 4),
                Text(
                  rank?.name ?? '不计段位',
                  style: TextStyle(
                    color: rank?.color ?? kFg.withValues(alpha: .5),
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 4,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  next == null
                      ? '最佳 $best — 已达最高段位'
                      : '最佳 $best — 距 ${next.name} 还差 ${next.threshold - best} 分',
                  style: _fgStyle(11, weight: FontWeight.w400, spacing: 2),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Aim Ranked mark: a reticle ring with four ticks and a rank chevron at the
/// center — "aim" (reticle) meeting "ranked" (the upward chevron).
class _Logo extends StatelessWidget {
  const _Logo({required this.size, this.color = kFg, this.glow = false});

  final double size;
  final Color color;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
        size: Size.square(size), painter: _LogoPainter(color, glow));
  }
}

class _LogoPainter extends CustomPainter {
  _LogoPainter(this.color, this.glow);
  final Color color;
  final bool glow;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final Paint fill = Paint()..color = color;
    if (glow) {
      // Soft outer glow: same shapes, blurred, drawn underneath.
      final Paint g = Paint()
        ..color = color.withValues(alpha: .55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6);
      _draw(canvas, size, g, g);
    }
    _draw(canvas, size, stroke, fill);
  }

  void _draw(Canvas canvas, Size size, Paint stroke, Paint fill) {
    final Offset c = size.center(Offset.zero);
    final double r = size.shortestSide / 2 - 2;
    // Reticle ring.
    canvas.drawCircle(c, r * 0.82, stroke);
    // Four ticks, gapped from the ring inward.
    for (final double a in [0, math.pi / 2, math.pi, 3 * math.pi / 2]) {
      final Offset dir = Offset(math.cos(a), math.sin(a));
      canvas.drawLine(c + dir * (r * 0.82), c + dir * r, stroke);
    }
    // Centered rank chevron (points up).
    final double w = r * 0.42, h = r * 0.30;
    final Path chevron = Path()
      ..moveTo(c.dx - w, c.dy + h * 0.6)
      ..lineTo(c.dx, c.dy - h)
      ..lineTo(c.dx + w, c.dy + h * 0.6);
    canvas.drawPath(chevron, stroke);
    // Small dot beneath, completing the reticle center.
    canvas.drawCircle(c + Offset(0, r * 0.42), r * 0.07, fill);
  }

  @override
  bool shouldRepaint(_LogoPainter old) =>
      old.color != color || old.glow != glow;
}
