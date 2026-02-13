import 'dart:convert';
import 'dart:io';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_callkit_incoming/entities/android_params.dart';
import 'package:flutter_callkit_incoming/entities/call_kit_params.dart';
import 'package:flutter_callkit_incoming/entities/ios_params.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/order_model.dart';
import 'queue_service.dart';
import 'storage_service.dart';

/// Handles Firebase Cloud Messaging for receiving orders.
///
/// Flow:
/// 1. Foreground: Parse & enqueue order -> QueueService shows CallKit
/// 2. Background: Persist order only (isolate can't access QueueService)
/// 3. Terminated: Persist order -> on app resume, restore via QueueService
///
/// All notifications go through QueueService.enqueueOrder() to ensure:
/// - Consistent UI handling via CallService
/// - Android doesn't block multiple rapid notifications
class FcmService {
  static const String _pendingFcmOrdersKey = 'pending_fcm_orders';
  static const String _lastSentFcmTokenKey = 'last_sent_fcm_token';
  static const String _currentFcmTokenKey = 'current_fcm_token';
  static const String _fcmTokenEndpoint =
      'https://pn280kfz0g.execute-api.ap-south-1.amazonaws.com/send_notification';

  /// Initialize FCM and wire up message handlers.
  /// Gracefully degrades if Firebase is not configured.
  static Future<void> initialize(QueueService queueService) async {
    try {
      // Request permission
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
        provisional: false,
      );

      if (settings.authorizationStatus == AuthorizationStatus.denied) {
        debugPrint('[FcmService] Notification permission denied');
      }

      // Ensure foreground notifications display as heads-up (not silently).
      // Without this, FCM data messages in the foreground are invisible.
      await FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(
        alert: true,
        badge: true,
        sound: true,
      );

      // Get and log FCM token (for testing)
      final token = await FirebaseMessaging.instance.getToken();
      debugPrint('[FcmService] FCM Token: $token');
      if (token != null && token.isNotEmpty) {
        await _persistFcmTokenIfChanged(token);
        await _writeTokenToRider(token);
        await _sendTokenToBackend(token);
      }

      // Token refresh handler
      FirebaseMessaging.instance.onTokenRefresh.listen((newToken) async {
        debugPrint('[FcmService] Token refreshed: $newToken');
        await _persistFcmTokenIfChanged(newToken);
        await _writeTokenToRider(newToken);
        await _sendTokenToBackend(newToken);
      });

      // Foreground messages
      FirebaseMessaging.onMessage.listen((RemoteMessage message) {
        debugPrint('[FcmService] Foreground message: ${message.messageId}');
        _handleMessage(message, queueService);
      });

      // Background/terminated -> tapped notification opens app
      FirebaseMessaging.onMessageOpenedApp.listen((RemoteMessage message) {
        debugPrint('[FcmService] Message opened app: ${message.messageId}');
        // State-driven navigation will show correct screen
      });

      // Check for initial message (app launched from terminated via notification).
      // Use _handleRestoredMessage (showCallKit: false) because if the app was
      // launched via a notification tap, CallKit was already shown by the
      // background handler. Showing it again causes a duplicate call screen.
      final initialMessage = await FirebaseMessaging.instance
          .getInitialMessage();
      if (initialMessage != null) {
        debugPrint('[FcmService] Initial message: ${initialMessage.messageId}');
        _handleRestoredMessage(initialMessage, queueService);
      }

      // Restore any orders persisted by background handler
      await _restorePendingFcmOrders(queueService);

      debugPrint('[FcmService] Initialized successfully');
    } catch (e) {
      debugPrint('[FcmService] Initialization failed: $e');
      // Graceful degradation - app works without FCM
    }
  }

  /// Parse message and enqueue order.
  static void _handleMessage(RemoteMessage message, QueueService queueService) {
    try {
      final data = message.data;

      // Expected payload format:
      // {
      //   "order_id": "ORD-123",
      //   "restaurant_name": "Burger Palace",
      //   "customer_name": "John Smith",
      //   "total_amount": "27.45",
      //   "items": "[{\"name\":\"Burger\",\"quantity\":2,\"price\":8.99}]"
      // }

      if (data.isEmpty) {
        debugPrint('[FcmService] Empty message data');
        return;
      }

      final now = DateTime.now();
      final order = OrderModel(
        id: data['order_id'] ?? 'ORD-${now.millisecondsSinceEpoch}',
        orderType: data['order_type'] ?? 'Delivery',
        restaurantName: data['restaurant_name'] ?? 'Unknown Restaurant',
        customerName: data['customer_name'] ?? 'Customer',
        subtitle: data['subtitle'] ?? '',
        status: 'pending',
        items: _parseItems(data['items']),
        totalAmount: double.tryParse(data['total_amount'] ?? '0') ?? 0.0,
        createdAt: now,
        receivedAt: now,
      );

      queueService.enqueueOrder(order);
      debugPrint('[FcmService] Order enqueued from FCM: ${order.id}');
    } catch (e) {
      debugPrint('[FcmService] Failed to parse message: $e');
    }
  }

  /// Handle a message that was received while app was terminated/background.
  /// Unlike _handleMessage, this does NOT show CallKit because the background
  /// handler already showed it. Only enqueues silently into QueueService.
  static void _handleRestoredMessage(
    RemoteMessage message,
    QueueService queueService,
  ) {
    try {
      final data = message.data;
      if (data.isEmpty) return;

      final now = DateTime.now();
      final order = OrderModel(
        id: data['order_id'] ?? 'ORD-${now.millisecondsSinceEpoch}',
        orderType: data['order_type'] ?? 'Delivery',
        restaurantName: data['restaurant_name'] ?? 'Unknown Restaurant',
        customerName: data['customer_name'] ?? 'Customer',
        subtitle: data['subtitle'] ?? '',
        status: 'pending',
        items: _parseItems(data['items']),
        totalAmount: double.tryParse(data['total_amount'] ?? '0') ?? 0.0,
        createdAt: now,
        receivedAt: now,
      );

      // showCallKit: false — background handler already showed it
      queueService.enqueueOrder(order, showCallKit: false);
      debugPrint('[FcmService] Restored order enqueued (no CallKit): ${order.id}');
    } catch (e) {
      debugPrint('[FcmService] Failed to parse restored message: $e');
    }
  }

  static List<OrderItem> _parseItems(String? itemsJson) {
    if (itemsJson == null || itemsJson.isEmpty) {
      return const [OrderItem(name: 'Order items', quantity: 1, price: 0)];
    }
    try {
      final list = jsonDecode(itemsJson) as List;
      return list
          .map((e) => OrderItem.fromMap(e as Map<String, dynamic>))
          .toList();
    } catch (e) {
      return const [OrderItem(name: 'Order items', quantity: 1, price: 0)];
    }
  }

  /// Restore orders that were persisted by the background handler.
  ///
  /// IMPORTANT: Uses showCallKit: false because the background handler
  /// already showed CallKit on the lock screen. Showing it again here
  /// would cause a duplicate notification (the bug where accepting an
  /// order on the lock screen triggers a second call screen).
  static Future<void> _restorePendingFcmOrders(
    QueueService queueService,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Reload to get latest data (background isolate may have written)
      await prefs.reload();
      final ordersJson = prefs.getStringList(_pendingFcmOrdersKey) ?? [];

      if (ordersJson.isEmpty) return;

      // Clear FIRST to prevent any race condition where another restore
      // could read the same orders before we finish processing.
      await prefs.remove(_pendingFcmOrdersKey);

      for (final json in ordersJson) {
        try {
          final map = jsonDecode(json) as Map<String, dynamic>;
          final order = OrderModel.fromMap(map);
          if (!order.isExpired) {
            // showCallKit: false — background handler already showed it.
            // This only adds the order to QueueService's in-memory state.
            queueService.enqueueOrder(order, showCallKit: false);
          }
        } catch (e) {
          debugPrint('[FcmService] Failed to restore FCM order: $e');
        }
      }
    } catch (e) {
      debugPrint('[FcmService] Failed to restore FCM orders: $e');
    }
  }

  static Future<void> _sendTokenToBackend(String token) async {
    if (token.isEmpty) return;
    if (_fcmTokenEndpoint.isEmpty) {
      debugPrint('[FcmService] FCM token endpoint not configured');
      return;
    }

    final uri = Uri.tryParse(_fcmTokenEndpoint);
    if (uri == null) {
      debugPrint('[FcmService] Invalid FCM token endpoint');
      return;
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final lastSent = prefs.getString(_lastSentFcmTokenKey);
      if (lastSent == token) return;

      final storage = await StorageService.getInstance();
      final riderId = storage.getRiderId();

      final payload = jsonEncode({
        'DeviceToken': token,
        'DropAddress': '',
        'EstimatedPay': '',
        'MerchantName': riderId,
        'Distance': '',
        'Platform': Platform.operatingSystem,
      });

      final client = HttpClient();
      try {
        final request = await client.postUrl(uri);
        request.headers.contentType = ContentType.json;
        request.add(utf8.encode(payload));
        final response = await request.close();

        final body = await response.transform(utf8.decoder).join();

        if (response.statusCode >= 200 && response.statusCode < 300) {
          await prefs.setString(_lastSentFcmTokenKey, token);
          debugPrint('[FcmService] FCM token synced');
          debugPrint('[FcmService] Backend response: $body');
        } else {
          debugPrint(
            '[FcmService] FCM token sync failed: ${response.statusCode} - $body',
          );
        }
      } finally {
        client.close(force: true);
      }
    } catch (e, st) {
      debugPrint('[FcmService] FCM token sync error: $e');
      debugPrint(st.toString());
    }
  }

  /// Public helper to force syncing the currently stored token to backend and Firestore.
  static Future<void> syncCurrentToken() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final token = prefs.getString(_currentFcmTokenKey) ?? '';
      if (token.isEmpty) {
        debugPrint('[FcmService] No FCM token available to sync');
        return;
      }
      await _writeTokenToRider(token);
      await _sendTokenToBackend(token);
    } catch (e, st) {
      debugPrint('[FcmService] syncCurrentToken error: $e');
      debugPrint(st.toString());
    }
  }

  static Future<void> _persistFcmTokenIfChanged(String token) async {
    if (token.isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final existing = prefs.getString(_currentFcmTokenKey);
      if (existing == token) return;
      await prefs.setString(_currentFcmTokenKey, token);
      debugPrint('[FcmService] FCM token updated in local state');
    } catch (e) {
      debugPrint('[FcmService] Failed to persist FCM token: $e');
    }
  }

  static Future<void> _writeTokenToRider(String token) async {
    if (token.isEmpty) return;
    try {
      final storage = await StorageService.getInstance();
      final riderId = storage.getRiderId();
      await FirebaseFirestore.instance.collection('riders').doc(riderId).set({
        'fcmToken': token,
        'lastSeenAt': Timestamp.now(),
      }, SetOptions(merge: true));
      debugPrint('[FcmService] FCM token stored for rider: $riderId');
    } catch (e) {
      debugPrint('[FcmService] Failed to store token in Firestore: $e');
    }
  }
}

