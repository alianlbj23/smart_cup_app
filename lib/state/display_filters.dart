import '../services/ble_service.dart' show AttitudePacket;

/// 水位圖要顯示的水位:倒水、喝完放下時很快跟上,杯子放著不動時不抖。
///
/// 兩種來源:
/// - 穩定水位(WATER 0x02):韌體等讀值穩定才換值,喝水紀錄也用它。
///   數值**換了**就直接對齊(這是確定的水位);每秒重送的同一個值不影響顯示。
/// - 即時水位(WATER_LIVE 0x08,韌體 0.9.9 起):杯子直立時約每 200 ms 一筆。
///   和目前顯示的差距 ≥ [deadband] 才換,小幅變化不理,畫面就不會來回跳。
///
/// 舊韌體沒有即時水位,顯示就等於穩定水位,和以前一樣。
class WaterDisplayFilter {
  WaterDisplayFilter({this.deadband = defaultDeadband});

  /// 預設門檻 1.5%(比例 0.015)。韌體的即時水位本身有約 1.8% 的遲滯,
  /// 這裡再擋一次,避免不同韌體或雜訊讓數字在相鄰兩個整數之間跳。
  static const defaultDeadband = 0.015;

  /// 即時水位要變化多少(比例 0..1)才更新顯示。
  final double deadband;

  double? _shown;
  double? _lastStable;

  /// 目前要顯示的水位比例 0..1;還沒收到任何水位時為 null。
  double? get fraction => _shown;

  /// 收到穩定水位。
  void onStable(double fraction) {
    final changed = _lastStable == null || fraction != _lastStable;
    _lastStable = fraction;
    if (changed || _shown == null) _shown = fraction;
  }

  /// 收到即時水位。
  void onLive(double fraction) {
    final shown = _shown;
    if (shown == null || (fraction - shown).abs() >= deadband) {
      _shown = fraction;
    }
  }

  /// 換水杯、忘記水杯時清掉。
  void reset() {
    _shown = null;
    _lastStable = null;
  }
}

/// 姿態面板(側視圖、水平儀、角度數字)要顯示的姿態角:拿起來、傾斜這種大動作
/// 馬上跟上,杯子放在桌上時 IMU 的小幅雜訊不顯示。
///
/// pitch 或 roll 和目前顯示的差距 ≥ [deadbandDegrees] 才整組換成新值;
/// 否則維持原本的顯示。只影響畫面,不影響姿態判斷(那是韌體算的 POSE)。
class AttitudeDisplayFilter {
  AttitudeDisplayFilter({this.deadbandDegrees = defaultDeadbandDegrees});

  /// 預設 3°:拿起、傾斜一下就超過;放在桌上的雜訊遠小於此。
  static const defaultDeadbandDegrees = 3.0;

  final double deadbandDegrees;

  AttitudePacket? _shown;

  /// 目前要顯示的姿態角;還沒收到時為 null。
  AttitudePacket? get attitude => _shown;

  void onAttitude(AttitudePacket a) {
    final shown = _shown;
    if (shown == null ||
        (a.pitchDegrees - shown.pitchDegrees).abs() >= deadbandDegrees ||
        (a.rollDegrees - shown.rollDegrees).abs() >= deadbandDegrees) {
      _shown = a;
    }
  }

  void reset() => _shown = null;
}
