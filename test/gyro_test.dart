// Gyro aim. The native bridges hand Dart screen-space radians, so what's left
// to pin here is the filter (noise smoothed, real motion untouched), the
// engine's turn gating, and settings persistence.
import 'package:aim_trainer/main.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const double _dt = 1 / 200; // the native sample rate

/// Feeds a constant rate for [seconds] and returns the total output angle.
(double, double) _integrate(
    GyroFilter f, double yawRate, double pitchRate, double seconds) {
  double yaw = 0, pitch = 0;
  final int n = (seconds / _dt).round();
  for (int i = 0; i < n; i++) {
    final (double y, double p) = f.apply(yawRate * _dt, pitchRate * _dt, _dt);
    yaw += y;
    pitch += p;
  }
  return (yaw, pitch);
}

void main() {
  test('fast rotation passes through 1:1 with no lag', () {
    final GyroFilter f = GyroFilter();
    // 90°/s, far above the smoothing threshold: every sample is exact.
    final (double y, double p) = f.apply(1.57 * _dt, -0.8 * _dt, _dt);
    expect(y, closeTo(1.57 * _dt, 1e-12));
    expect(p, closeTo(-0.8 * _dt, 1e-12));
  });

  test('slow rotation is smoothed, not dropped', () {
    final GyroFilter f = GyroFilter();
    // Below threshold/2 the first sample is heavily averaged...
    final (double first, _) = f.apply(0.02 * _dt, 0, _dt);
    expect(first, lessThan(0.02 * _dt * 0.2));
    // ...but a sustained slow turn still arrives in full (no dead zone).
    final (double y, _) = _integrate(f, 0.02, 0, 2.0);
    expect(y, closeTo(0.02 * 2.0, 0.02 * 2.0 * 0.05));
  });

  test('jitter around zero is damped', () {
    final GyroFilter f = GyroFilter();
    double peak = 0;
    for (int i = 0; i < 400; i++) {
      final double rate = i.isEven ? 0.03 : -0.03; // tremor-sized noise
      final (double y, _) = f.apply(rate * _dt, 0, _dt);
      peak = y.abs() > peak ? y.abs() : peak;
    }
    expect(peak, lessThan(0.03 * _dt * 0.25));
  });

  test('no step when crossing the threshold', () {
    final GyroFilter f = GyroFilter();
    double prev = 0;
    for (double rate = 0; rate <= 0.3; rate += 0.001) {
      final (double y, _) = f.apply(rate * _dt, 0, _dt);
      final double out = y / _dt;
      expect((out - prev).abs(), lessThan(0.02));
      prev = out;
    }
  });

  test('turn applies only while the round is live, and clamps pitch', () {
    final GameEngine g = GameEngine(onFinished: (_) {});
    g.turn(0.3, 0.2);
    expect(g.yaw, closeTo(0.3, 1e-12));
    expect(g.pitch, closeTo(0.2, 1e-12));

    g.turn(0, 10);
    expect(g.pitch, kPitchLimit);

    g.paused = true;
    g.turn(1, -1);
    expect(g.yaw, closeTo(0.3, 1e-12));
    expect(g.pitch, kPitchLimit);
  });

  test('gyro settings persist', () async {
    SharedPreferences.setMockInitialValues({});
    final AppSettings a = AppSettings()
      ..gyroMode = kGyroWhileFiring
      ..gyroSensX = 2.4
      ..gyroSensY = 0.7
      ..gyroInvertY = true;
    await a.save();

    final AppSettings b = AppSettings();
    await b.load();
    expect(b.gyroMode, kGyroWhileFiring);
    expect(b.gyroSensX, 2.4);
    expect(b.gyroSensY, 0.7);
    expect(b.gyroInvertX, false);
    expect(b.gyroInvertY, true);
  });

  test('gyro is off by default', () async {
    SharedPreferences.setMockInitialValues({});
    final AppSettings s = AppSettings();
    await s.load();
    expect(s.gyroMode, kGyroOff);
  });
}
