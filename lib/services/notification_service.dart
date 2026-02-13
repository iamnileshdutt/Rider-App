import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/order_model.dart';

/// Handles local notification setup and display.
/// Provides fallback notifications when CallKit/full-screen intent
/// is restricted by the OS.
///
/// Notification reliability strategy:
/// - Creates high-importance channels that survive app restarts
/// - Recreates channels on every app launch to ensure settings are correct
/// - Uses full-screen intent + call category for maximum priority
/// - Adds color and LED for visibility
class NotificationService {
  static final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();

  static bool _initialized = false;

  // Notification channel IDs
  static const String _incomingOrderChannelId = 'incoming_orders';
  static const String _incomingOrderChannelName = 'Incoming Orders';
  static const String _incomingOrderChannelDesc =
      'High-priority alerts for incoming delivery orders';

  static const String locationTrackingChannelId = 'location_tracking';
  static const String locationTrackingChannelName = 'Location Tracking';
  static const String _locationTrackingChannelDesc =
      'Persistent notification while location tracking is active';

  /// Initialize the local notifications plugin with platform-specific settings.
  static Future<void> initialize() async {
    if (_initialized) return;

    const AndroidInitializationSettings androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    const DarwinInitializationSettings iosSettings =
        DarwinInitializationSettings(
          requestAlertPermission: true,
          requestBadgePermission: true,
          requestSoundPermission: true,
        );

    const InitializationSettings settings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
    );

    await _plugin.initialize(
      settings,
      onDidReceiveNotificationResponse: _onNotificationTap,
    );

    // Create Android notification channels (recreated every launch to ensure correct settings)
    await _createNotificationChannels();

    _initialized = true;
    debugPrint('[NotificationService] Initialized');
  }

  /// Check if notifications are enabled at the OS level.
  /// Returns false if user has disabled notifications for this app entirely.
  static Future<bool> areNotificationsEnabled() async {
    if (!Platform.isAndroid) return true;

    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    if (androidPlugin == null) return true;

    final enabled = await androidPlugin.areNotificationsEnabled();
    debugPrint('[NotificationService] Notifications enabled: $enabled');
    return enabled ?? true;
  }

  static Future<void> _createNotificationChannels() async {
    final AndroidFlutterLocalNotificationsPlugin? androidPlugin = _plugin
        .resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin
        >();

    if (androidPlugin == null) return;

    // High-importance channel for incoming orders.
    // Note: Once created, Android does not allow lowering importance.
    // If the user manually lowered it, the only fix is to use a new channel ID.
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        _incomingOrderChannelId,
        _incomingOrderChannelName,
        description: _incomingOrderChannelDesc,
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
        showBadge: true,
        enableLights: true,
        ledColor: Color(0xFF4CAF50), // Green LED
      ),
    );

    // Low-importance channel for background location tracking
    await androidPlugin.createNotificationChannel(
      const AndroidNotificationChannel(
        locationTrackingChannelId,
        locationTrackingChannelName,
        description: _locationTrackingChannelDesc,
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
        showBadge: false,
      ),
    );
  }

  /// Request notification permission (Android 13+ / iOS).
  static Future<bool> requestPermission() async {
    final PermissionStatus status = await Permission.notification.request();
    return status.isGranted;
  }

  /// Show a fallback notification for an incoming order.
  /// Displays rich order details: restaurant, items, amount, distance.
  /// Used when CallKit/full-screen intent is not available.
  static Future<void> showOrderNotification(OrderModel order) async {
    // Build detailed notification text
    final itemsText =
        '${order.items.length} item${order.items.length != 1 ? 's' : ''}';
    final amountText = '\u20B9${order.totalAmount.toStringAsFixed(2)}';
    final distanceText = order.subtitle.contains('km')
        ? order.subtitle.split('•').first.trim()
        : order.subtitle;

    final title = '${order.restaurantName} • $amountText';
    final body = '$itemsText • $distanceText';

    const AndroidNotificationDetails androidDetails =
        AndroidNotificationDetails(
          _incomingOrderChannelId,
          _incomingOrderChannelName,
          channelDescription: _incomingOrderChannelDesc,
          importance: Importance.max,
          priority: Priority.max,
          fullScreenIntent: true,
          category: AndroidNotificationCategory.call,
          visibility: NotificationVisibility.public,
          playSound: true,
          enableVibration: true,
          ongoing: true,
          autoCancel: false,
          ticker: 'New delivery order',
          color: Color(0xFF1A237E),
          colorized: true,
        );

    const DarwinNotificationDetails iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
      interruptionLevel: InterruptionLevel.timeSensitive,
    );

    const NotificationDetails details = NotificationDetails(
      android: androidDetails,
      iOS: iosDetails,
    );

    await _plugin.show(
      order.id.hashCode,
      title,
      body,
      details,
      payload: order.id,
    );
  }

  /// Dismiss an active order notification.
  static Future<void> dismissOrderNotification(String orderId) async {
    await _plugin.cancel(orderId.hashCode);
  }

  /// Dismiss all notifications.
  static Future<void> dismissAll() async {
    await _plugin.cancelAll();
  }

  static void _onNotificationTap(NotificationResponse response) {
    debugPrint(
      '[NotificationService] Tapped notification: ${response.payload}',
    );
    // Navigation is handled by CallService event listeners
  }
}
