// STRAFE movement invariants. These are the rules the scenario is built on and
// they are hard to eyeball on a device, so they are pinned here:
//   - the player can never leave the bound ring,
//   - the bot can never be reached, at any tuning,
//   - momentum is world-space (turning must not steer you),
//   - and none of it leaks into the fixed-camera scenarios.
import 'dart:math' as math;

import 'package:aim_trainer/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

GameEngine _engine(int scenario, [Map<String, double>? tune]) {
  final GameEngine g = GameEngine(onFinished: (_) {})..scenario = scenario;
  g.arena = const Size(1600, 720);
  g.applyTuning(tune ?? Map<String, double>.from(kTuneDefaults));
  g.started = true;
  return g;
}

/// Distance from the eye to the bot's surface in the floor plane.
double _separation(GameEngine g) {
  final double dx = g.rpX - g.camX, dz = g.rpZ - g.camZ;
  return math.sqrt(dx * dx + dz * dz) - g.pillR;
}

void main() {
  test('player stays inside the ring and never reaches the bot', () {
    final GameEngine g = _engine(7);
    final math.Random rng = math.Random(7);
    double maxRadius = 0;
    double minSeparation = double.infinity;
    for (int i = 0; i < 20000; i++) {
      if (i % 17 == 0) {
        // Includes over-deflection, which setMoveInput must normalize.
        g.setMoveInput(
            Offset(rng.nextDouble() * 2 - 1, rng.nextDouble() * 2 - 1) * 1.5);
      }
      if (i % 53 == 0) g.yaw += rng.nextDouble() * 2 - 1;
      g.update(1 / 120);
      maxRadius =
          math.max(maxRadius, math.sqrt(g.camX * g.camX + g.camZ * g.camZ));
      minSeparation = math.min(minSeparation, _separation(g));
    }
    expect(maxRadius, lessThanOrEqualTo(g.moveBound + 1e-9));
    expect(minSeparation, greaterThan(0));
  });

  test('the no-touch floor holds when tuning fights it', () {
    // Biggest ring against the closest, slowest bot: mv_distmin is well below
    // the ring, so only the floor keeps the two apart.
    final Map<String, double> t = Map<String, double>.from(kTuneDefaults)
      ..['mv_bound'] = 8.0
      ..['mv_distmin'] = 2.0
      ..['mv_distmax'] = 2.0
      ..['mv_pspeed'] = 10.0;
    final GameEngine g = _engine(7, t);
    expect(g.botMinDist, greaterThan(g.moveBound));
    double minSeparation = double.infinity;
    for (int i = 0; i < 20000; i++) {
      g.setMoveInput(Offset(math.sin(i / 90), math.cos(i / 130)));
      g.yaw += 0.01;
      g.update(1 / 120);
      minSeparation = math.min(minSeparation, _separation(g));
    }
    expect(minSeparation, greaterThan(0));
  });

  test('momentum is world-space, so turning does not steer the player', () {
    final GameEngine g = _engine(7);
    g.setMoveInput(const Offset(0, -1)); // full forward
    for (int i = 0; i < 40; i++) {
      g.update(1 / 120); // stops short of the ring, so nothing is clamped
    }
    final double vx = g.mvVx, vz = g.mvVz;
    expect(math.sqrt(vx * vx + vz * vz), greaterThan(0.5));

    g.setMoveInput(Offset.zero);
    g.yaw += math.pi / 2; // whip the camera 90 degrees
    g.update(1 / 1000);
    final double cos = (vx * g.mvVx + vz * g.mvVz) /
        (math.sqrt(vx * vx + vz * vz) *
            math.sqrt(g.mvVx * g.mvVx + g.mvVz * g.mvVz));
    expect(cos, greaterThan(0.9999));
  });

  test('releasing the stick slides to a stop rather than halting', () {
    final GameEngine g = _engine(7);
    g.setMoveInput(const Offset(1, 0));
    for (int i = 0; i < 40; i++) {
      g.update(1 / 120);
    }
    final double moving = math.sqrt(g.mvVx * g.mvVx + g.mvVz * g.mvVz);
    g.setMoveInput(Offset.zero);
    g.update(1 / 120);
    final double justAfter = math.sqrt(g.mvVx * g.mvVx + g.mvVz * g.mvVz);
    expect(justAfter, lessThan(moving)); // decelerating
    expect(justAfter, greaterThan(moving * 0.5)); // but not a dead stop
  });

  test('the fixed-camera scenarios keep the eye at the origin', () {
    for (final int scenario in [0, 1, 2, 3, 4, 5, 6]) {
      final GameEngine g = _engine(scenario);
      g.setMoveInput(const Offset(1, 1));
      for (int i = 0; i < 500; i++) {
        g.update(1 / 120);
      }
      expect(g.camX, 0, reason: 'scenario $scenario moved the eye');
      expect(g.camY, 0, reason: 'scenario $scenario moved the eye');
      expect(g.camZ, 0, reason: 'scenario $scenario moved the eye');
    }
  });
}
