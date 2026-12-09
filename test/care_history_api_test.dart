import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:stut_food_intake_project/services/care_api.dart';

/// 過往紀錄 `GET cup/stats/`(合約 §2.2,2026-12-09):今天以裝置為準,過往以照護系統為準。
final _base = Uri.parse('https://care.test');
const _token = 'cup_x';

http.Response _ok(Object data) => http.Response.bytes(
      utf8.encode(jsonEncode({'success': true, 'data': data})),
      200,
      headers: {'content-type': 'application/json'},
    );

Map<String, Object?> _dayData() => {
      'range': 'day',
      'date': '2026-11-20',
      'status': 'ok',
      'total_ml': 320,
      'goal_ml': 1500,
      'rate': 0.21,
      'hourly_ml': [for (var h = 0; h < 24; h++) h == 8 ? 120 : (h == 9 ? 200 : 0)],
      'events': [
        {
          'id': 1,
          'client_event_id': 'aaa',
          'time': '2026-11-20T08:15:00+08:00',
          'kind': 'drink',
          'ml': 120,
          'source': 'firmware',
          'status': 'ok',
          'time_estimated': false,
          'added_on_server': false,
        },
        {
          'id': 2,
          'client_event_id': 'bbb',
          'time': '2026-11-20T09:00:00+08:00',
          'kind': 'drink',
          'ml': 200,
          'source': 'manual',
          'status': 'ok',
          'time_estimated': false,
          'added_on_server': true,
        },
      ],
    };

void main() {
  late List<http.Request> requests;

  CareApi api(http.Response Function(http.Request r) handler) =>
      CareApi(client: MockClient((r) async {
        requests.add(r);
        return handler(r);
      }));

  setUp(() => requests = []);

  test('一天:帶 token 與 range/date 查詢,解析總量、目標與每一筆紀錄', () async {
    final day = await api((_) => _ok(_dayData()))
        .dayHistory(_base, _token, DateTime(2026, 11, 20));
    final r = requests.single;
    expect(r.method, 'GET');
    expect(r.url.path, '/api/machine/cup/stats/');
    expect(r.url.queryParameters, {'range': 'day', 'date': '2026-11-20'});
    expect(r.headers['Authorization'], 'Bearer $_token');

    expect(day.date, DateTime(2026, 11, 20));
    expect(day.hasData, isTrue);
    expect(day.totalMl, 320);
    expect(day.goalMl, 1500);
    expect(day.events, hasLength(2));
    final web = day.events.last;
    expect(web.clientEventId, 'bbb');
    expect(web.time, DateTime.utc(2026, 11, 20, 1));
    expect(web.kind, 'drink');
    expect(web.ml, 200);
    expect(web.source, 'manual');
    expect(web.addedOnServer, isTrue);
    expect(day.events.first.addedOnServer, isFalse);
  });

  test('一週:每日一列,沒有資料的日子 totalMl 是 null(無紀錄,不是 0)', () async {
    final period = await api((_) => _ok({
          'range': 'week',
          'start': '2026-11-16',
          'end': '2026-11-22',
          'days': [
            {'date': '2026-11-16', 'status': 'no_data', 'total_ml': null, 'goal_ml': 1500, 'rate': null},
            {'date': '2026-11-20', 'status': 'ok', 'total_ml': 320, 'goal_ml': 1500, 'rate': 0.21},
          ],
          'summary': {'days_with_data': 1, 'total_ml': 320, 'average_ml': 320, 'days_met': 0},
        })).periodHistory(_base, _token, 'week', DateTime(2026, 11, 20));
    expect(requests.single.url.queryParameters, {'range': 'week', 'date': '2026-11-20'});
    expect(period.days.map((d) => d.date), [DateTime(2026, 11, 16), DateTime(2026, 11, 20)]);
    expect(period.days.first.totalMl, isNull);
    expect(period.days.first.hasData, isFalse);
    expect(period.days.last.totalMl, 320);
  });

  test('range 只能是 week 或 month', () {
    expect(() => api((_) => _ok({})).periodHistory(_base, _token, 'day', DateTime(2026, 11, 20)),
        throwsArgumentError);
  });

  test('回應格式不對(缺 events、時間不是 ISO):badResponse,不會當掉', () async {
    final bad = Map.of(_dayData())..remove('events');
    await expectLater(
        api((_) => _ok(bad)).dayHistory(_base, _token, DateTime(2026, 11, 20)),
        throwsA(isA<CareApiException>()
            .having((e) => e.code, 'code', CareApiException.badResponse)));
    final badTime = _dayData();
    ((badTime['events'] as List).first as Map)['time'] = 'yesterday';
    await expectLater(
        api((_) => _ok(badTime)).dayHistory(_base, _token, DateTime(2026, 11, 20)),
        throwsA(isA<CareApiException>()
            .having((e) => e.code, 'code', CareApiException.badResponse)));
  });

  test('連不上:network,可重試', () async {
    final failing = CareApi(
        client: MockClient((r) async => throw http.ClientException('down', r.url)));
    await expectLater(
        failing.dayHistory(_base, _token, DateTime(2026, 11, 20)),
        throwsA(isA<CareApiException>()
            .having((e) => e.code, 'code', CareApiException.network)));
  });
}