/// Top-level background message handler.
/// Must be a top-level function (not a class method).
/// Runs in a separate isolate - cannot access QueueService.
/// Shows lock screen CallKit notification immediately and persists the order.
/// When app resumes, QueueService restores the persisted order and handles navigation.
///
/// Firebase holds a partial wake lock during this handler's execution.
/// We must complete all work (persist + show notification) before returning,
/// otherwise the CPU may sleep and the notification won't display.
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  debugPrint('[FcmService] Background message: ${message.messageId}');

  try {
    final data = message.data;
    if (data.isEmpty) return;

    final now = DateTime.now();
    final items = _parseItemsForPersistence(data['items']);
    final subtitle = data['subtitle'] ?? '';

    // Build order map for persistence
    final orderMap = <String, dynamic>{
      'id': data['order_id'] ?? 'ORD-${now.millisecondsSinceEpoch}',
      'orderType': data['order_type'] ?? 'Delivery',
      'restaurantName': data['restaurant_name'] ?? 'Unknown Restaurant',
      'customerName': data['customer_name'] ?? 'Customer',
      'subtitle': subtitle,
      'status': 'pending',
      'items': items,
      'totalAmount': double.tryParse(data['total_amount'] ?? '0') ?? 0.0,
      'createdAt': now.toIso8601String(),
      'receivedAt': now.toIso8601String(),
      'timeoutSeconds': 45,
    };

    // On Android: The native OrderFirebaseMessagingService already shows
    // the custom notification before the Dart handler runs. We only need
    // to persist the order here for state restoration.
    //
    // On iOS: We need to both persist and show CallKit notification.
    if (Platform.isAndroid) {
      await _persistOrderInBackground(orderMap);
    } else {
      await Future.wait([
        _persistOrderInBackground(orderMap),
        _showNotificationForBackground(orderMap),
      ]);
    }

    debugPrint(
      '[FcmService] Background order persisted & notification shown: ${orderMap['id']}',
    );
  } catch (e, st) {
    debugPrint('[FcmService] Background handler error: $e');
    debugPrint(st.toString());
  }
}

