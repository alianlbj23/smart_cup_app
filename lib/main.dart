import 'dart:async';
import 'dart:ui' show AppExitResponse, AppExitType;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'data/intake_repository.dart';
import 'services/care_api.dart';
import 'services/care_link_store.dart';
import 'services/flutter_blue_plus_service.dart' show createBleService;
import 'services/foreground_keep_alive_service.dart'
    show createKeepAliveService;
import 'state/care_link_manager.dart';
import 'state/care_sync.dart';
import 'state/connection_keep_alive.dart';
import 'state/cup_connection_manager.dart';
import 'state/disconnect_log.dart';
import 'state/drink_goal_sync.dart';
import 'state/intake_recorder.dart';
import 'state/update_manager.dart';
import 'ui/app_shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 組裝點:BleService 實作由 createBleService() 提供,App 其餘部分只看到介面。
  final manager = CupConnectionManager(ble: createBleService());
  // 飲水紀錄存在本機 SQLite(手機/桌面為 App 資料夾內的 smart_cup.sqlite)。
  final db = AppDatabase();
  final repo = IntakeRepository(db);
  await repo.init();
  // 照護系統:讀取儲存的連結(伺服器位址、token、住民、目標)。這一步不連網;
  // 讀取失敗時記 log、當成尚未連結繼續啟動(儲存的資料不會被動到)。
  final careStore = CareLinkStore();
  final careApi = CareApi();
  final care = CareLinkManager(
      api: careApi, store: careStore, repo: repo, cups: manager);
  try {
    await care.load();
  } catch (e, st) {
    debugPrint('[main] 讀取照護系統連結失敗:$e\n$st');
  }
  // 已連結時在背景上傳紀錄、回報狀態、更新每日目標;尚未連結時不連網。
  final careSync = CareSync(
      api: careApi, link: care, repo: repo, cups: manager, store: careStore);
  // 連線時記錄喝水/加水:韌體 ≥ 0.3.0 由韌體送事件(0x07),舊韌體由 App 從水位與
  // 姿態偵測。要在 manager.init() 之前啟動,才接得到自動重連後的第一筆資料。
  // 錯杯保護:已連結照護系統而連著的確定是別的水杯時,不寫入、不回 ACK。
  final recorder = IntakeRecorder(
    manager: manager,
    repo: repo,
    isWrongCup: () => care.wrongCupConnected,
  )..start();
  // 喝水目標與杯子容量寫進水杯(…06,韌體 0.9.1 起),水杯用來決定要不要亮黃燈提醒。
  DrinkGoalSync(manager: manager, repo: repo).start();
  // 斷線紀錄(設定頁「連線紀錄」):原因、當時 App 在前景或背景、水杯是否休眠。
  final disconnectLog = DisconnectLog(
    manager: manager,
    isInBackground: () =>
        isAppInBackground(WidgetsBinding.instance.lifecycleState),
  );
  try {
    await disconnectLog.load();
  } catch (e, st) {
    debugPrint('[main] 讀取斷線紀錄失敗:$e\n$st');
  }
  disconnectLog.start();
  // Android:有水杯連線或重連中時開前景服務,螢幕關掉、切到別的 App 也不會被系統停掉。
  final keepAlive = ConnectionKeepAlive(
    manager: manager,
    service: createKeepAliveService(
      isAppInForeground: () =>
          !isAppInBackground(WidgetsBinding.instance.lifecycleState),
    ),
  )..start();
  manager.init();
  unawaited(careSync.start().catchError((Object e, StackTrace st) {
    debugPrint('[main] 照護系統同步無法啟動:$e\n$st');
  }));
  // 自動更新:啟動時與之後每 6 小時向 GitHub Releases 查詢有沒有新版(Web 沒有)。
  // 桌面版換成新版前要先結束 App:走和關閉視窗一樣的流程(下面的 onExitRequested),
  // 藍牙才會斷開。準備失敗時記 log,App 照常啟動,只是沒有更新功能。
  UpdateManager? updates;
  try {
    updates = await createUpdateManager(
      exitApp: () async {
        await ServicesBinding.instance.exitApplication(AppExitType.cancelable);
      },
    );
    updates?.start();
  } catch (e, st) {
    debugPrint('[main] 自動更新無法啟動:$e\n$st');
  }
  // 桌面版關閉視窗前先斷開藍牙:Linux 的 BlueZ 不會因為 App 結束就斷線,
  // 連線留著的話水杯不會再廣播,下次開 App 會找不到水杯。最多等 3 秒。
  AppLifecycleListener(
    // Android 12 起背景不准啟動前景服務:之前沒啟動成功的話,回到前景再試;
    // 通知權限也只能在前景詢問
    onResume: () {
      keepAlive.onAppResumed();
      // 正在等下一次重試的話,打開 App 就立刻再找一次水杯
      manager.onAppResumed();
    },
    onExitRequested: () async {
      // 前景服務停不掉也不能拖住退出;最多等 3 秒。
      await keepAlive
          .dispose()
          .timeout(const Duration(seconds: 3), onTimeout: () {});
      updates?.dispose();
      careSync.dispose();
      care.dispose();
      careApi.close();
      await manager
          .disconnect()
          .timeout(const Duration(seconds: 3), onTimeout: () {});
      await db.close();
      return AppExitResponse.exit;
    },
  );
  runApp(SmartCupApp(
    manager: manager,
    repo: repo,
    care: care,
    careSync: careSync,
    disconnectLog: disconnectLog,
    updates: updates,
    recorder: recorder,
  ));
}

class SmartCupApp extends StatelessWidget {
  const SmartCupApp({
    super.key,
    required this.manager,
    required this.repo,
    this.care,
    this.careSync,
    this.disconnectLog,
    this.updates,
    this.recorder,
  });

  final CupConnectionManager manager;
  final IntakeRepository repo;
  final IntakeRecorder? recorder;
  final CareLinkManager? care;
  final CareSync? careSync;
  final DisconnectLog? disconnectLog;
  final UpdateManager? updates;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: '智慧水杯',
      theme: buildAppTheme(),
      home: AppShell(
        manager: manager,
        repo: repo,
        care: care,
        careSync: careSync,
        disconnectLog: disconnectLog,
        updates: updates,
        recorder: recorder,
      ),
    );
  }
}
