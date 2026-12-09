import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:stut_food_intake_project/data/intake_repository.dart';
import 'package:stut_food_intake_project/services/care_api.dart';
import 'package:stut_food_intake_project/state/server_history.dart';
import 'package:stut_food_intake_project/ui/stats_page.dart';
import 'package:stut_food_intake_project/ui/theme.dart';

/// 已連結照護系統:今天看本機,過往的日子向照護系統查(使用者 2026-12-09)。
class _FakeHistory implements ServerHistory {
  bool down = false;
  final List<String> asked = [];

  @override
  bool get linked => true;

  @override
  Future<CareDayHistory> day(DateTime day) async {
    asked.add('day ${dayKey(day)}');
    if (down) throw const CareApiException(code: CareApiException.network, message: '無法連上', retryable: true);
    return CareDayHistory(date: day, status: 'ok', totalMl: 320, goalMl: 1500, events: [
      CareHistoryEvent(id: 1, clientEventId: 'a', time: DateTime(day.year, day.month, day.day, 8, 15),
          kind: 'drink', ml: 120, source: 'firmware', status: 'ok', timeEstimated: false, addedOnServer: false),
      CareHistoryEvent(id: 2, clientEventId: 'b', time: DateTime(day.year, day.month, day.day, 9),
          kind: 'drink', ml: 200, source: 'manual', status: 'ok', timeEstimated: false, addedOnServer: true),
    ]);
  }

  @override
  Future<CarePeriodHistory> period(String range, DateTime anchor) async {
    asked.add('$range ${dayKey(anchor)}');
    if (down) throw const CareApiException(code: CareApiException.network, message: '無法連上', retryable: true);
    return CarePeriodHistory(days: [
      CareDayRow(date: DateTime(2026, 11, 23), status: 'ok', totalMl: 5, goalMl: 1500),   // 今天:用本機的
      CareDayRow(date: DateTime(2026, 11, 22), status: 'ok', totalMl: 2100, goalMl: 1500),
    ]);
  }
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  final now = DateTime(2026, 11, 23, 15); // 週一
  late AppDatabase db;
  late IntakeRepository repo;
  late _FakeHistory history;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = IntakeRepository(db, clock: () => now);
    await repo.init();
    history = _FakeHistory();
    await repo.addEvent(kind: IntakeKind.drink, ml: 250, startedAt: DateTime(2026, 11, 23, 7, 30),
        source: IntakeSource.appAuto);
    // 本機也有昨天的紀錄,但連結照護系統後過往的日子不看本機。
    await repo.addEvent(kind: IntakeKind.drink, ml: 999, startedAt: DateTime(2026, 11, 22, 10),
        source: IntakeSource.appAuto);
  });

  tearDown(() => db.close());

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  Future<void> pumpPage(WidgetTester tester) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: buildAppTheme(),
      home: Scaffold(body: StatsPage(repo: repo, history: history, clock: () => now)),
    ));
    await settle(tester);
  }

  Future<void> previousDay(WidgetTester tester) async {
    await tester.tap(find.byTooltip('上一段'));
    await settle(tester);
  }

  testWidgets('今天:用本機紀錄,不向照護系統查', (tester) async {
    await pumpPage(tester);
    expect(history.asked, isEmpty);
    expect(find.text('手動新增'), findsOneWidget);
  });

  testWidgets('過往的一天:顯示照護系統的紀錄,不顯示本機的', (tester) async {
    await pumpPage(tester);
    await previousDay(tester);
    expect(history.asked, ['day 2026-11-22']);
    expect(find.text('120 mL'), findsOneWidget);
    expect(find.text('200 mL'), findsOneWidget);
    expect(find.text('999 mL'), findsNothing);
    expect(find.text('照護系統加入'), findsOneWidget);
  });

  testWidgets('過往的一天只能看:沒有手動新增,點紀錄不會開修改視窗', (tester) async {
    await pumpPage(tester);
    await previousDay(tester);
    expect(find.text('手動新增'), findsNothing);
    expect(find.textContaining('到照護系統網站'), findsOneWidget);
    await tester.tap(find.text('120 mL'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(Dialog), findsNothing);
  });

  testWidgets('查不到照護系統:直接說存取不到,不改用本機資料', (tester) async {
    history.down = true;
    await pumpPage(tester);
    await previousDay(tester);
    expect(find.text('目前存取不到 server 資料'), findsOneWidget);
    expect(find.text('999 mL'), findsNothing);
    expect(find.text('重試'), findsOneWidget);

    history.down = false;
    await tester.tap(find.text('重試'));
    await settle(tester);
    expect(find.text('目前存取不到 server 資料'), findsNothing);
    expect(find.text('120 mL'), findsOneWidget);
  });

  testWidgets('週檢視:過往的日子是照護系統的數字,今天是本機的', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('週'));
    await settle(tester);
    expect(history.asked, ['week 2026-11-23']);
    // 本週(11-23 週一 起)只有今天:本機 250,不是照護系統的 5。
    expect(find.textContaining('250'), findsWidgets);
    await tester.tap(find.byTooltip('上一段'));
    await settle(tester);
    expect(history.asked.last, 'week 2026-11-16');
  });

  testWidgets('週檢視查不到照護系統:說存取不到', (tester) async {
    history.down = true;
    await pumpPage(tester);
    await tester.tap(find.text('週'));
    await settle(tester);
    expect(find.text('目前存取不到 server 資料'), findsOneWidget);
  });
}