/// Persist order to SharedPreferences in background isolate.
/// Separated from main handler so it can run in parallel with notification display.
Future<void> _persistOrderInBackground(Map<String, dynamic> orderMap) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    // Reload to pick up any changes from main isolate
    await prefs.reload();
    final existing = prefs.getStringList(FcmService._pendingFcmOrdersKey) ?? [];
    existing.add(jsonEncode(orderMap));
    await prefs.setStringList(FcmService._pendingFcmOrdersKey, existing);
  } catch (e) {
    debugPrint('[FcmService] Failed to persist order in background: $e');
  }
}

/// Parse items JSON string to list of maps (used in background handler)
List<Map<String, dynamic>> _parseItemsForPersistence(String? itemsJson) {
  if (itemsJson == null || itemsJson.isEmpty) {
    return [
      {'name': 'Order items', 'quantity': 1, 'price': 0.0},
    ];
  }
  try {
    return (jsonDecode(itemsJson) as List).cast<Map<String, dynamic>>();
  } catch (e) {
    return [
      {'name': 'Order items', 'quantity': 1, 'price': 0.0},
    ];
  }
}

/// Show notification in background handler (isolated context).
///
/// Android: Uses the native OrderNotificationHelper via MethodChannel
///          to show custom notification with "Accept" / "Reject" buttons.
/// iOS:     Uses CallKit for native incoming call UI.
///
/// The background isolate creates a temporary MethodChannel on the background
/// engine. This works because firebase_messaging sets up a background
/// FlutterEngine for background message handling.
Future<void> _showNotificationForBackground(
  Map<String, dynamic> orderMap,
) async {
  try {
    if (Platform.isAndroid) {
      await _showNativeNotificationInBackground(orderMap);
    } else {
      await _showCallKitNotificationForBackground(orderMap);
    }
  } catch (e) {
    debugPrint('[FcmService] Failed to show notification in background: $e');
  }
}

