import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stut_food_intake_project/data/intake_repository.dart';
import 'package:stut_food_intake_project/services/ble_service.dart';
import 'package:stut_food_intake_project/services/device_store.dart';
import 'package:stut_food_intake_project/state/cup_connection_manager.dart';
import 'package:stut_food_intake_project/state/intake_recorder.dart';
import 'package:stut_food_intake_project/ui/detection_status.dart';
import 'package:stut_food_intake_project/ui/theme.dart';

import 'fakes/fake_ble_service.dart';

const _cup = BleDeviceInfo(deviceId: 'AA:BB', deviceName: 'SmartCup', rssi: -50);

void main() {
  late FakeBleService ble;
  late CupConnectionManager manager;
  var booted = false;

  Future<void> connect({FirmwareVersion? firmware}) async {
    SharedPreferences.setMockInitialValues({});
    ble = FakeBleService()
      ..devicesInRange = [_cup]
      ..deviceStatus =
          DeviceStatus(batteryPercent: 80, firmwareVersion: firmware);
    manager = CupConnectionManager(ble: ble, store: DeviceStore());
    booted = true;
    await manager.connectTo(_cup);
    await pumpEventQueue();
    expect(manager.state, CupConnectionState.ready);
  }

  tearDown(() {
    if (!booted) return;
    booted = false;
    manager.dispose();
    ble.dispose();
  });

  /// 剛收到封包的時候。
  DateTime now() => DateTime.now();

  DetectionLine? line({IntakeNotice? notice, DateTime? at, int capacity = 280}) =>
      detectionLineFor(
        manager: manager,
        now: at ?? now(),
        capacityMl: capacity,
        notice: notice,
      );

  Future<void> detect(
    DetectPhase phase, {
    bool sawDrinking = false,
    int reference = 100,
    int current = 100,
    int? countdown,
  }) async {
    ble.pushPacket(DetectPacket(
      phase: phase,
      sawDrinking: sawDrinking,
      referenceHalfPercent: reference,
      currentHalfPercent: current,
      countdownSeconds: countdown,
      timestamp: 1,
    ));
    await pumpEventQueue();
  }

  group('新韌體(DETECT)', () {
    setUp(() => connect(firmware: const FirmwareVersion(0, 9, 10)));

    test('還沒收到 DETECT、或 idle:平常的「偵測中」,灰色', () async {
      expect(line()?.text, detectionIdleText);
      expect(line()?.tone, DetectionTone.idle);
      await detect(DetectPhase.idle);
      expect(line()?.text, '偵測中 · 拿起來喝或倒水都會自動記錄');
    });

    test('拿起來:放回桌上後記錄;有喝的動作再加一句', () async {
      await detect(DetectPhase.lifted);
      expect(line()?.text, '杯子拿起來了 · 放回桌上後記錄');
      expect(line()?.tone, DetectionTone.active);
      await detect(DetectPhase.lifted, sawDrinking: true);
      expect(line()?.text, '杯子拿起來了 · 放回桌上後記錄 · 偵測到喝水動作');
    });

    test('計算中:有倒數就顯示秒數', () async {
      await detect(DetectPhase.settling, countdown: 3);
      expect(line()?.text, '計算中… 3 秒後記錄');
      await detect(DetectPhase.settling);
      expect(line()?.text, '計算中…');
    });

    test('加水、水位下降:估算 mL = 水位差 × 容量,取到 10 mL', () async {
      // 50% → 75%:25% × 280 = 70 mL。
      await detect(DetectPhase.risePending,
          reference: 100, current: 150, countdown: 5);
      expect(line()?.text, '偵測到加水 +約 70 mL · 水位穩定後記錄(還要 5 秒)');

      // 50% → 40%:10% × 280 = 28 → 30 mL。
      await detect(DetectPhase.dropPending,
          reference: 100, current: 80, countdown: 12);
      expect(line()?.text, '偵測到水位下降 −約 30 mL · 確認中(還要 12 秒)');

      await detect(DetectPhase.dropPending, reference: 100, current: 80);
      expect(line()?.text, '偵測到水位下降 −約 30 mL · 確認中');

      // 很小的變化不顯示「約 0 mL」。
      await detect(DetectPhase.dropPending, reference: 100, current: 99);
      expect(line()?.text, startsWith('偵測到水位下降 −約 10 mL'));
    });

    test('校正中', () async {
      await detect(DetectPhase.paused);
      expect(line()?.text, '校正中,暫停記錄');
    });

    test('沒有明顯變化:顯示約 4 秒,韌體接著送 idle 也一樣;之後回到偵測中', () async {
      await detect(DetectPhase.resultNone);
      await detect(DetectPhase.idle);
      final at = manager.latestDetectNoneAt!;
      expect(line(at: at.add(const Duration(seconds: 3)))?.text,
          '沒有明顯變化,這次不記錄');
      expect(line(at: at.add(const Duration(seconds: 4)))?.text,
          detectionIdleText);
    });

    test('進行中的階段超過 3 秒沒更新:當成平常', () async {
      await detect(DetectPhase.lifted);
      final at = manager.latestDetectAt!;
      expect(line(at: at.add(const Duration(seconds: 2)))?.tone,
          DetectionTone.active);
      expect(line(at: at.add(const Duration(seconds: 4)))?.text,
          detectionIdleText);
    });

    test('未知的階段(7):當成平常', () async {
      await detect(DetectPhase.unknown);
      expect(line()?.text, detectionIdleText);
    });

    test('「已記錄」顯示約 6 秒(綠色),但進行中的偵測優先', () async {
      final posted = now();
      final n = IntakeNotice(
        kind: IntakeKind.drink,
        ml: 80,
        eventAt: posted.subtract(const Duration(seconds: 20)),
        postedAt: posted,
      );
      final shown = line(notice: n, at: posted);
      expect(shown?.tone, DetectionTone.recorded);
      expect(shown?.text, startsWith('✓ 已記錄:喝水 80 mL'));
      expect(line(notice: n, at: posted.add(const Duration(seconds: 6)))?.text,
          detectionIdleText);

      await detect(DetectPhase.lifted);
      expect(line(notice: n)?.text, '杯子拿起來了 · 放回桌上後記錄');
    });

    test('DETECT 沒來但收過(這次連線):不改看 POSE', () async {
      await detect(DetectPhase.idle);
      ble.pushPacket(const PosePacket(
          tiltDeciDegrees: 400, pose: CupPose.tilted, moving: true, timestamp: 1));
      await pumpEventQueue();
      expect(line()?.text, detectionIdleText);
    });
  });

  group('舊韌體(沒有 DETECT):看 POSE', () {
    setUp(() => connect(firmware: const FirmwareVersion(0, 9, 6)));

    Future<void> pose(CupPose p, {bool moving = false}) async {
      ble.pushPacket(
          PosePacket(tiltDeciDegrees: 0, pose: p, moving: moving, timestamp: 1));
      await pumpEventQueue();
    }

    test('直立不動 → 偵測中;拿起(傾斜或移動)→ 拿起來了;飲用中 → 加上喝水動作', () async {
      expect(line()?.text, detectionIdleText);
      await pose(CupPose.upright);
      expect(line()?.text, detectionIdleText);
      await pose(CupPose.upright, moving: true);
      expect(line()?.text, '杯子拿起來了 · 放回桌上後記錄');
      await pose(CupPose.tilted);
      expect(line()?.text, '杯子拿起來了 · 放回桌上後記錄');
      await pose(CupPose.drinking, moving: true);
      expect(line()?.text, '杯子拿起來了 · 放回桌上後記錄 · 偵測到喝水動作');
    });

    test('姿態過期(例如休眠)→ 偵測中', () async {
      await pose(CupPose.tilted);
      final at = manager.latestPoseAt!;
      expect(line(at: at.add(const Duration(seconds: 6)))?.text,
          detectionIdleText);
    });

    test('「已記錄」一樣會顯示', () async {
      final n = IntakeNotice(
          kind: IntakeKind.refill, ml: 140, eventAt: null, postedAt: now());
      expect(line(notice: n)?.text, '✓ 已記錄:加水 140 mL');
    });
  });

  test('沒連線:不顯示', () async {
    await connect();
    await manager.disconnect();
    expect(line(), isNull);
  });

  group('「已記錄」的文字', () {
    final posted = DateTime(2026, 12, 15, 14, 7, 30);

    test('事件在這一分鐘之前開始:標出開始的時間', () {
      expect(
        recordedNoticeText(IntakeNotice(
          kind: IntakeKind.refill,
          ml: 140,
          eventAt: DateTime(2026, 12, 15, 14, 5),
          postedAt: posted,
        )),
        '✓ 已記錄:加水 140 mL(14:05)',
      );
    });

    test('剛剛(同一分鐘)或時間不明:不標時間', () {
      expect(
        recordedNoticeText(IntakeNotice(
          kind: IntakeKind.drink,
          ml: 80,
          eventAt: DateTime(2026, 12, 15, 14, 7, 10),
          postedAt: posted,
        )),
        '✓ 已記錄:喝水 80 mL',
      );
      expect(
        recordedNoticeText(IntakeNotice(
            kind: IntakeKind.drink, ml: 80, eventAt: null, postedAt: posted)),
        '✓ 已記錄:喝水 80 mL',
      );
    });

    test('補傳:合併成一句', () {
      expect(
        recordedNoticeText(IntakeNotice(
          kind: IntakeKind.drink,
          ml: 80,
          eventAt: null,
          postedAt: posted,
          replayed: 3,
        )),
        '已補上離線時的 3 筆紀錄',
      );
    });
  });

  group('DetectionStatusLine', () {
    Future<void> pump(WidgetTester t, DetectionLine line,
            {VoidCallback? onOpenStats}) =>
        t.pumpWidget(MaterialApp(
          home: Scaffold(
            body: DetectionStatusLine(line: line, onOpenStats: onOpenStats),
          ),
        ));

    testWidgets('已記錄:綠色,點了切到統計頁', (t) async {
      var opened = 0;
      await pump(t, const DetectionLine('✓ 已記錄:喝水 80 mL', DetectionTone.recorded),
          onOpenStats: () => opened++);
      final text = t.widget<Text>(find.text('✓ 已記錄:喝水 80 mL'));
      expect(text.style?.color, AppColors.green);
      await t.tap(find.text('✓ 已記錄:喝水 80 mL'));
      expect(opened, 1);
    });

    testWidgets('平常:灰色小字,點了沒反應', (t) async {
      var opened = 0;
      await pump(t, const DetectionLine(detectionIdleText, DetectionTone.idle),
          onOpenStats: () => opened++);
      final text = t.widget<Text>(find.text(detectionIdleText));
      expect(text.style?.color, AppColors.muted);
      expect(text.style?.fontSize, lessThanOrEqualTo(13));
      await t.tap(find.text(detectionIdleText));
      expect(opened, 0);
      expect(find.byType(InkWell), findsNothing);
    });
  });
}
