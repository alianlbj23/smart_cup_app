/// 統計頁的資料從哪裡來(使用者 2026-12-09;合約 §2.2「過往紀錄」):
/// 今天以裝置為準(本機紀錄),過往的日子以照護系統為準(向 Server 查)。
/// 沒有連結照護系統時一律用本機紀錄。
library;

import 'package:flutter/foundation.dart';

import '../data/intake_repository.dart';
import '../services/care_api.dart';

enum StatsRange { day, week, month }

/// 統計頁向照護系統查過往紀錄用的介面([CareLinkManager] 實作;測試用假的)。
abstract interface class ServerHistory {
  /// 目前有連結照護系統(有 token)。
  bool get linked;

  /// 某一天的紀錄;連不上、逾時等以 [CareApiException] 失敗。
  Future<CareDayHistory> day(DateTime day);

  /// 包含 [anchor] 的那一週或那個月;[range] 是 `week` 或 `month`。
  Future<CarePeriodHistory> period(String range, DateTime anchor);
}

/// 這個畫面要不要向照護系統查:已連結時,除了「今天的日檢視」以外都要。
/// 週、月就算包含今天也向照護系統查,今天那一格再換成本機的數字([periodTotals])。
bool usesServer({
  required bool linked,
  required StatsRange range,
  required DateTime from,
  required DateTime today,
}) {
  if (!linked) return false;
  if (range != StatsRange.day) return true;
  return startOfDay(from).isBefore(startOfDay(today));
}

/// 照護系統的紀錄換成統計頁用的 [IntakeEvent](只拿來顯示與計算,不存進資料庫)。
/// 不認得的種類、來源或狀態略過並記 log,不讓整頁壞掉。
List<IntakeEvent> eventsFromServer(CareDayHistory day) {
  final out = <IntakeEvent>[];
  for (final e in day.events) {
    final kind = _byName(IntakeKind.values, e.kind);
    final source = switch (e.source) {
      'firmware' => IntakeSource.firmware,
      'app_auto' => IntakeSource.appAuto,
      'manual' => IntakeSource.manual,
      _ => null,
    };
    final status = _byName(IntakeStatus.values, e.status);
    if (kind == null || source == null || status == null) {
      debugPrint('[ServerHistory] 略過不認得的紀錄 #${e.id}'
          '(kind=${e.kind}, source=${e.source}, status=${e.status})');
      continue;
    }
    final local = e.time.toLocal();
    out.add(IntakeEvent(
      id: 'server:${e.id}',
      drinkerId: '',
      kind: kind,
      ml: e.ml,
      startedAtMs: e.time.millisecondsSinceEpoch,
      tzOffsetMin: local.timeZoneOffset.inMinutes,
      localDay: dayKey(local),
      source: source,
      status: status,
      updatedAtMs: 0,
      timeEstimated: e.timeEstimated,
      syncExcluded: true,
    ));
  }
  return out;
}

/// [events](由 [eventsFromServer] 產生)裡,不是 App 上傳、而是照護系統那邊加入的紀錄。
Set<String> serverAddedIds(CareDayHistory day, List<IntakeEvent> events) {
  final added = {for (final e in day.events) if (e.addedOnServer) 'server:${e.id}'};
  return {for (final e in events) if (added.contains(e.id)) e.id};
}

/// 週、月的每日總量:過往的日子用照護系統的數字(沒有資料的日子不列),
/// 今天用本機的 [todayLocalMl](今天以裝置為準)。區間不含今天時不加今天。
Map<DateTime, int> periodTotals(
  CarePeriodHistory period, {
  required DateTime today,
  required int todayLocalMl,
}) {
  final day0 = startOfDay(today);
  final out = <DateTime, int>{};
  var includesToday = false;
  for (final d in period.days) {
    final day = startOfDay(d.date);
    if (day == day0) {
      includesToday = true;
    } else if (day.isBefore(day0) && d.totalMl != null) {
      out[day] = d.totalMl!;
    }
  }
  if (includesToday) out[day0] = todayLocalMl;
  return out;
}

T? _byName<T extends Enum>(List<T> values, String name) {
  for (final v in values) {
    if (v.name == name) return v;
  }
  return null;
}
