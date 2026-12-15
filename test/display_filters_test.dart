import 'package:flutter_test/flutter_test.dart';
import 'package:stut_food_intake_project/services/ble_service.dart';
import 'package:stut_food_intake_project/state/display_filters.dart';

void main() {
  test('還沒收到水位 → null;第一筆不論來源都直接採用', () {
    expect(WaterDisplayFilter().fraction, isNull);
    expect((WaterDisplayFilter()..onLive(0.3)).fraction, 0.3);
    expect((WaterDisplayFilter()..onStable(0.4)).fraction, 0.4);
  });

  test('即時水位:變化 ≥ 1.5% 才跟上,小幅來回不改變顯示', () {
    final f = WaterDisplayFilter()..onStable(0.48);
    for (final v in [0.485, 0.49, 0.475, 0.494, 0.47]) {
      f.onLive(v);
      expect(f.fraction, 0.48, reason: '$v 是放著不動的抖動');
    }
    f.onLive(0.52); // 倒水
    expect(f.fraction, 0.52);
    f.onLive(0.40); // 喝完放下
    expect(f.fraction, 0.40);
  });

  test('穩定水位換值就對齊;每秒重送同一個值不會蓋掉即時水位', () {
    final f = WaterDisplayFilter()..onStable(0.5);
    f.onLive(0.7);
    f.onStable(0.5); // 韌體還在等穩定,照送舊值
    expect(f.fraction, 0.7);
    f.onStable(0.69); // 穩定了
    expect(f.fraction, 0.69);
    f.onLive(0.695); // 和穩定值差一點點 → 不動
    expect(f.fraction, 0.69);
  });

  test('reset 清掉', () {
    final f = WaterDisplayFilter()
      ..onStable(0.5)
      ..reset();
    expect(f.fraction, isNull);
    f.onStable(0.5); // reset 後同一個值也算新的
    expect(f.fraction, 0.5);
  });

  group('AttitudeDisplayFilter', () {
    AttitudePacket a(double pitch, double roll) => AttitudePacket(
        pitchDeciDegrees: (pitch * 10).round(),
        rollDeciDegrees: (roll * 10).round(),
        timestamp: 0);

    test('放在桌上的小幅雜訊(< 3°)不改變顯示', () {
      final f = AttitudeDisplayFilter()..onAttitude(a(0.4, -0.3));
      for (final (p, r) in [(1.2, 0.5), (-1.5, 1.9), (2.0, -2.0), (0.0, 2.6)]) {
        f.onAttitude(a(p, r));
        expect(f.attitude!.pitchDegrees, 0.4, reason: '($p, $r)');
        expect(f.attitude!.rollDegrees, -0.3);
      }
    });

    test('pitch 或 roll 變化 ≥ 3° → 整組換成新值', () {
      final f = AttitudeDisplayFilter()..onAttitude(a(0, 0));
      f.onAttitude(a(0.5, 3.0));
      expect(f.attitude!.rollDegrees, 3.0);
      expect(f.attitude!.pitchDegrees, 0.5);
      f.onAttitude(a(40, 3.0)); // 拿起來喝
      expect(f.attitude!.pitchDegrees, 40);
    });

    test('reset 清掉', () {
      final f = AttitudeDisplayFilter()
        ..onAttitude(a(1, 1))
        ..reset();
      expect(f.attitude, isNull);
    });
  });
}
