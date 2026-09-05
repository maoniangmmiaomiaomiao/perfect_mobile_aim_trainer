import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:aim_trainer/main.dart';

/// The tuning screen's per-scenario RESET buttons. The point of having one per
/// group is isolation: rank eligibility is judged per scenario, so restoring
/// REACTIVE must not disturb an experiment you have running in SWITCH.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Opens the app on the tuning screen with `tune` pre-loaded from prefs.
  Future<void> openTuning(
      WidgetTester tester, Map<String, Object> tune) async {
    SharedPreferences.setMockInitialValues(tune);
    await tester.pumpWidget(const AimTrainerApp());
    await tester.pumpAndSettle();
    await tester.tap(find.text('TUNING'));
    await tester.pumpAndSettle();
  }

  /// Reads a live slider value out of the rendered group, so the assertions see
  /// what the screen actually holds rather than a copy of the model.
  double sliderValue(WidgetTester tester, String label) {
    // Ancestors come back innermost-first, so `.first` is the one Column that
    // _paramSlider builds around this label and its slider.
    final Finder group = find
        .ancestor(of: find.text(label), matching: find.byType(Column))
        .first;
    return tester
        .widget<Slider>(
            find.descendant(of: group, matching: find.byType(Slider)))
        .value;
  }

  testWidgets('a group RESET restores only that scenario', (tester) async {
    // FLOAT (scenario 1) and SWITCH (scenario 8) both off default.
    await openTuning(tester, {
      'tune_fl_orbit': 3.0,
      'tune_sw_spread': 3.6,
    });

    expect(sliderValue(tester, 'ORBIT SPEED'), 3.0);

    // Seven groups expose params, so seven per-group RESET buttons; FLOAT is
    // first, and it is the only one we press.
    expect(find.text('RESET'), findsNWidgets(7));
    await tester.tap(find.text('RESET').first);
    await tester.pumpAndSettle();

    expect(sliderValue(tester, 'ORBIT SPEED'), kTuneDefaults['fl_orbit']);
    // SWITCH kept its custom value: the reset did not spill across groups.
    final Finder spread = find.text('LANE SPACING');
    await tester.ensureVisible(spread);
    await tester.pumpAndSettle();
    expect(sliderValue(tester, 'LANE SPACING'), 3.6);
  });

  testWidgets('RESET is inert while a group is already at defaults',
      (tester) async {
    // Only FLOAT is customised, so exactly one of the seven buttons is live.
    await openTuning(tester, {'tune_fl_orbit': 3.0});

    final List<TextButton> groupResets = tester
        .widgetList<TextButton>(find.ancestor(
          of: find.text('RESET'),
          matching: find.byType(TextButton),
        ))
        .toList();
    expect(groupResets.length, 7);
    expect(groupResets.where((b) => b.onPressed != null).length, 1);

    // Pressing it disables it, because the group is now at defaults.
    await tester.tap(find.text('RESET').first);
    await tester.pumpAndSettle();

    final TextButton floatReset = tester.widget<TextButton>(find
        .ancestor(
          of: find.text('RESET'),
          matching: find.byType(TextButton),
        )
        .first);
    expect(floatReset.onPressed, isNull);
  });

  testWidgets('RESET ALL SCENARIOS clears every group', (tester) async {
    await openTuning(tester, {
      'tune_fl_orbit': 3.0,
      'tune_re_strafe': 11.0,
      'tune_sw_spread': 3.6,
    });

    final Finder all = find.text('RESET ALL SCENARIOS');
    await tester.ensureVisible(all);
    await tester.pumpAndSettle();
    await tester.tap(all);
    await tester.pumpAndSettle();

    // Every per-group button is now inert, which is exactly the statement
    // "no scenario is off default any more".
    final List<TextButton> groupResets = tester
        .widgetList<TextButton>(find.ancestor(
          of: find.text('RESET'),
          matching: find.byType(TextButton),
        ))
        .toList();
    expect(groupResets.every((b) => b.onPressed == null), isTrue);
  });
}
