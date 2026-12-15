import 'package:flutter/material.dart';

import '../data/intake_repository.dart' show IntakeRepository;
import '../state/care_link_manager.dart';
import '../state/cup_connection_manager.dart';
import '../state/intake_recorder.dart';
import 'battery_badge.dart';
import 'cup_attitude.dart';
import 'cup_link.dart';
import 'cup_reading.dart';
import 'detection_status.dart';
import 'doze_banner.dart';
import 'searching_indicator.dart';
import 'theme.dart';

/// 水杯裝置:目前連線、水量與姿態。App 一次連線一個水杯。
class CupPage extends StatelessWidget {
  const CupPage({
    super.key,
    required this.manager,
    required this.now,
    this.care,
    this.notice,
    this.capacityMl = IntakeRepository.defaultCupCapacityMl,
    this.onOpenStats,
  });

  final CupConnectionManager manager;
  final DateTime now;

  /// 照護系統的連結:錯杯警告、配對清單標出已連結的水杯。
  final CareLinkManager? care;

  /// 最近一則「已記錄」通知(IntakeRecorder)。
  final IntakeNotice? notice;

  /// 目前水杯的容量,狀態列估算 mL 用。
  final int capacityMl;

  /// 點「已記錄」時切到飲水統計。
  final VoidCallback? onOpenStats;

  /// 休眠橫幅出現/消失的淡入淡出時間。
  static const dozeTransition = Duration(milliseconds: 350);

  bool get _ready => manager.state == CupConnectionState.ready;

