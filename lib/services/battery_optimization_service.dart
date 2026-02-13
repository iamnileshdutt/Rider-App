import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Handles battery optimization exemptions to prevent Android from
/// killing the app or blocking notifications in Doze mode.
///
/// Covers:
/// - Stock Android Doze mode (REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
/// - OEM-specific battery killers (Xiaomi MIUI, Samsung, Huawei, Oppo, Vivo, etc.)
///
/// Without these exemptions, Android will:
/// - Delay or drop FCM high-priority messages
/// - Kill the foreground service after ~10 minutes of screen off
/// - Prevent full-screen intents from waking the screen
class BatteryOptimizationService {
  static const MethodChannel _channel = MethodChannel('com.qmanja.riders/battery');

  /// Request battery optimization exemption from stock Android.
  /// Shows a system dialog asking the user to allow unrestricted battery usage.
  /// Returns true if already exempt or user granted exemption.
  static Future<bool> requestBatteryOptimization() async {
    if (!Platform.isAndroid) return true;

    try {
      final bool result = await _channel.invokeMethod('requestBatteryOptimization');
      debugPrint('[BatteryOptimization] Exemption result: $result');
      return result;
    } catch (e) {
      debugPrint('[BatteryOptimization] Error requesting exemption: $e');
      return false;
    }
  }

  /// Check if the app is already exempt from battery optimizations.
  static Future<bool> isIgnoringBatteryOptimizations() async {
    if (!Platform.isAndroid) return true;

    try {
      final bool result = await _channel.invokeMethod('isIgnoringBatteryOptimizations');
      return result;
    } catch (e) {
      debugPrint('[BatteryOptimization] Error checking status: $e');
      return false;
    }
  }

  /// Open the OEM-specific battery/power manager settings page.
  /// On stock Android, opens the battery optimization settings.
  /// On OEM ROMs (Xiaomi, Samsung, etc.), opens the autostart or
  /// app-specific power manager page.
  static Future<void> openPowerManagerSettings() async {
    if (!Platform.isAndroid) return;

    try {
      await _channel.invokeMethod('openPowerManagerSettings');
    } catch (e) {
      debugPrint('[BatteryOptimization] Error opening power settings: $e');
    }
  }

  /// Request all battery-related exemptions in one call.
  /// Call this once from main.dart after permissions are granted.
  static Future<void> requestAllExemptions() async {
    if (!Platform.isAndroid) return;

    final isExempt = await isIgnoringBatteryOptimizations();
    if (!isExempt) {
      await requestBatteryOptimization();
    }
    debugPrint('[BatteryOptimization] All exemptions requested');
  }
}
