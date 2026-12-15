import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stut_food_intake_project/data/intake_repository.dart';
import 'package:stut_food_intake_project/services/ble_service.dart';
import 'package:stut_food_intake_project/services/care_api.dart';
import 'package:stut_food_intake_project/services/care_link_store.dart';
import 'package:stut_food_intake_project/state/care_link_manager.dart';
import 'package:stut_food_intake_project/state/cup_connection_manager.dart';
import 'package:stut_food_intake_project/state/intake_recorder.dart';
import 'package:stut_food_intake_project/ui/app_shell.dart';
import 'package:stut_food_intake_project/ui/detection_status.dart';
import 'package:stut_food_intake_project/ui/theme.dart';

import 'fakes/fake_ble_service.dart';
import 'fakes/fake_care_server.dart';

const _cup =
    BleDeviceInfo(deviceId: 'AA:BB', deviceName: 'SmartCup-E0CE', rssi: -50);
const _other =
    BleDeviceInfo(deviceId: 'CC:DD', deviceName: 'SmartCup-0001', rssi: -40);

/// 已連結 101-1 王○明,水杯是 AA:BB(BLE 位址 58:E6:C5:12:E0:CE)。
final _linkedPrefs = <String, Object>{
  'care_server_url': FakeCareServer.base,
  'care_link_v1': jsonEncode({
    'token': FakeCareServer.token,
    'linkId': 7,
    'resident': {'id': 12, 'label': '101-1', 'name_masked': '王○明'},
    'dailyGoalMl': 1500,
    'goalEffectiveFrom': '2026-11-25',
    'linkedAtMs': 1,
    'serverUrl': FakeCareServer.base,
    'cupLocalId': 'AA:BB',
    'cupHardwareId': '58:E6:C5:12:E0:CE',
    'cupName': 'SmartCup-E0CE',
  }),
};