  @override
  Widget build(BuildContext context) {
    final dozing = _ready && manager.isDozing(now);
    final wrongCup = _ready && (care?.wrongCupConnected ?? false);
    // 錯杯時不顯示「都會自動記錄」,改成醒目的警告。
    final line = wrongCup
        ? null
        : detectionLineFor(
            manager: manager,
            now: now,
            capacityMl: capacityMl,
            notice: notice,
          );
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        _connectionPanel(context, dozing: dozing),
        const SizedBox(height: 12),
        if (wrongCup) ...[
          _WrongCupWarning(care: care!),
          const SizedBox(height: 12),
        ],
        // 連線且休眠中:醒目的休眠橫幅,進入/離開時淡入淡出並展開/收合。
        AnimatedSwitcher(
          duration: dozeTransition,
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: SizeTransition(
              sizeFactor: animation,
              alignment: Alignment.topCenter,
              child: child,
            ),
          ),
          layoutBuilder: (current, previous) => Stack(
            alignment: Alignment.topCenter,
            children: [...previous, ?current],
          ),
          child: dozing
              ? Padding(
                  key: const ValueKey('doze-banner'),
                  padding: const EdgeInsets.only(bottom: 12),
                  child: const DozeBanner(),
                )
              : const SizedBox(key: ValueKey('awake'), width: double.infinity),
        ),
        // 水位圖永遠顯示;未連線或資料過期時以灰色呈現(休眠中照常顯示)。
        // 下方一行偵測狀態(連線中才有):現在偵測到什麼、會不會記錄。
        Panel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              CupReading(manager: manager, now: now),
              if (line != null) ...[
                const SizedBox(height: 8),
                DetectionStatusLine(line: line, onOpenStats: onOpenStats),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        // 姿態面板同樣永遠顯示;未連線或資料過期時以灰色呈現。
        Panel(child: CupAttitude(manager: manager, now: now)),
      ],
    );
  }

  Widget _connectionPanel(BuildContext context, {required bool dozing}) {
    final m = manager;
    final ready = _ready;
    final busy = m.state == CupConnectionState.scanning ||
        m.state == CupConnectionState.connecting ||
        m.state == CupConnectionState.connected ||
        m.state == CupConnectionState.serviceDiscovered;
    final remembered = m.rememberedDevice;
    // 找不到水杯但馬上會自動再找:對使用者來說仍然是「正在尋找」
    final retrying =
        m.state == CupConnectionState.notFound && m.autoRetryPending;
    final searching = busy || retrying;
    final cupId = m.activeDeviceId ?? remembered?.id;
    final cupName =
        m.activeDeviceId != null ? m.connectingName : remembered?.name;
    final status = m.deviceStatus;
    return Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              if (searching)
                const SearchingIndicator(size: 28)
              else
                Icon(
                  ready ? Icons.bluetooth_connected : Icons.bluetooth,
                  color: ready ? AppColors.teal : AppColors.muted,
                  size: 28,
                ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 休眠中連線仍保持,只在狀態後面加註「休眠中」。
                    Text.rich(
                      TextSpan(
                        text: '目前連線:${cupStateLabel(m.state)}',
                        children: [
                          if (dozing)
                            const TextSpan(
                              text: ' · 休眠中',
                              style: TextStyle(color: AppColors.night),
                            ),
                        ],
                      ),
                      style: const TextStyle(
                          fontSize: 15, fontWeight: FontWeight.w600),
                    ),
                    if (cupId != null)
                      Text(
                        '${cupDisplayName(cupName)} · $cupId',
                        style: mutedSmall,
                      )
                    else
                      const Text('尚未配對水杯,按「配對水杯」搜尋附近的水杯',
                          style: mutedSmall),
                    if (m.message case final msg?)
                      Text(msg,
                          style: const TextStyle(
                              fontSize: 12, color: AppColors.red)),
                    // 尋找、連線中:一條會動的進度條,讓使用者知道 App 正在找
                    if (searching) ...[
                      const SizedBox(height: 8),
                      Text(
                        retrying ? '持續尋找中,找到會自動連上' : '正在尋找水杯…',
                        style: mutedSmall,
                      ),
                      const SizedBox(height: 4),
                      const ClipRRect(
                        borderRadius: BorderRadius.all(Radius.circular(2)),
                        child: LinearProgressIndicator(minHeight: 3),
                      ),
                    ],
                  ],
                ),
              ),
              // 電量:連線且讀到 Device Status 後才顯示
              if (ready && status != null) ...[
                const SizedBox(width: 12),
                // 充電狀態:韌體 0.9.3 起有插電偵測線,插拔 1 秒內就更新(1.1.8 曾經不顯示)
                BatteryBadge(
                  percent: status.batteryPercent,
                  charging: status.charging == true,
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (ready || busy)
                OutlinedButton(
                  onPressed: m.disconnect,
                  child: Text(ready ? '中斷連線' : '取消'),
                )
              else if (remembered != null)
                FilledButton(
                  onPressed: m.startAutoReconnect,
                  child: Text(m.state == CupConnectionState.notFound
                      ? '重試'
                      : '連線'),
                ),
              if (!busy)
                FilledButton.tonalIcon(
                  onPressed: () => showCupPairingDialog(context, m, care: care),
                  icon: const Icon(Icons.bluetooth_searching, size: 18),
                  label: Text(remembered == null ? '配對水杯' : '配對其他水杯'),
                ),
              if (!busy && remembered != null)
                TextButton(
                  onPressed: () => confirmForgetCup(context, m),
                  child: const Text('忘記此水杯'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 錯杯警告:已連結照護系統,連著的卻確定是另一個水杯(BLE 位址不同)。
/// 這個水杯的喝水紀錄不會寫入(事件留在水杯裡)。
class _WrongCupWarning extends StatelessWidget {
  const _WrongCupWarning({required this.care});

  final CareLinkManager care;

  @override
  Widget build(BuildContext context) {
    final name = care.linkedResidentDisplay ?? '已連結住民';
    final cupName = care.link?.cupName ?? '';
    return Material(
      key: const ValueKey('wrong-cup-warning'),
      color: const Color(0xFFFFF4EC),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: AppColors.orange.withValues(alpha: 0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.warning_amber_rounded,
                color: AppColors.orange, size: 28),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '這不是 $name 的水杯:喝水紀錄不會寫入',
                    style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: AppColors.ink),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${cupName.isEmpty ? '' : '$name 的水杯是「$cupName」,請換回那個水杯。'}'
                    '這個水杯的紀錄會留在水杯裡,不會算在 $name 身上;'
                    '要改用這個水杯,請到「設定 → 照護系統」解除連結後重新連結。',
                    style: mutedSmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
