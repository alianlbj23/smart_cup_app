import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stut_food_intake_project/ui/battery_badge.dart';

void main() {
  group('BatteryBadge.iconFor 充電中', () {
    test('充電中一律顯示充電圖示,不管電量多少', () {
      for (final p in [null, 5, 30, 80, 100]) {
        expect(BatteryBadge.iconFor(p, charging: true),
            Icons.battery_charging_full,
            reason: 'percent $p');
      }
    });

    test('沒在充電:圖示照電量,和以前一樣', () {
      expect(BatteryBadge.iconFor(80), Icons.battery_5_bar);
      expect(BatteryBadge.iconFor(80, charging: false), Icons.battery_5_bar);
      expect(BatteryBadge.iconFor(10, charging: false), Icons.battery_alert);
      expect(BatteryBadge.iconFor(null, charging: false), Icons.battery_unknown);
    });
  });

  Widget wrap(Widget child) =>
      MaterialApp(home: Scaffold(body: Center(child: child)));

  testWidgets('充電中:圖示換成充電、小字寫「充電中」', (tester) async {
    await tester.pumpWidget(wrap(const BatteryBadge(percent: 45, charging: true)));
    expect(find.byIcon(Icons.battery_charging_full), findsOneWidget);
    expect(find.text('45%'), findsOneWidget);
    expect(find.text('充電中'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('^電量 45%,充電中')), findsOneWidget);
  });

  testWidgets('沒在充電:維持原本的「電量」', (tester) async {
    await tester.pumpWidget(wrap(const BatteryBadge(percent: 45)));
    expect(find.byIcon(Icons.battery_charging_full), findsNothing);
    expect(find.text('電量'), findsOneWidget);
    expect(find.text('充電中'), findsNothing);
  });

  testWidgets('電量未知但在充電:顯示充電中', (tester) async {
    await tester.pumpWidget(wrap(const BatteryBadge(percent: null, charging: true)));
    expect(find.byIcon(Icons.battery_charging_full), findsOneWidget);
    expect(find.text('--'), findsOneWidget);
    expect(find.text('充電中'), findsOneWidget);
  });
}