/// Show native Android notification from background isolate.
Future<void> _showNativeNotificationInBackground(
  Map<String, dynamic> orderMap,
) async {
  try {
    const channel = MethodChannel('com.qmanja.riders/order_notification');

    final itemsCount = (orderMap['items'] as List?)?.length ?? 0;
    final totalAmount = (orderMap['totalAmount'] as num?)?.toDouble() ?? 0.0;
    final subtitle = orderMap['subtitle'] as String? ?? '';

    final itemsText = '$itemsCount item${itemsCount != 1 ? 's' : ''}';
    final amountText = '\u20B9${totalAmount.toStringAsFixed(2)}';
    final distanceText = subtitle.contains('km')
        ? subtitle.split('\u2022').first.trim()
        : subtitle;

    final orderDetails = '$itemsText \u2022 $distanceText';

    await channel.invokeMethod('showOrderNotification', {
      'orderId': orderMap['id'] as String,
      'restaurantName': orderMap['restaurantName'] as String,
      'orderDetails': orderDetails,
      'amountText': amountText,
      'orderDataJson': jsonEncode(orderMap),
    });

    debugPrint(
      '[FcmService] Native notification shown for: ${orderMap['id']}',
    );
  } catch (e) {
    debugPrint('[FcmService] Native notification failed, falling back to CallKit: $e');
    // Fallback to CallKit if native notification fails
    await _showCallKitNotificationForBackground(orderMap);
  }
}

/// Fallback: Show CallKit notification (used on iOS and as Android fallback).
Future<void> _showCallKitNotificationForBackground(
  Map<String, dynamic> orderMap,
) async {
  final params = CallKitParams(
    id: orderMap['id'] as String,
    nameCaller: orderMap['restaurantName'] as String,
    appName: 'Qmanja Rider',
    avatar: null,
    handle:
        '${(orderMap['items'] as List?)?.length ?? 0} items \u2022 \u20B9${(orderMap['totalAmount'] as num).toStringAsFixed(2)}',
    type: 0,
    duration: ((orderMap['timeoutSeconds'] as int?) ?? 45) * 1000,
    textAccept: 'Accept',
    textDecline: 'Reject',
    missedCallNotification: null,
    extra: orderMap,
    android: const AndroidParams(
      isCustomNotification: true,
      isShowLogo: true,
      isShowFullLockedScreen: true,
      ringtonePath: 'system_ringtone_default',
      backgroundColor: '#1A237E',
      backgroundUrl: null,
      actionColor: '#4CAF50',
      textColor: '#FFFFFF',
      incomingCallNotificationChannelName: 'Incoming Orders',
      missedCallNotificationChannelName: 'Missed Orders',
      isShowCallID: false,
    ),
    ios: const IOSParams(
      iconName: 'CallKitIcon',
      handleType: 'generic',
      supportsVideo: false,
      maximumCallGroups: 1,
      maximumCallsPerCallGroup: 1,
      audioSessionMode: 'default',
      audioSessionActive: true,
      ringtonePath: 'system_ringtone_default',
    ),
  );

  await FlutterCallkitIncoming.showCallkitIncoming(params);
  debugPrint(
    '[FcmService] CallKit notification shown for: ${orderMap['id']}',
  );
}
