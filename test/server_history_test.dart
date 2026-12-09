import 'package:flutter_test/flutter_test.dart';
import 'package:stut_food_intake_project/data/intake_repository.dart';
import 'package:stut_food_intake_project/services/care_api.dart';
import 'package:stut_food_intake_project/state/server_history.dart';

/// 今天以裝置為準,過往以照護系統為準(使用者 2026-12-09)。
void main() {
  final today = DateTime(2026, 11, 23);

  group('哪些畫面要向照護系統查', () {
    test('沒連結照護系統:一律用本機', () {
      for (final r in StatsRange.values) {
        expect(usesServer(linked: false, range: r, from: DateTime(2026, 11, 1), today: today), isFalse);
      }
    });

    test('已連結:今天的日檢視用本機,過往的日子用照護系統', () {
      expect(usesServer(linked: true, range: StatsRange.day, from: today, today: today), isFalse);
      expect(usesServer(linked: true, range: StatsRange.day, from: DateTime(2026, 11, 22), today: today),
          isTrue);
    });

    test('已連結:週、月一律向照護系統查(今天那一格再換成本機的數字)', () {
      expect(usesServer(linked: true, range: StatsRange.week, from: DateTime(2026, 11, 23), today: today),
          isTrue);
      expect(usesServer(linked: true, range: StatsRange.month, from: DateTime(2026, 11, 1), today: today),
          isTrue);
    });
  });

  CareHistoryEvent ev(int id, String kind, int ml,
          {String source = 'firmware', String status = 'ok', bool added = false, bool estimated = false}) =>
      CareHistoryEvent(
        id: id,
        clientEventId: 'c$id',
        time: DateTime.utc(2026, 11, 20, id),
        kind: kind,
        ml: ml,
        source: source,
        status: status,
        timeEstimated: estimated,
        addedOnServer: added,
      );

  group('照護系統的紀錄換成統計頁用的格式', () {
    final day = CareDayHistory(
      date: DateTime(2026, 11, 20),
      status: 'ok',
      totalMl: 450,
      goalMl: 1500,
      events: [
        ev(1, 'drink', 120),
        ev(2, 'drink', 200, source: 'manual', added: true),
        ev(3, 'refill', 300, source: 'app_auto'),
        ev(4, 'drink', 80, status: 'uncertain', estimated: true),
        ev(5, 'pour', 10),                         // 不認得的種類:略過,不讓整頁壞掉
      ],
    );

    test('種類、來源、狀態、時間都對得上;不認得的略過', () {
      final events = eventsFromServer(day);
      expect(events.map((e) => e.kind),
          [IntakeKind.drink, IntakeKind.drink, IntakeKind.refill, IntakeKind.drink]);
      expect(events.map((e) => e.source),
          [IntakeSource.firmware, IntakeSource.manual, IntakeSource.appAuto, IntakeSource.firmware]);
      expect(events[3].status, IntakeStatus.uncertain);
      expect(events[3].timeEstimated, isTrue);
      expect(events.first.startedAtMs, DateTime.utc(2026, 11, 20, 1).millisecondsSinceEpoch);
      expect(events.first.localDay, '2026-11-20');
      expect(events.first.ml, 120);
    });

    test('id 不會和本機紀錄混在一起;照護系統加入的那幾筆另外列出', () {
      final events = eventsFromServer(day);
      expect(events.every((e) => e.id.startsWith('server:')), isTrue);
      expect(serverAddedIds(day, events), {events[1].id});
    });
  });

  group('週、月的每日總量', () {
    final week = CarePeriodHistory(days: [
      CareDayRow(date: DateTime(2026, 11, 17), status: 'ok', totalMl: 1500, goalMl: 1500),
      CareDayRow(date: DateTime(2026, 11, 18), status: 'no_data', totalMl: null, goalMl: 1500),
      CareDayRow(date: DateTime(2026, 11, 22), status: 'ok', totalMl: 900, goalMl: 1500),
      CareDayRow(date: DateTime(2026, 11, 23), status: 'ok', totalMl: 100, goalMl: 1500),
    ]);

    test('過往的日子用照護系統的數字,沒有資料的日子不列', () {
      final totals = periodTotals(week, today: today, todayLocalMl: 750);
      expect(totals[DateTime(2026, 11, 17)], 1500);
      expect(totals.containsKey(DateTime(2026, 11, 18)), isFalse);
      expect(totals[DateTime(2026, 11, 22)], 900);
    });

    test('今天那一格用本機的數字(今天以裝置為準)', () {
      expect(periodTotals(week, today: today, todayLocalMl: 750)[today], 750);
      expect(periodTotals(week, today: today, todayLocalMl: 0)[today], 0);
    });

    test('不包含今天的區間:今天的本機數字不加進去', () {
      final last = CarePeriodHistory(days: [
        CareDayRow(date: DateTime(2026, 11, 17), status: 'ok', totalMl: 1500, goalMl: 1500),
      ]);
      expect(periodTotals(last, today: today, todayLocalMl: 750).keys, [DateTime(2026, 11, 17)]);
    });
  });
}
