import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/intake_repository.dart';
import '../services/ble_service.dart';
import '../services/cup_protocol.dart';
import 'cup_connection_manager.dart';

/// 把每日喝水目標與杯子容量寫進水杯(…06,韌體 0.9.1 起),水杯用它決定要不要
/// 亮黃燈提醒喝水。
///
/// - 連線 Ready 後寫一次(Ready 前已經對過時、讀過 Device Status,知道韌體版本)。
/// - 連線中目標([IntakeRepository.goalMl]:已連結照護系統時是 Server 的目標,
///   否則是本機設定)或這個杯子的容量改了,再寫一次;和這次連線寫過的值一樣就不寫。
/// - 照護系統尚未設定目標:韌體 ≥ 0.9.2 寫目標 0 清掉水杯的舊目標;更舊的韌體不寫。
/// - 舊韌體沒有 …06:略過。水杯回錯誤:記 log([lastError]),同樣的值不再重試,
///   值變了或重新連線才再寫。
class DrinkGoalSync {
  DrinkGoalSync({required this.manager, required this.repo});

  final CupConnectionManager manager;
  final IntakeRepository repo;

  bool _started = false;

  /// 目前 Ready 的水杯 id;未連線時為 null。
  String? _cupId;

  /// 上次看到的「能不能清除目標」;版本晚一點才讀到時要重新判斷。
  bool _canClear = false;

  /// 這次連線已經試過的 payload(寫成功或被水杯拒絕),同樣的值不再寫。
  List<int>? _tried;

  /// 已經記過 log 的超出範圍容量(同一個值只記一次)。
  int? _loggedBadCapacity;

  /// 這次連線的水杯沒有 …06。
  bool _unsupported = false;

  Future<void> _queue = Future.value();

  /// 最近一次寫入失敗的原因;寫入成功後清掉。
  String? lastError;

  void start() {
    if (_started) return;
    _started = true;
    manager.addListener(_onManagerChanged);
    repo.addListener(_onRepoChanged);
    _onManagerChanged();
  }

  void dispose() {
    if (!_started) return;
    _started = false;
    manager.removeListener(_onManagerChanged);
    repo.removeListener(_onRepoChanged);
  }

  /// 等待排隊中的寫入完成(測試用)。
  @visibleForTesting
  Future<void> flush() async {
    Future<void> last;
    do {
      last = _queue;
      await last;
    } while (!identical(last, _queue));
  }

  void _onManagerChanged() {
    final id = manager.state == CupConnectionState.ready
        ? manager.activeDeviceId
        : null;
    final canClear = manager.deviceStatus?.firmwareCanClearDrinkGoal ?? false;
    if (id == _cupId && canClear == _canClear) return; // 封包、電量等其他變化
    if (id != _cupId) {
      _tried = null;
      _unsupported = false;
    }
    _cupId = id;
    _canClear = canClear;
    if (id != null) _schedule();
  }

  void _onRepoChanged() {
    if (_cupId != null) _schedule();
  }

  void _schedule() {
    _queue = _queue.then((_) => _sync()).catchError((Object e, StackTrace st) {
      debugPrint('[DrinkGoal] 寫入喝水目標時發生錯誤:$e\n$st');
    });
  }

  Future<void> _sync() async {
    final id = _cupId;
    if (id == null || _unsupported) return;
    final cup = await repo.cup(id);
    if (cup == null || id != _cupId) return; // 杯子還沒建好(建好時 repo 會通知)或已換杯
    final payload = CupProtocol.encodeDrinkGoal(
      dailyGoalMl: repo.goalMl,
      capacityMl: cup.capacityMl,
      canClear: _canClear,
    );
    if (payload == null) {
      final cap = cup.capacityMl;
      if ((cap < CupProtocol.cupCapacityMinMl ||
              cap > CupProtocol.cupCapacityMaxMl) &&
          cap != _loggedBadCapacity) {
        _loggedBadCapacity = cap;
        debugPrint('[DrinkGoal] 杯子容量 $cap mL 超出水杯接受的範圍,不寫喝水目標');
      }
      return;
    }
    if (_tried != null && listEquals(_tried, payload)) return;
    _tried = payload;
    try {
      final written = await manager.writeDrinkGoal(payload);
      if (id != _cupId) return;
      if (!written) {
        // 舊韌體沒有 …06,或剛好斷線(重連時會重新判斷)
        _unsupported = manager.state == CupConnectionState.ready;
        return;
      }
      lastError = null;
    } on BleException catch (e) {
      lastError = e.message;
      debugPrint('[DrinkGoal] 水杯不接受喝水目標 $payload:${e.message}');
    }
  }
}