const _wrongCupText = '這不是 101-1 王○明 的水杯:喝水紀錄不會寫入';

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  late FakeBleService ble;
  late CupConnectionManager manager;
  late IntakeRepository repo;
  late CareLinkManager care;
  late IntakeRecorder recorder;

  /// 水杯頁(AppShell),有照護系統連結與自動記錄。
  Future<void> pumpShell(
    WidgetTester t, {
    bool linked = false,
    String? bleAddress,
  }) async {
    t.view.physicalSize = const Size(420, 900);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues(linked ? _linkedPrefs : {});
    ble = FakeBleService()
      ..devicesInRange = [_cup, _other]
      ..deviceStatus = DeviceStatus(
        batteryPercent: 80,
        firmwareVersion: const FirmwareVersion(0, 9, 10),
        bleAddress: bleAddress,
      );
    manager = CupConnectionManager(ble: ble);
    final db = AppDatabase(NativeDatabase.memory());
    repo = IntakeRepository(db);
    await t.runAsync(repo.init);
    final server = FakeCareServer();
    care = CareLinkManager(
      api: CareApi(client: server.client),
      store: CareLinkStore(),
      repo: repo,
      cups: manager,
      platform: () => 'android',
    );
    await t.runAsync(care.load);
    recorder = IntakeRecorder(
      manager: manager,
      repo: repo,
      isWrongCup: () => care.wrongCupConnected,
    )..start();
    addTearDown(() async {
      recorder.dispose();
      care.dispose();
      manager.dispose();
      ble.dispose();
      await db.close();
    });
    await t.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: AppShell(manager: manager, repo: repo, care: care, recorder: recorder),
    ));
  }

  Future<void> connect(WidgetTester t, BleDeviceInfo cup) async {
    unawaited(manager.connectTo(cup));
    for (var i = 0; i < 10 && manager.state != CupConnectionState.ready; i++) {
      await t.pump(const Duration(milliseconds: 1));
    }
    expect(manager.state, CupConnectionState.ready);
    await t.runAsync(recorder.flush);
    await t.pump();
  }

  testWidgets('偵測狀態:連線中才顯示在水位圖下方,跟著 DETECT 變', (t) async {
    await pumpShell(t);
    expect(find.text(detectionIdleText), findsNothing, reason: '沒連線不顯示');

    await connect(t, _cup);
    expect(find.text(detectionIdleText), findsOneWidget);

    ble.pushPacket(const DetectPacket(
      phase: DetectPhase.settling,
      sawDrinking: false,
      referenceHalfPercent: 100,
      currentHalfPercent: 100,
      countdownSeconds: 4,
      timestamp: 1,
    ));
    await t.pump();
    await t.pump();
    expect(find.text('計算中… 4 秒後記錄'), findsOneWidget);
    expect(find.text(detectionIdleText), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('韌體事件存進資料庫後顯示「✓ 已記錄」,點了切到飲水統計', (t) async {
    await pumpShell(t);
    await connect(t, _cup);

    ble.pushPacket(DrinkEventPacket(
      beforeHalfPercent: 120,
      afterHalfPercent: 100,
      kind: FirmwareEventKind.drink,
      sawDrinking: true,
      tooLong: false,
      timeUnknown: false,
      seq: 3,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ));
    await t.pump();
    await t.runAsync(recorder.flush);
    await t.pump();

    // 10% × 276 mL = 27.6 → 28 mL。
    final recorded = find.textContaining('✓ 已記錄:喝水 28 mL');
    expect(recorded, findsOneWidget);
    expect(t.widget<Text>(recorded).style?.color, AppColors.green);
    expect(ble.drinkAcks, [3]);

    await t.tap(recorded);
    await t.pump();
    final nav = t.widget<NavigationBar>(find.byType(NavigationBar));
    expect(nav.selectedIndex, 1);
  });

  testWidgets('錯杯:醒目的警告,不顯示「都會自動記錄」;事件不寫入', (t) async {
    await pumpShell(t, linked: true, bleAddress: '58:E6:C5:12:00:01');
    await connect(t, _other);

    expect(find.text(_wrongCupText), findsOneWidget);
    expect(find.text(detectionIdleText), findsNothing);
    expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);

    ble.pushPacket(DrinkEventPacket(
      beforeHalfPercent: 120,
      afterHalfPercent: 100,
      kind: FirmwareEventKind.drink,
      sawDrinking: true,
      tooLong: false,
      timeUnknown: false,
      seq: 4,
      timestamp: DateTime.now().millisecondsSinceEpoch ~/ 1000,
    ));
    await t.pump();
    await t.runAsync(recorder.flush);
    await t.pump();
    expect(await t.runAsync(repo.allEvents), isEmpty);
    expect(ble.drinkAcks, isEmpty);
    expect(find.textContaining('已記錄'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('連著已連結的水杯、或位址不知道:沒有警告', (t) async {
    await pumpShell(t, linked: true, bleAddress: '58:E6:C5:12:E0:CE');
    await connect(t, _cup);
    expect(find.text(_wrongCupText), findsNothing);
    expect(find.text(detectionIdleText), findsOneWidget);
  });

  testWidgets('別的水杯位址不知道(舊韌體):照舊,沒有警告', (t) async {
    await pumpShell(t, linked: true);
    await connect(t, _other);
    expect(find.text(_wrongCupText), findsNothing);
  });

  group('配對清單', () {
    Future<void> openPairing(WidgetTester t) async {
      await t.tap(find.text('配對水杯'));
      await t.pumpAndSettle();
      expect(find.text('SmartCup-0001'), findsOneWidget);
    }

    testWidgets('標出已連結的水杯;選別的水杯要先確認,取消就不連', (t) async {
      await pumpShell(t, linked: true);
      await openPairing(t);
      expect(find.text('已連結 101-1 王○明'), findsOneWidget);
      // 標記在已連結的那一列(AA:BB)。
      expect(
        find.descendant(
          of: find.widgetWithText(ListTile, 'SmartCup-E0CE'),
          matching: find.text('已連結 101-1 王○明'),
        ),
        findsOneWidget,
      );

      await t.tap(find.text('SmartCup-0001'));
      await t.pumpAndSettle();
      expect(find.text('這不是已連結的水杯'), findsOneWidget);
      expect(find.textContaining('不是 101-1 王○明 的水杯'), findsOneWidget);
      await t.tap(find.text('取消').last);
      await t.pumpAndSettle();
      expect(ble.connectCalls, isEmpty);

      await t.tap(find.text('SmartCup-0001'));
      await t.pumpAndSettle();
      await t.tap(find.text('仍要連線'));
      await t.pumpAndSettle();
      expect(ble.connectCalls, ['CC:DD']);
    });

    testWidgets('選已連結的水杯:直接連,不用確認', (t) async {
      await pumpShell(t, linked: true);
      await openPairing(t);
      await t.tap(find.text('SmartCup-E0CE'));
      await t.pumpAndSettle();
      expect(find.text('這不是已連結的水杯'), findsNothing);
      expect(ble.connectCalls, ['AA:BB']);
    });

    testWidgets('尚未連結照護系統:沒有標記,也不用確認', (t) async {
      await pumpShell(t);
      await openPairing(t);
      expect(find.textContaining('已連結 '), findsNothing);
      await t.tap(find.text('SmartCup-0001'));
      await t.pumpAndSettle();
      expect(find.text('這不是已連結的水杯'), findsNothing);
      expect(ble.connectCalls, ['CC:DD']);
    });
  });
}
