import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:stut_food_intake_project/data/intake_repository.dart';
import 'package:stut_food_intake_project/services/ble_service.dart';
import 'package:stut_food_intake_project/services/device_store.dart';
import 'package:stut_food_intake_project/state/cup_connection_manager.dart';
import 'package:stut_food_intake_project/state/drink_goal_sync.dart';
import 'package:stut_food_intake_project/state/intake_recorder.dart';

import 'fakes/fake_ble_service.dart';

const _cup = BleDeviceInfo(deviceId: 'AA:BB', deviceName: 'SmartCup', rssi: -50);

DeviceStatus _fw(int minor, int patch) => DeviceStatus(
    batteryPercent: 80, firmwareVersion: FirmwareVersion(0, minor, patch));

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  late FakeBleService ble;
  late CupConnectionManager manager;
  late AppDatabase db;
  late IntakeRepository repo;
  late DrinkGoalSync sync;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    ble = FakeBleService()
      ..devicesInRange = [_cup]
      ..deviceStatus = _fw(9, 2);
    manager = CupConnectionManager(ble: ble, store: DeviceStore());
    db = AppDatabase(NativeDatabase.memory());
    repo = IntakeRepository(db);
    await repo.init();
    await repo.ensureCup(_cup.deviceId, _cup.deviceName);
    await repo.setCupCapacity(_cup.deviceId, 350);
    await repo.setDailyGoal(1500);
    sync = DrinkGoalSync(manager: manager, repo: repo)..start();
  });

  tearDown(() async {
    sync.dispose();
    manager.dispose();
    ble.dispose();
    await db.close();
  });

  Future<void> settle() async {
    await pumpEventQueue();
    await sync.flush();
  }

  Future<void> connect() async {
    await manager.connectTo(_cup);
    await settle();
    expect(manager.state, CupConnectionState.ready);
  }

  // 1500 = DC 05、350 = 5E 01
  const goal1500cap350 = [0xDC, 0x05, 0x5E, 0x01];

  test('連上後寫一次目標與容量(在對時之後)', () async {
    await connect();
    expect(ble.drinkGoalWrites, [goal1500cap350]);
    expect(ble.timeSyncs, hasLength(1));
  });

  test('沒連線時不寫', () async {
    await repo.setDailyGoal(2000);
    await settle();
    expect(ble.drinkGoalWrites, isEmpty);
  });

  test('連線中改目標:再寫一次;值沒變不重寫', () async {
    await connect();
    await repo.setDailyGoal(2000);
    await settle();
    await repo.setDailyGoal(2000);
    await settle();
    expect(ble.drinkGoalWrites, [
      goal1500cap350,
      [0xD0, 0x07, 0x5E, 0x01],
    ]);
  });

  test('收到封包、狀態通知等其他變化不會重寫', () async {
    await connect();
    ble.pushStatus(_fw(9, 2));
    ble.pushPacket(const PosePacket(
        tiltDeciDegrees: 0, pose: CupPose.upright, moving: false, timestamp: 1));
    await settle();
    expect(ble.drinkGoalWrites, [goal1500cap350]);
  });

  test('連線中改杯子容量:再寫一次', () async {
    await connect();
    await repo.setCupCapacity(_cup.deviceId, 276);
    await settle();
    expect(ble.drinkGoalWrites.last, [0xDC, 0x05, 0x14, 0x01]);
  });

  test('照護系統的目標:連結時寫 Server 的目標', () async {
    await repo.applyServerGoal(1800);
    await connect();
    expect(ble.drinkGoalWrites, [
      [0x08, 0x07, 0x5E, 0x01]
    ]);
  });

  test('照護系統尚未設定目標、韌體 ≥ 0.9.2:寫 00 00 + 容量清掉舊目標', () async {
    await repo.applyServerGoal(null);
    await connect();
    expect(ble.drinkGoalWrites, [
      [0x00, 0x00, 0x5E, 0x01]
    ]);
  });

  test('照護系統尚未設定目標、韌體 0.9.1:不寫', () async {
    ble.deviceStatus = _fw(9, 1);
    await repo.applyServerGoal(null);
    await connect();
    expect(ble.drinkGoalWrites, isEmpty);
  });

  test('照護系統取消目標(連線中):韌體 ≥ 0.9.2 馬上清除', () async {
    await repo.applyServerGoal(1800);
    await connect();
    await repo.applyServerGoal(null);
    await settle();
    expect(ble.drinkGoalWrites.last, [0x00, 0x00, 0x5E, 0x01]);
  });

  test('舊韌體沒有 …06:不報錯、連線照常', () async {
    ble.hasDrinkGoal = false;
    await connect();
    await repo.setDailyGoal(2000);
    await settle();
    expect(ble.drinkGoalWrites, isEmpty);
    expect(manager.state, CupConnectionState.ready);
  });

  test('水杯回錯誤:記 log、連線照常、同樣的值不一直重試;值變了再試', () async {
    ble.drinkGoalError =
        const BleException(BleErrorCode.operationFailed, 'ATT 0x0E');
    await connect();
    expect(manager.state, CupConnectionState.ready);
    expect(sync.lastError, contains('0x0E'));
    ble.pushStatus(_fw(9, 2));
    await settle();
    ble.drinkGoalError = null;
    await repo.setDailyGoal(2000);
    await settle();
    expect(ble.drinkGoalWrites, [
      [0xD0, 0x07, 0x5E, 0x01]
    ]);
    expect(sync.lastError, isNull);
  });

  test('斷線重連:每次連線都再寫一次', () async {
    await connect();
    await manager.disconnect();
    await settle();
    await connect();
    expect(ble.drinkGoalWrites, [goal1500cap350, goal1500cap350]);
  });

  test('連上時還沒讀到版本、之後狀態通知帶 ≥ 0.9.2:那時才清除', () async {
    ble.deviceStatus = const DeviceStatus(batteryPercent: 80);
    await repo.applyServerGoal(null);
    await connect();
    expect(ble.drinkGoalWrites, isEmpty);
    ble.pushStatus(_fw(9, 2));
    await settle();
    expect(ble.drinkGoalWrites, [
      [0x00, 0x00, 0x5E, 0x01]
    ]);
  });

  test('容量由水杯決定(Device Status 滿杯容量):寫進水杯的容量跟著改,不會來回一直寫',
      () async {
    ble.deviceStatus = const DeviceStatus(
        batteryPercent: 80,
        firmwareVersion: FirmwareVersion(0, 9, 10),
        fullCupMl: 280);
    final recorder = IntakeRecorder(manager: manager, repo: repo)..start();
    addTearDown(recorder.dispose);
    await connect();
    await recorder.flush();
    await settle();

    // 1500 = DC 05、280 = 18 01
    const goal1500cap280 = [0xDC, 0x05, 0x18, 0x01];
    expect(ble.drinkGoalWrites.last, goal1500cap280);
    final writes = ble.drinkGoalWrites.length;
    expect(writes, lessThanOrEqualTo(2), reason: '最多先寫舊容量、再寫新容量');

    // 水杯再 Notify 同樣的狀態(例如電量變了):不再寫容量,也不再寫 …06。
    ble.pushStatus(const DeviceStatus(
        batteryPercent: 79,
        firmwareVersion: FirmwareVersion(0, 9, 10),
        fullCupMl: 280));
    await pumpEventQueue();
    await recorder.flush();
    await settle();
    expect(ble.drinkGoalWrites, hasLength(writes));
    expect((await repo.cup(_cup.deviceId))!.capacityMl, 280);
  });
}
