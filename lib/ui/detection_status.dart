import 'package:flutter/material.dart';

import '../services/ble_service.dart';
import '../state/cup_connection_manager.dart';
import '../state/intake_recorder.dart';
import 'stats/event_dialog.dart' show intakeKindLabel;
import 'theme.dart';

/// 狀態列的語氣:平常(灰)、進行中(一般字色)、已記錄(綠,可以點到統計頁)。
enum DetectionTone { idle, active, recorded }

/// 水杯頁水位圖下方的一行狀態:現在偵測到什麼、會不會記錄。
class DetectionLine {
  const DetectionLine(this.text, this.tone);

  final String text;
  final DetectionTone tone;

  @override
  String toString() => 'DetectionLine($tone, $text)';
}

/// 平常的狀態(放著、或判斷不出來)。
const detectionIdleText = '偵測中 · 拿起來喝或倒水都會自動記錄';

/// 「沒有明顯變化」顯示多久(韌體接著會送 idle)。
const detectionResultNoneShowFor = Duration(seconds: 4);

/// 「已記錄」顯示多久。
const detectionRecordedShowFor = Duration(seconds: 6);

/// 算出狀態列要顯示什麼;沒連線(不是 Ready)時為 null = 不顯示。
///
/// 優先順序:進行中的偵測(拿起、計算中、加水/水位下降確認中、校正中)→
/// 剛記錄好的通知([notice],6 秒)→「沒有明顯變化」(4 秒)→ 平常的「偵測中」。
///
/// - 韌體 0.9.10 起(這次連線收過 DETECT,或版本 ≥ 0.9.10)看 DETECT;進行中的階段
///   超過 [CupConnectionManager.detectStaleAfter] 沒更新就當成平常。
/// - 更舊的韌體沒有 DETECT:看 POSE,杯子不是直立或在移動 →「杯子拿起來了」,
///   飲用中再加「偵測到喝水動作」。
/// - mL 估算 = 水位差 × [capacityMl],取到 10 mL。
DetectionLine? detectionLineFor({
  required CupConnectionManager manager,
  required DateTime now,
  required int capacityMl,
  IntakeNotice? notice,
}) {
  if (manager.state != CupConnectionState.ready) return null;
  final detect = manager.latestDetect;
  final usesDetect = detect != null ||
      (manager.deviceStatus?.firmwareSendsDetect ?? false);

  final progress = usesDetect
      ? (detect != null &&
              detect.phase.inProgress &&
              !manager.isDetectStale(now)
          ? _phaseLine(detect, capacityMl)
          : null)
      : _poseLine(manager, now);
  if (progress != null) return progress;

  if (notice != null &&
      now.difference(notice.postedAt) < detectionRecordedShowFor) {
    return DetectionLine(recordedNoticeText(notice), DetectionTone.recorded);
  }

  final noneAt = manager.latestDetectNoneAt;
  if (usesDetect &&
      noneAt != null &&
      now.difference(noneAt) < detectionResultNoneShowFor) {
    return const DetectionLine('沒有明顯變化,這次不記錄', DetectionTone.active);
  }
  return const DetectionLine(detectionIdleText, DetectionTone.idle);
}

/// 「已記錄」通知的文字:即時的一筆「✓ 已記錄:加水 140 mL(14:05)」(事件不是在
/// 記錄的這一分鐘開始才標時間,時間不可信時不標);補傳的「已補上離線時的 N 筆紀錄」。
String recordedNoticeText(IntakeNotice n) {
  if (n.isReplay) return '已補上離線時的 ${n.replayed} 筆紀錄';
  final at = n.eventAt;
  final time =
      at != null && fmtTime(at) != fmtTime(n.postedAt) ? '(${fmtTime(at)})' : '';
  return '✓ 已記錄:${intakeKindLabel(n.kind)} ${n.ml} mL$time';
}

const _liftedText = '杯子拿起來了 · 放回桌上後記錄';
const _drinkingSuffix = ' · 偵測到喝水動作';

DetectionLine? _phaseLine(DetectPacket d, int capacityMl) {
  final n = d.countdownSeconds;
  final left = n != null && n > 0 ? '(還要 $n 秒)' : '';
  final ml = _estimateMl(d, capacityMl);
  final text = switch (d.phase) {
    DetectPhase.lifted => d.sawDrinking ? '$_liftedText$_drinkingSuffix' : _liftedText,
    DetectPhase.settling =>
      n != null && n > 0 ? '計算中… $n 秒後記錄' : '計算中…',
    DetectPhase.risePending => '偵測到加水 +約 $ml mL · 水位穩定後記錄$left',
    DetectPhase.dropPending => '偵測到水位下降 −約 $ml mL · 確認中$left',
    DetectPhase.paused => '校正中,暫停記錄',
    DetectPhase.idle ||
    DetectPhase.resultNone ||
    DetectPhase.unknown =>
      null,
  };
  return text == null ? null : DetectionLine(text, DetectionTone.active);
}

/// 水位差換成 mL,取到 10 mL(至少顯示 10,不顯示「約 0 mL」)。
int _estimateMl(DetectPacket d, int capacityMl) {
  final ml = d.deltaPercent.abs() / 100 * capacityMl;
  final rounded = (ml / 10).round() * 10;
  return rounded < 10 ? 10 : rounded;
}

/// 舊韌體(沒有 DETECT):從 POSE 看杯子是不是拿起來了。休眠中、姿態過期時為 null。
DetectionLine? _poseLine(CupConnectionManager m, DateTime now) {
  final pose = m.latestPose;
  if (pose == null || m.isPoseStale(now) || m.isDozing(now)) return null;
  if (pose.pose == CupPose.drinking) {
    return const DetectionLine(
        '$_liftedText$_drinkingSuffix', DetectionTone.active);
  }
  if (pose.moving ||
      pose.pose == CupPose.tilted ||
      pose.pose == CupPose.lying) {
    return const DetectionLine(_liftedText, DetectionTone.active);
  }
  return null;
}

/// 狀態列本身:小字、一行(窄螢幕最多兩行),不閃爍。「已記錄」是綠色,
/// 有 [onOpenStats] 時可以點到「飲水統計」。
class DetectionStatusLine extends StatelessWidget {
  const DetectionStatusLine({super.key, required this.line, this.onOpenStats});

  final DetectionLine line;
  final VoidCallback? onOpenStats;

  @override
  Widget build(BuildContext context) {
    final recorded = line.tone == DetectionTone.recorded;
    final color = switch (line.tone) {
      DetectionTone.idle => AppColors.muted,
      DetectionTone.active => AppColors.ink,
      DetectionTone.recorded => AppColors.green,
    };
    final text = Text(
      line.text,
      key: const ValueKey('detection-status'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 13,
        color: color,
        fontWeight: recorded ? FontWeight.w600 : FontWeight.w400,
      ),
    );
    if (!recorded || onOpenStats == null) {
      return Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: text);
    }
    return InkWell(
      onTap: onOpenStats,
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Expanded(child: text),
            const Icon(Icons.chevron_right, size: 18, color: AppColors.green),
          ],
        ),
      ),
    );
  }
}
