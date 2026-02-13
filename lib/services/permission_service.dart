import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

import 'battery_optimization_service.dart';

/// Permission request service.
///
/// Requests permissions on app startup. If a permission has been permanently
/// denied by the user, it opens the system app settings page so the user can
/// grant it manually. The app continues gracefully with reduced functionality
/// if a permission remains denied.
class PermissionService {

  /// Request a permission, prompting the user each time until granted.
  ///
  /// - If already granted, returns immediately.
  /// - If denied (not permanently), shows the system dialog again.
  /// - If permanently denied, opens the app settings page.
  static Future<PermissionStatus> requestOnce(Permission permission) async {
    // Check current status first
    var status = await permission.status;

    if (status.isGranted) {
      debugPrint('[PermissionService] ${permission.toString()}: already granted');
      return status;
    }

    if (status.isPermanentlyDenied) {
      // Android won't show the dialog again — must go to settings
      debugPrint('[PermissionService] ${permission.toString()}: permanently denied, opening settings');
      await openAppSettings();
      // Re-check after user returns from settings
      status = await permission.status;
      debugPrint('[PermissionService] ${permission.toString()}: $status (after settings)');
      return status;
    }

    // Not yet granted and not permanently denied — show the system dialog
    status = await permission.request();
    debugPrint('[PermissionService] ${permission.toString()}: $status (requested)');
    return status;
  }

  /// Request all app permissions in sequence.
  /// Call once from main.dart on app startup.
  /// Returns a map of permission names to their granted status.
  static Future<Map<String, bool>> requestAllOnce() async {
    final results = <String, bool>{};

    // Location when in use (required for basic functionality)
    final locationWhenInUse = await requestOnce(Permission.locationWhenInUse);
    results['locationWhenInUse'] = locationWhenInUse.isGranted;

    // Background location (nice to have, app works without it)
    if (locationWhenInUse.isGranted) {
      final locationAlways = await requestOnce(Permission.locationAlways);
      results['locationAlways'] = locationAlways.isGranted;
    } else {
      results['locationAlways'] = false;
    }

    // Notifications (required for order alerts)
    final notification = await requestOnce(Permission.notification);
    results['notification'] = notification.isGranted;

    // Android-specific: Exact alarms for timers
    if (Platform.isAndroid) {
      final exactAlarm = await requestOnce(Permission.scheduleExactAlarm);
      results['scheduleExactAlarm'] = exactAlarm.isGranted;
    }

    // Display over other apps (needed for CallKit overlay on lock screen)
    if (Platform.isAndroid) {
      final overlay = await requestOnce(Permission.systemAlertWindow);
      results['systemAlertWindow'] = overlay.isGranted;
    }

    // Battery optimization exemption (prevents Doze mode from blocking notifications).
    // This shows a system dialog asking the user to allow unrestricted battery usage.
    // Critical for delivery apps where notifications must arrive instantly.
    if (Platform.isAndroid) {
      final isExempt =
          await BatteryOptimizationService.isIgnoringBatteryOptimizations();
      if (!isExempt) {
        await BatteryOptimizationService.requestBatteryOptimization();
      }
      results['batteryOptimization'] =
          await BatteryOptimizationService.isIgnoringBatteryOptimizations();
    }

    debugPrint('[PermissionService] All permissions requested: $results');
    return results;
  }

  /// Check current status of all critical permissions.
  /// Does NOT prompt the user.
  static Future<Map<String, bool>> checkAll() async {
    return {
      'locationWhenInUse': await Permission.locationWhenInUse.isGranted,
      'locationAlways': await Permission.locationAlways.isGranted,
      'notification': await Permission.notification.isGranted,
      if (Platform.isAndroid)
        'scheduleExactAlarm': await Permission.scheduleExactAlarm.isGranted,
    };
  }

  /// Opens app settings page for manual permission management.
  static Future<bool> openSettings() async {
    return await openAppSettings();
  }

  /// Check if location services are enabled on the device.
  static Future<bool> isLocationServiceEnabled() async {
    return await Permission.location.serviceStatus.isEnabled;
  }
}
