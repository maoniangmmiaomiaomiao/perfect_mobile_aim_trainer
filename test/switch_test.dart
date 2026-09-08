// SWITCH mechanics. The kill/respawn cycle and the "damage banks" rule are
// timing-based and awkward to confirm by eye, so they are pinned here.
import 'dart:math' as math;

import 'package:aim_trainer/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

GameEngine _engine([Map<String, double>? tune]) {
  final GameEngine g = GameEngine(onFinished: (_) {})..scenario = 8;
  g.arena = const Size(1600, 720);
  g.applyTuning(tune ?? Map<String, double>.from(kTuneDefaults));
  g.started = true;
  return g;
}

/// Aim the camera straight at a pill's current center.
void _aimAt(GameEngine g, SwitchPill p) {
  final double z = g.tv('sw_dist');
  final double y = g.laneY(p);
  g.yaw = math.atan2(p.x, z);
  g.pitch = math.atan2(y, math.sqrt(p.x * p.x + z * z));
}

void main() {
  // The kill path fires haptics, which needs a binding to swallow the channel.
  TestWidgetsFlutterBinding.ensureInitialized();

  test('three lanes sit at three distinct elevations', () {
    final GameEngine g = _engine();
    expect(g.switchPills.length, 3);
    final List<double> ys = [for (final p in g.switchPills) g.laneY(p)]..sort();
    expect(ys[1], 0, reason: 'middle lane should be at eye level');
    expect(ys[0], lessThan(0), reason: 'one lane below eye level');
    expect(ys[2], greaterThan(0), reason: 'one lane above eye level');
    // Lanes must stay visually separated rather than overlapping.
    final double pillH = 2 * (g.tv('sw_height') + g.tv('sw_size'));
    expect(g.tv('sw_spread'), greaterThan(pillH * 0.5));
  });

  /// Lowest y anywhere in the built room.
  double roomFloorOf(GameEngine g) {
    double lo = double.infinity;
    for (final wall in g.switchWalls) {
      for (final (double _, double y, double _) in wall) {
        lo = math.min(lo, y);
      }
    }
    return lo;
  }

  test('the room grows so no lane ever sinks through the floor', () {
    for (final double spread in [0.4, 1.0, 1.8, 2.6, 4.0, 5.0, 6.0]) {
      final GameEngine g =
          _engine(Map<String, double>.from(kTuneDefaults)..['sw_spread'] = spread);
      expect(roomFloorOf(g), lessThanOrEqualTo(-g.switchReach),
          reason: 'bottom pill clips the floor at spacing $spread');
      // And it never shrinks below the stock room, so the default look holds.
      expect(roomFloorOf(g), lessThanOrEqualTo(kRoomFloor + 1e-9));
    }
  });

  test('pills only move horizontally, and stay in their lane', () {
    final GameEngine g = _engine();
    final List<double> y0 = [for (final p in g.switchPills) g.laneY(p)];
    final double w = g.tv('sw_width');
    bool moved = false;
    for (int i = 0; i < 4000; i++) {
      g.update(1 / 120);
      for (final SwitchPill p in g.switchPills) {
        expect(p.x.abs(), lessThanOrEqualTo(w + 1e-9));
        if (p.x.abs() > 0.05) moved = true;
      }
    }
    expect(moved, isTrue, reason: 'pills should actually slide');
    for (int i = 0; i < g.switchPills.length; i++) {
      expect(g.laneY(g.switchPills[i]), y0[i], reason: 'elevation must be fixed');
    }
  });

  test('takes the tuned kill time of held trigger to kill, then respawns', () {
    final GameEngine g = _engine();
    // Freeze horizontal motion so the crosshair stays on the pill.
    g.tune['sw_speed'] = 0.0;
    final SwitchPill p = g.switchPills[1]; // eye-level lane
    _aimAt(g, p);
    g.firePressed = true;
    double t = 0;
    const double dt = 1 / 240;
    while (p.alive && t < 5) {
      g.update(dt);
      t += dt;
    }
    expect(p.alive, isFalse, reason: 'should have died');
    expect(t, closeTo(g.tv('sw_kill'), 0.05));

    // ...then comes back after the respawn delay, undamaged.
    g.firePressed = false;
    double r = 0;
    while (!p.alive && r < 5) {
      g.update(dt);
      r += dt;
    }
    expect(p.alive, isTrue);
    expect(r, closeTo(g.tv('sw_respawn'), 0.05));
    expect(p.damage, 0);
  });

  test('damage banks: leaving and returning still kills in total 1s', () {
    final GameEngine g = _engine();
    g.tune['sw_speed'] = 0.0;
    final SwitchPill p = g.switchPills[1];
    const double dt = 1 / 240;

    // Half the kill time on target...
    _aimAt(g, p);
    g.firePressed = true;
    for (double t = 0; t < g.tv('sw_kill') * 0.5; t += dt) {
      g.update(dt);
    }
    final double banked = p.damage;
    expect(banked, greaterThan(0));
    expect(p.alive, isTrue);

    // ...then look far away for a while. Banked damage must not drain.
    g.yaw = math.pi;
    for (int i = 0; i < 480; i++) {
      g.update(dt);
    }
    expect(p.damage, banked, reason: 'damage must be persistent');

    // Coming back should need only the remainder.
    _aimAt(g, p);
    double t2 = 0;
    while (p.alive && t2 < 5) {
      g.update(dt);
      t2 += dt;
    }
    expect(t2, closeTo(g.tv('sw_kill') - banked, 0.05));
  });

  test('no damage without the trigger held', () {
    final GameEngine g = _engine();
    g.tune['sw_speed'] = 0.0;
    final SwitchPill p = g.switchPills[1];
    _aimAt(g, p);
    g.firePressed = false;
    for (int i = 0; i < 480; i++) {
      g.update(1 / 240);
    }
    expect(p.damage, 0);
    expect(p.alive, isTrue);
  });

  test('only the aimed pill takes damage', () {
    final GameEngine g = _engine();
    g.tune['sw_speed'] = 0.0;
    final SwitchPill target = g.switchPills[0]; // top lane
    _aimAt(g, target);
    g.firePressed = true;
    for (int i = 0; i < 120; i++) {
      g.update(1 / 240);
    }
    expect(target.damage, greaterThan(0));
    for (final SwitchPill other in g.switchPills) {
      if (identical(other, target)) continue;
      expect(other.damage, 0, reason: 'off-crosshair pills must be untouched');
    }
  });

  test('killing one pill leaves the other two running', () {
    final GameEngine g = _engine();
    g.tune['sw_speed'] = 0.0;
    final SwitchPill p = g.switchPills[2];
    _aimAt(g, p);
    g.firePressed = true;
    for (double t = 0; t < 5 && p.alive; t += 1 / 240) {
      g.update(1 / 240);
    }
    expect(p.alive, isFalse);
    expect(g.switchPills[0].alive, isTrue);
    expect(g.switchPills[1].alive, isTrue);
  });
}
