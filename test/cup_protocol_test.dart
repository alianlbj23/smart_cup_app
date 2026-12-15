import 'package:flutter_test/flutter_test.dart';
import 'package:stut_food_intake_project/services/ble_service.dart';
import 'package:stut_food_intake_project/services/cup_protocol.dart';

void main() {
  group('Data Notify', () {
    test('解析 9 bytes little-endian payload', () {
      final p = CupProtocol.decodeData([
        0x01,
        0x78, 0x56, 0x34, 0x12, // value = 0x12345678
        0x00, 0x2F, 0x6B, 0x68, // timestamp = 0x686B2F00
      ]) as DummyDataPacket;
      expect(p.value, 0x12345678);
      expect(p.timestamp, 0x686B2F00);
    });

    test('uint32 最大值不會變成負數', () {
      final p = CupProtocol.decodeData(
          [0x01, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF])
          as DummyDataPacket;
      expect(p.value, 0xFFFFFFFF);
      expect(p.timestamp, 0xFFFFFFFF);
    });

    test('WATER_LIVE(0x08):格式同 WATER,解成獨立的 WaterLivePacket', () {
      final p = CupProtocol.decodeData(
          [0x08, 0x00, 0x00, 0x80, 0x0C, 0x10, 0x00, 0x00, 0x00]);
      expect(p, isA<WaterLivePacket>());
      expect(p, isNot(isA<WaterPacket>()));
      final live = p as WaterLivePacket;
      expect(live.fill25, 0x0800000);
      expect(live.fillPercent, closeTo(25.0, 0.0001));
      expect(live.level, 6);
      expect(live.timestamp, 16);
    });

    test('WATER:拆出 25-bit 水量與刻度', () {
      // fill25 = 0x0800000 (2^23,約 25 %),level 6 -> value = (6 << 25) | 0x0800000
      // = 0x0C800000 -> LE bytes 00 00 80 0C;timestamp 16
      final p = CupProtocol.decodeData(
          [0x02, 0x00, 0x00, 0x80, 0x0C, 0x10, 0x00, 0x00, 0x00]) as WaterPacket;
      expect(p.fill25, 0x0800000);
      expect(p.fillPercent, closeTo(25.0, 0.0001));
      expect(p.level, 6);
      expect(p.timestamp, 16);
    });

    test('WATER:空杯與滿杯', () {
      final empty = CupProtocol.decodeData(
          [0x02, 0x00, 0x00, 0x00, 0x00, 0, 0, 0, 0]) as WaterPacket;
      expect(empty.fill25, 0);
      expect(empty.fillPercent, 0);
      expect(empty.level, 0);
      // fill25 = 0x1FFFFFF, level 10 -> value = (10 << 25) | 0x1FFFFFF = 0x15FFFFFF
      final full = CupProtocol.decodeData(
          [0x02, 0xFF, 0xFF, 0xFF, 0x15, 0, 0, 0, 0]) as WaterPacket;
      expect(full.fill25, WaterPacket.fill25Max);
      expect(full.fillPercent, 100.0);
      expect(full.level, 10);
    });

    test('WATER:一個 fill25 單位的差異可被解析', () {
      final a = CupProtocol.decodeData(
          [0x02, 0x01, 0x00, 0x00, 0x00, 0, 0, 0, 0]) as WaterPacket;
      final b = CupProtocol.decodeData(
          [0x02, 0x02, 0x00, 0x00, 0x00, 0, 0, 0, 0]) as WaterPacket;
      expect(a.fill25, 1);
      expect(b.fill25, 2);
      expect(b.fillPercent, greaterThan(a.fillPercent));
    });

    test('WATER:level 超過 10 被夾住,保留位元不影響水量', () {
      // level bits = 0xF, reserved bits set, fill25 = 0
      final p = CupProtocol.decodeData(
          [0x02, 0x00, 0x00, 0x00, 0xFE, 0, 0, 0, 0]) as WaterPacket;
      expect(p.fill25, 0);
      expect(p.level, 10);
    });

    test('RAW:原始計數', () {
      final p = CupProtocol.decodeData(
          [0x03, 0x36, 0x7A, 0x04, 0x00, 0, 0, 0, 0]) as RawPacket;
      expect(p.count, 0x047A36);
    });

    test('POSE:傾斜角、姿態與移動旗標', () {
      // tilt 0x01F4 = 500 (50.0°),pose 3 drinking,moving 1
      final p = CupProtocol.decodeData(
          [0x04, 0xF4, 0x01, 0x03, 0x01, 0, 0, 0, 0]) as PosePacket;
      expect(p.tiltDeciDegrees, 500);
      expect(p.tiltDegrees, 50.0);
      expect(p.pose, CupPose.drinking);
      expect(p.moving, isTrue);
    });

    test('POSE:未定義的姿態代碼視為 unknown', () {
      final p = CupProtocol.decodeData(
          [0x04, 0x00, 0x00, 0x09, 0x00, 0, 0, 0, 0]) as PosePacket;
      expect(p.pose, CupPose.unknown);
      expect(p.moving, isFalse);
    });

    group('ATTITUDE', () {
      // value = (roll << 16) | (pitch & 0xFFFF),皆為 int16 little-endian。
      List<int> attitude(int pitch, int roll, [int ts = 7]) => [
            0x05,
            pitch & 0xFF, (pitch >> 8) & 0xFF,
            roll & 0xFF, (roll >> 8) & 0xFF,
            ts, 0, 0, 0,
          ];

      test('正值 pitch / roll 與時間戳', () {
        final p = CupProtocol.decodeData(attitude(123, 456)) as AttitudePacket;
        expect(p.pitchDeciDegrees, 123);
        expect(p.rollDeciDegrees, 456);
        expect(p.pitchDegrees, closeTo(12.3, 1e-9));
        expect(p.rollDegrees, closeTo(45.6, 1e-9));
        expect(p.timestamp, 7);
      });

      test('負值做 int16 符號延伸', () {
        // pitch -15 = 0xFFF1,roll -300 = 0xFED4
        final p = CupProtocol.decodeData(
            [0x05, 0xF1, 0xFF, 0xD4, 0xFE, 0, 0, 0, 0]) as AttitudePacket;
        expect(p.pitchDeciDegrees, -15);
        expect(p.rollDeciDegrees, -300);
        expect(p.rollDegrees, closeTo(-30.0, 1e-9));
      });

      test('邊界 ±1800,超出範圍被夾住', () {
        final edge =
            CupProtocol.decodeData(attitude(1800, -1800)) as AttitudePacket;
        expect(edge.pitchDeciDegrees, 1800);
        expect(edge.rollDeciDegrees, -1800);
        final over =
            CupProtocol.decodeData(attitude(0x7FFF, -0x8000)) as AttitudePacket;
        expect(over.pitchDeciDegrees, 1800);
        expect(over.rollDeciDegrees, -1800);
      });

      test('pitch 與 roll 互不干擾(-1 / 0)', () {
        final p = CupProtocol.decodeData(attitude(-1, 0)) as AttitudePacket;
        expect(p.pitchDeciDegrees, -1);
        expect(p.rollDeciDegrees, 0);
        final q = CupProtocol.decodeData(attitude(0, -1)) as AttitudePacket;
        expect(q.pitchDeciDegrees, 0);
        expect(q.rollDeciDegrees, -1);
      });

      test('總傾斜角 tilt = acos(cos(pitch)·cos(roll))', () {
        AttitudePacket a(int pitch, int roll) => AttitudePacket(
            pitchDeciDegrees: pitch, rollDeciDegrees: roll, timestamp: 0);
        expect(a(0, 0).tiltDegrees, closeTo(0, 1e-9));
        expect(a(0, -300).tiltDegrees, closeTo(30, 1e-9));
        expect(a(450, 0).tiltDegrees, closeTo(45, 1e-9));
        // cos60·cos60 = 0.25 -> acos(0.25) ≈ 75.52°
        expect(a(600, 600).tiltDegrees, closeTo(75.5225, 1e-3));
        expect(a(1800, 0).tiltDegrees, closeTo(180, 1e-9));
        expect(a(1800, 1800).tiltDegrees, closeTo(0, 1e-6));
        expect(a(-900, 0).tiltDegrees, closeTo(90, 1e-9));
      });
    });

    group('STATE', () {
      // value = (secondsInState << 8) | state,uint32 little-endian。
      List<int> state(int code, int seconds, [int ts = 9]) {
        final v = ((seconds & 0xFFFFFF) << 8) | (code & 0xFF);
        return [
          0x06,
          v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFF, (v >> 24) & 0xFF,
          ts, 0, 0, 0,
        ];
      }

      test('0 = 活動中、1 = 休眠中,並帶秒數與時間戳', () {
        final active = CupProtocol.decodeData(state(0, 0)) as StatePacket;
        expect(active.activity, CupActivity.active);
        expect(active.secondsInState, 0);
        expect(active.timestamp, 9);

        final dozing = CupProtocol.decodeData(state(1, 75)) as StatePacket;
        expect(dozing.activity, CupActivity.dozing);
        expect(dozing.secondsInState, 75);
      });

      test('其他狀態值視為未知,秒數照樣解出', () {
        for (final code in [2, 0x7F, 0xFF]) {
          final p = CupProtocol.decodeData(state(code, 10)) as StatePacket;
          expect(p.activity, CupActivity.unknown, reason: 'code $code');
          expect(p.secondsInState, 10);
        }
      });

      test('秒數 24-bit 邊界:最大值不溢位、不影響狀態位元', () {
        final max = CupProtocol.decodeData(
            [0x06, 0x01, 0xFF, 0xFF, 0xFF, 0, 0, 0, 0]) as StatePacket;
        expect(max.activity, CupActivity.dozing);
        expect(max.secondsInState, StatePacket.maxSecondsInState);
        expect(max.secondsInState, 0xFFFFFF);

        // 只有 bit 8 = 1 秒;bits 7..0 = 0 仍是活動中。
        final one = CupProtocol.decodeData(
            [0x06, 0x00, 0x01, 0x00, 0x00, 0, 0, 0, 0]) as StatePacket;
        expect(one.activity, CupActivity.active);
        expect(one.secondsInState, 1);

        // 只有最高位元(bit 31)= 2^23 秒。
        final top = CupProtocol.decodeData(
            [0x06, 0x00, 0x00, 0x00, 0x80, 0, 0, 0, 0]) as StatePacket;
        expect(top.secondsInState, 0x800000);
        expect(top.activity, CupActivity.active);
      });

      test('中文標籤', () {
        expect(CupActivity.active.label, '活動中');
        expect(CupActivity.dozing.label, '休眠中');
        expect(CupActivity.unknown.label, '未知');
      });
    });

    test('未知 message type 回傳 UnknownPacket 而不丟例外', () {
      final p = CupProtocol.decodeData(
          [0x7E, 0x01, 0x00, 0x00, 0x00, 0x05, 0, 0, 0]) as UnknownPacket;
      expect(p.type, 0x7E);
      expect(p.value, 1);
      expect(p.timestamp, 5);
    });

    test('長度錯誤丟出 FormatException', () {
      expect(() => CupProtocol.decodeData([0x01, 0x00]),
          throwsFormatException);
      expect(() => CupProtocol.decodeData(List.filled(10, 0)),
          throwsFormatException);
    });
  });

  group('掃描結果辨識', () {
    test('有 Service UUID 即為智慧水杯', () {
      expect(CupGatt.isSmartCup(hasService: true, name: ''), isTrue);
    });
    test('沒有 Service UUID 但名稱為 SmartCup- 開頭也算', () {
      expect(CupGatt.isSmartCup(hasService: false, name: 'SmartCup-5626'),
          isTrue);
    });
    test('兩者皆無則不是', () {
      expect(CupGatt.isSmartCup(hasService: false, name: 'MyPhone'), isFalse);
      expect(CupGatt.isSmartCup(hasService: false, name: ''), isFalse);
    });
  });

  test('Time Sync 編碼為 4 bytes little-endian Unix 秒數', () {
    expect(CupProtocol.encodeTimeSync(0x686B2F00), [0x00, 0x2F, 0x6B, 0x68]);
  });

  test('ACK 編碼', () {
    expect(CupProtocol.encodeAck(), [0x01]);
  });

  test('Device Status 解析', () {
    final s = CupProtocol.decodeDeviceStatus([87, 0, 1, 2]);
    expect(s.batteryPercent, 87);
    expect(s.batteryKnown, isTrue);
    expect(CupProtocol.decodeDeviceStatus([0, 0, 0, 0]).batteryPercent, 0);
    expect(CupProtocol.decodeDeviceStatus([100, 0, 0, 0]).batteryPercent, 100);
    expect(() => CupProtocol.decodeDeviceStatus([1, 2]),
        throwsFormatException);
  });

  test('Device Status:電量 0xFF 代表未知', () {
    final s = CupProtocol.decodeDeviceStatus([0xFF, 0, 1, 2]);
    expect(s.batteryPercent, isNull);
    expect(s.batteryKnown, isFalse);
    // 其他超出 0..100 的值同樣視為未知。
    expect(
        CupProtocol.decodeDeviceStatus([200, 0, 0, 0]).batteryKnown, isFalse);
  });

  group('Device Status:byte 10 充電旗標', () {
    // byte 0 電量、1..3 版本、4..9 BLE 位址、10 flags(bit0 充電中、bit1 判斷可信)
    List<int> status(int flags) =>
        [80, 0, 9, 0, 0x58, 0xE6, 0xC5, 0x12, 0xE0, 0xCE, flags];

    test('bit1=1、bit0=1:充電中', () {
      expect(CupProtocol.decodeDeviceStatus(status(0x03)).charging, isTrue);
    });

    test('bit1=1、bit0=0:沒有在充電', () {
      expect(CupProtocol.decodeDeviceStatus(status(0x02)).charging, isFalse);
    });

    test('bit1=0:韌體判斷不出來,當作未知', () {
      expect(CupProtocol.decodeDeviceStatus(status(0x01)).charging, isNull);
      expect(CupProtocol.decodeDeviceStatus(status(0x00)).charging, isNull);
    });

    test('保留的 bit 不影響判斷', () {
      expect(CupProtocol.decodeDeviceStatus(status(0xFB)).charging, isTrue);
      expect(CupProtocol.decodeDeviceStatus(status(0xFE)).charging, isFalse);
    });

    test('舊韌體(10 或 4 bytes)沒有 byte 10:未知', () {
      expect(CupProtocol.decodeDeviceStatus(status(0x03).sublist(0, 10)).charging,
          isNull);
      expect(CupProtocol.decodeDeviceStatus([80, 0, 9, 0]).charging, isNull);
    });

    test('加了 byte 10,其他欄位照舊', () {
      final s = CupProtocol.decodeDeviceStatus(status(0x03));
      expect(s.batteryPercent, 80);
      expect(s.bleAddress, '58:E6:C5:12:E0:CE');
      expect(s.firmwareVersion, const FirmwareVersion(0, 9, 0));
    });
  });

  group('喝水目標 …06 編碼(韌體 0.9.1 / 0.9.2)', () {
    List<int>? enc(int? goal, int cap, {bool canClear = false}) =>
        CupProtocol.encodeDrinkGoal(
            dailyGoalMl: goal, capacityMl: cap, canClear: canClear);

    test('characteristic UUID', () {
      expect(CupGatt.drinkGoal, '3c8b0006-efc1-4061-946c-e5916790df93');
    });

    test('每日目標、杯子容量各 uint16 LE:2000 / 500 → D0 07 F4 01', () {
      expect(enc(2000, 500), [0xD0, 0x07, 0xF4, 0x01]);
      expect(enc(1500, 276), [0xDC, 0x05, 0x14, 0x01]);
    });

    test('範圍的兩端都可以寫', () {
      expect(enc(100, 50), [100, 0, 50, 0]);
      expect(enc(10000, 3000), [0x10, 0x27, 0xB8, 0x0B]);
    });

    test('超出韌體範圍、舊韌體(不支援清除):不寫(null),不會截斷成別的數字', () {
      expect(enc(99, 276), isNull);
      expect(enc(10001, 276), isNull);
      expect(enc(1500, 49), isNull);
      expect(enc(1500, 3001), isNull);
    });

    test('沒有目標、韌體 ≥ 0.9.2:寫 00 00 + 容量,清掉水杯的舊目標', () {
      expect(enc(null, 276, canClear: true), [0x00, 0x00, 0x14, 0x01]);
    });

    test('沒有目標、舊韌體(不支援清除):不寫', () {
      expect(enc(null, 276), isNull);
    });

    test('清除時容量一樣要在 50～3000,否則不寫', () {
      expect(enc(null, 49, canClear: true), isNull);
      expect(enc(null, 3001, canClear: true), isNull);
    });

    test('目標超出範圍、韌體 ≥ 0.9.2:當成沒有目標,寫清除(韌體 0.9.3 建議)', () {
      for (final goal in [0, 99, 10001]) {
        expect(enc(goal, 276, canClear: true), [0x00, 0x00, 0x14, 0x01],
            reason: 'goal $goal');
      }
    });

    test('目標超出範圍、容量也超出範圍:連清除都不寫', () {
      expect(enc(99, 49, canClear: true), isNull);
    });
  });

  test('韌體 ≥ 0.9.2 才能清除喝水目標', () {
    DeviceStatus at(int minor, int patch) =>
        CupProtocol.decodeDeviceStatus([80, 0, minor, patch]);
    expect(at(9, 1).firmwareCanClearDrinkGoal, isFalse);
    expect(at(9, 2).firmwareCanClearDrinkGoal, isTrue);
    expect(at(10, 0).firmwareCanClearDrinkGoal, isTrue);
    expect(const DeviceStatus(batteryPercent: 80).firmwareCanClearDrinkGoal,
        isFalse);
  });

  group('DETECT(0x09,韌體 0.9.10 起)', () {
    /// 組一個 DETECT 封包:各欄位照協定的位元位置擺好。
    CupDataPacket detect({
      required int phase,
      bool sawDrinking = false,
      int reference = 0,
      int current = 0,
      int countdown = 63,
      int reserved = 0,
      int timestamp = 1700000000,
    }) {
      final value = phase |
          (sawDrinking ? 1 << 3 : 0) |
          (reference << 4) |
          (current << 12) |
          (countdown << 20) |
          (reserved << 26);
      return CupProtocol.decodeData([
        0x09,
        value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF,
        (value >> 24) & 0xFF,
        timestamp & 0xFF, (timestamp >> 8) & 0xFF, (timestamp >> 16) & 0xFF,
        (timestamp >> 24) & 0xFF,
      ]);
    }

    test('解成獨立的 DetectPacket(不是其他封包的子類別),各欄位依位元位置', () {
      final p = detect(
          phase: 3, sawDrinking: true, reference: 100, current: 141, countdown: 7);
      expect(p, isA<DetectPacket>());
      expect(p, isNot(isA<WaterPacket>()));
      expect(p, isNot(isA<DrinkEventPacket>()));
      final d = p as DetectPacket;
      expect(d.phase, DetectPhase.risePending);
      expect(d.sawDrinking, isTrue);
      expect(d.referenceHalfPercent, 100);
      expect(d.currentHalfPercent, 141);
      expect(d.deltaPercent, 20.5);
      expect(d.countdownSeconds, 7);
      expect(d.timestamp, 1700000000);
    });

    test('階段 0..6 對應協定;7 當成未知', () {
      final phases = [
        for (var code = 0; code < 8; code++)
          (detect(phase: code) as DetectPacket).phase,
      ];
      expect(phases, [
        DetectPhase.idle,
        DetectPhase.lifted,
        DetectPhase.settling,
        DetectPhase.risePending,
        DetectPhase.dropPending,
        DetectPhase.paused,
        DetectPhase.resultNone,
        DetectPhase.unknown,
      ]);
      expect([for (final p in phases) p.inProgress],
          [false, true, true, true, true, true, false, false]);
    });

    test('倒數 63 = 沒有倒數(null);0..62 照原值', () {
      expect((detect(phase: 2) as DetectPacket).countdownSeconds, isNull);
      expect(
          (detect(phase: 2, countdown: 0) as DetectPacket).countdownSeconds, 0);
      expect((detect(phase: 2, countdown: 62) as DetectPacket).countdownSeconds,
          62);
    });

    test('水位超過 200(100%)夾在 200;保留位元不影響解析', () {
      final d = detect(
              phase: 4, reference: 255, current: 201, countdown: 5, reserved: 0x3F)
          as DetectPacket;
      expect((d.referenceHalfPercent, d.currentHalfPercent), (200, 200));
      expect(d.phase, DetectPhase.dropPending);
      expect(d.countdownSeconds, 5);
      expect(d.sawDrinking, isFalse);
    });

    test('韌體 ≥ 0.9.10 才送 DETECT', () {
      DeviceStatus at(int minor, int patch) =>
          CupProtocol.decodeDeviceStatus([80, 0, minor, patch]);
      expect(at(9, 9).firmwareSendsDetect, isFalse);
      expect(at(9, 10).firmwareSendsDetect, isTrue);
      expect(at(10, 0).firmwareSendsDetect, isTrue);
      expect(const DeviceStatus(batteryPercent: 80).firmwareSendsDetect, isFalse);
    });
  });

  group('Device Status:byte 11..12 滿杯容量(mL)', () {
    List<int> status({int? fullMl}) => [
          80, 0, 9, 10, // 電量、版本 0.9.10
          0x58, 0xE6, 0xC5, 0x12, 0xE0, 0xCE, // BLE 位址
          0x02, // 旗標:沒在充電
          if (fullMl != null) ...[fullMl & 0xFF, fullMl >> 8],
        ];

    test('uint16 little-endian', () {
      expect(CupProtocol.decodeDeviceStatus(status(fullMl: 280)).fullCupMl, 280);
      expect(
          CupProtocol.decodeDeviceStatus(status(fullMl: 0x1234)).fullCupMl, 0x1234);
    });

    test('0 = 沒有用秤校正過', () {
      expect(CupProtocol.decodeDeviceStatus(status(fullMl: 0)).fullCupMl, 0);
    });

    test('舊韌體(長度 ≤ 11,或只多 1 byte)沒有這個欄位:null,其他欄位照常', () {
      final old = CupProtocol.decodeDeviceStatus(status());
      expect(old.fullCupMl, isNull);
      expect(old.bleAddress, '58:E6:C5:12:E0:CE');
      expect(old.charging, isFalse);
      expect(CupProtocol.decodeDeviceStatus([...status(), 0x18]).fullCupMl,
          isNull);
      expect(CupProtocol.decodeDeviceStatus([80, 0, 9, 0]).fullCupMl, isNull);
    });
  });
}
