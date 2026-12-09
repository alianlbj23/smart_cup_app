import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// macOS 版開了 App Sandbox:沒有 `com.apple.security.network.client` 時,
/// 所有對外連線(檢查更新、照護系統)都會被系統擋掉,只看到 SocketException。
void main() {
  for (final name in ['DebugProfile', 'Release']) {
    test('macOS $name.entitlements 允許對外連線', () {
      final plist = File('macos/Runner/$name.entitlements').readAsStringSync();
      expect(
        RegExp(r'<key>com\.apple\.security\.network\.client</key>\s*<true/>')
            .hasMatch(plist),
        isTrue,
        reason: '$name.entitlements 缺少 com.apple.security.network.client',
      );
    });
  }
}
