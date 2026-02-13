import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/order_model.dart';
import '../models/queue_state.dart';
import 'call_service.dart';
import 'location_service.dart';
import 'storage_service.dart';

/// The single source of truth for all order lifecycle management.
///
/// Implements a formal finite state machine with these states:
/// - QueueIdle: No orders pending or active
/// - QueueHasPending: One or more orders awaiting acceptance
/// - QueueOrderAccepted: Rider accepted an order, preparing for delivery
/// - QueueDelivering: Rider is en-route to deliver
///
/// All state transitions are:
/// - Idempotent: Double-accept, double-decline are safe no-ops
/// - Persisted: Survives app restart via SharedPreferences
/// - Audited: Every transition is logged with timestamp
///
/// CallKit Integration:
/// - Shows lock screen notification when orders are enqueued
/// - Dismisses notification when order is accepted/declined/expired
class QueueService extends ChangeNotifier {
  QueueService._internal();
  static final QueueService instance = QueueService._internal();
  factory QueueService() => instance;

  // Persistence keys
  static const String _pendingOrdersKey = 'queue_pending_orders';
  static const String _activeOrderKey = 'queue_active_order';
  static const String _isDeliveringKey = 'queue_is_delivering';
  static const String _auditLogKey = 'queue_audit_log';
  static const int _maxAuditEntries = 200;

  // State
  final List<OrderModel> _pendingOrders = [];
  OrderModel? _activeOrder;
  bool _isDelivering = false;
  Timer? _expirationTimer;

  /// Current queue state as a sealed class for exhaustive switch.
  QueueState get state {
    if (_activeOrder != null) {
      if (_isDelivering) {
        return QueueDelivering(_activeOrder!, pendingOrders: _pendingOrders);
      }
      return QueueOrderAccepted(_activeOrder!, pendingOrders: _pendingOrders);
    }
    if (_pendingOrders.isNotEmpty) {
      return QueueHasPending(List.unmodifiable(_pendingOrders));
    }
    return const QueueIdle();
  }

  /// Unmodifiable view of pending orders.
  List<OrderModel> get pendingOrders => List.unmodifiable(_pendingOrders);

  /// The currently active order (accepted or delivering).
  OrderModel? get activeOrder => _activeOrder;

  /// Whether the rider is actively delivering.
  bool get isDelivering => _isDelivering;

  // ============================================================
  // State Transitions
  // ============================================================

  /// Adds an order to the pending queue.
  /// Idempotent: Duplicate order IDs are silently ignored.
  ///
  /// When [showCallKit] is true (default), shows a full-screen
  /// lock screen notification via CallKit. Set to false when
  /// restoring from persistence to avoid duplicate notifications.
  void enqueueOrder(OrderModel order, {bool showCallKit = true}) {
    // Deduplicate by ID
    if (_pendingOrders.any((o) => o.id == order.id)) {
      debugPrint('[QueueService] Duplicate order ignored: ${order.id}');
      return;
    }
    if (_activeOrder?.id == order.id) {
      debugPrint('[QueueService] Order already active: ${order.id}');
      return;
    }

    final oldState = state.toString();
    _pendingOrders.add(order);
    _startExpirationTimer();
    _persist();
    _logTransition(oldState, state.toString(), order.id, 'enqueue');
    notifyListeners();
    debugPrint('[QueueService] Order enqueued: ${order.id}');

    // Show CallKit lock screen notification for the new order
    if (showCallKit) {
      CallService().showIncomingOrderCall(order);
    }
  }

  /// Accepts an order from the pending queue by ID.
  /// Transition: has_pending -> order_accepted
  void acceptOrderById(String orderId) {
    // Idempotent: Already accepted this order
    if (_activeOrder?.id == orderId) {
      debugPrint('[QueueService] Order already active: $orderId');
      return;
    }

    // Guard: Cannot accept while delivering
    if (_isDelivering) {
      debugPrint('[QueueService] Cannot accept while delivering');
      return;
    }

    // Guard: Cannot accept if already have an active order
    if (_activeOrder != null) {
      debugPrint('[QueueService] Already have active order: ${_activeOrder!.id}');
      return;
    }

    // Find in pending
    final index = _pendingOrders.indexWhere((o) => o.id == orderId);
    if (index == -1) {
      debugPrint('[QueueService] Order not found in pending: $orderId');
      return;
    }

    final oldState = state.toString();
    _activeOrder = _pendingOrders.removeAt(index).copyWith(status: 'accepted');
    _persist();
    _logTransition(oldState, state.toString(), orderId, 'accept');
    notifyListeners();
    debugPrint('[QueueService] Order accepted: $orderId');

    // End the CallKit call immediately so the "on-call" screen never shows
    CallService().endAllCalls();

    // Update Firestore in background
    _updateOrderInFirestore(orderId, 'accepted');
  }

  /// Accepts an order directly (from CallKit callback with full order).
  void acceptOrder(OrderModel order) {
    // Idempotent: Already accepted this order
    if (_activeOrder?.id == order.id) {
      debugPrint('[QueueService] Order already active: ${order.id}');
      return;
    }

    if (_activeOrder != null || _isDelivering) {
      debugPrint('[QueueService] Cannot accept: already have active order');
      return;
    }

    final oldState = state.toString();
    // Remove from pending if exists
    _pendingOrders.removeWhere((o) => o.id == order.id);
    _activeOrder = order.copyWith(status: 'accepted');
    _persist();
    _logTransition(oldState, state.toString(), order.id, 'accept_direct');
    notifyListeners();
    debugPrint('[QueueService] Order accepted directly: ${order.id}');

    // Switch to 2-second location updates for active delivery
    LocationService.setHighFrequency();

    // End the CallKit call immediately so the "on-call" screen never shows
    CallService().endAllCalls();

    // Also clear the persisted FCM orders to prevent the same order from
    // being restored again by _restorePendingFcmOrders (race condition).
    _clearAcceptedOrderFromFcmPersistence(order.id);

    // Update Firestore in background
    _updateOrderInFirestore(order.id, 'accepted');
  }

  /// Starts delivery for the active order.
  /// Transition: order_accepted -> delivering
  void startDelivery() {
    if (_activeOrder == null) {
      debugPrint('[QueueService] No active order to start delivery');
      return;
    }
    if (_isDelivering) {
      debugPrint('[QueueService] Already delivering');
      return;
    }

    final oldState = state.toString();
    _isDelivering = true;
    _activeOrder = _activeOrder!.copyWith(status: 'delivering');
    _persist();
    _logTransition(oldState, state.toString(), _activeOrder!.id, 'start_delivery');
    notifyListeners();
    debugPrint('[QueueService] Delivery started: ${_activeOrder!.id}');

    // Update Firestore
    _updateOrderInFirestore(_activeOrder!.id, 'delivering');
  }

  /// Completes the current delivery.
  /// Transition: delivering -> idle or has_pending
  void completeDelivery() {
    if (_activeOrder == null || !_isDelivering) {
      debugPrint('[QueueService] No delivery to complete');
      return;
    }

    final oldState = state.toString();
    final completedId = _activeOrder!.id;
    _activeOrder = null;
    _isDelivering = false;
    _persist();
    _logTransition(oldState, state.toString(), completedId, 'complete');
    notifyListeners();
    debugPrint('[QueueService] Delivery completed: $completedId');

    // Revert to normal location update frequency
    LocationService.setNormalFrequency();

    // Update Firestore
    _updateOrderInFirestore(completedId, 'delivered');
  }

  /// Declines/removes an order from the pending queue.
  void declineOrder(String orderId) {
    final index = _pendingOrders.indexWhere((o) => o.id == orderId);
    if (index == -1) {
      debugPrint('[QueueService] Order not in pending: $orderId');
      return;
    }

    final oldState = state.toString();
    _pendingOrders.removeAt(index);
    _persist();
    _logTransition(oldState, state.toString(), orderId, 'decline');
    notifyListeners();
    debugPrint('[QueueService] Order declined: $orderId');

    // End the CallKit call immediately
    CallService().endCall(orderId);

    // Update Firestore
    _updateOrderInFirestore(orderId, 'declined');
  }

  /// Cancels the current active order (returns to idle or has_pending).
  void cancelActiveOrder() {
    if (_activeOrder == null) {
      debugPrint('[QueueService] No active order to cancel');
      return;
    }

    final oldState = state.toString();
    final cancelledId = _activeOrder!.id;
    _activeOrder = null;
    _isDelivering = false;
    _persist();
    _logTransition(oldState, state.toString(), cancelledId, 'cancel');
    notifyListeners();
    debugPrint('[QueueService] Order cancelled: $cancelledId');

    // Revert to normal location update frequency
    LocationService.setNormalFrequency();
  }

  // ============================================================
  // FCM Persistence Cleanup
  // ============================================================

  /// Removes an accepted order from the background FCM persistence store.
  /// Prevents the race condition where _restorePendingFcmOrders re-enqueues
  /// an order that was already accepted from the lock screen CallKit.
  Future<void> _clearAcceptedOrderFromFcmPersistence(String orderId) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final ordersJson =
          prefs.getStringList('pending_fcm_orders') ?? [];
      if (ordersJson.isEmpty) return;

      final filtered = ordersJson.where((json) {
        try {
          final map = jsonDecode(json) as Map<String, dynamic>;
          return map['id'] != orderId;
        } catch (_) {
          return true; // Keep unparseable entries (defensive)
        }
      }).toList();

      if (filtered.length != ordersJson.length) {
        await prefs.setStringList('pending_fcm_orders', filtered);
        debugPrint(
          '[QueueService] Cleared accepted order $orderId from FCM persistence',
        );
      }
    } catch (e) {
      debugPrint('[QueueService] Failed to clear FCM persistence: $e');
    }
  }

  // ============================================================
  // Expiration Timer
  // ============================================================

  void _startExpirationTimer() {
    _expirationTimer?.cancel();
    _expirationTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      _checkExpirations();
    });
  }

  void _checkExpirations() {
    final expired = _pendingOrders.where((o) => o.isExpired).toList();
    if (expired.isEmpty) return;

    for (final order in expired) {
      final oldState = state.toString();
      _pendingOrders.remove(order);
      _logTransition(oldState, state.toString(), order.id, 'expire');
      debugPrint('[QueueService] Order expired: ${order.id}');

      // Dismiss the CallKit notification for expired order
      CallService().endCall(order.id);
    }

    if (expired.isNotEmpty) {
      _persist();
      notifyListeners();
    }

    // Stop timer if no pending orders
    if (_pendingOrders.isEmpty) {
      _expirationTimer?.cancel();
      _expirationTimer = null;
    }
  }

  // ============================================================
  // Persistence
  // ============================================================

  Future<void> _persist() async {
    final prefs = await SharedPreferences.getInstance();

    // Pending orders
    final pendingJson = _pendingOrders.map((o) => jsonEncode(o.toMap())).toList();
    await prefs.setStringList(_pendingOrdersKey, pendingJson);

    // Active order
    if (_activeOrder != null) {
      await prefs.setString(_activeOrderKey, jsonEncode(_activeOrder!.toMap()));
    } else {
      await prefs.remove(_activeOrderKey);
    }

    // Delivering flag
    await prefs.setBool(_isDeliveringKey, _isDelivering);
  }

  /// Restores state from SharedPreferences on cold start.
  Future<void> restoreState() async {
    final prefs = await SharedPreferences.getInstance();

    // Restore pending orders (without showing CallKit - they may already have notifications)
    final pendingJson = prefs.getStringList(_pendingOrdersKey) ?? [];
    _pendingOrders.clear();
    for (final json in pendingJson) {
      try {
        final map = jsonDecode(json) as Map<String, dynamic>;
        final order = OrderModel.fromMap(map);
        // Skip already expired orders
        if (!order.isExpired) {
          _pendingOrders.add(order);
        }
      } catch (e) {
        debugPrint('[QueueService] Failed to restore pending order: $e');
      }
    }

    // Restore active order
    final activeJson = prefs.getString(_activeOrderKey);
    if (activeJson != null) {
      try {
        final map = jsonDecode(activeJson) as Map<String, dynamic>;
        _activeOrder = OrderModel.fromMap(map);
      } catch (e) {
        debugPrint('[QueueService] Failed to restore active order: $e');
      }
    }

    // Restore delivering flag
    _isDelivering = prefs.getBool(_isDeliveringKey) ?? false;

    // Start expiration timer if we have pending orders
    if (_pendingOrders.isNotEmpty) {
      _startExpirationTimer();
    }

    debugPrint('[QueueService] State restored: ${state.toString()}');
    notifyListeners();
  }

  /// Clears all queue state (for debugging/testing).
  Future<void> clearAll() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_pendingOrdersKey);
    await prefs.remove(_activeOrderKey);
    await prefs.remove(_isDeliveringKey);

    _pendingOrders.clear();
    _activeOrder = null;
    _isDelivering = false;
    _expirationTimer?.cancel();
    _expirationTimer = null;

    // End all CallKit notifications
    await CallService().endAllCalls();

    notifyListeners();
    debugPrint('[QueueService] All state cleared');
  }

  // ============================================================
  // Audit Log
  // ============================================================

  Future<void> _logTransition(
    String fromState,
    String toState,
    String orderId,
    String trigger,
  ) async {
    final entry = {
      'timestamp': DateTime.now().toIso8601String(),
      'from': fromState,
      'to': toState,
      'orderId': orderId,
      'trigger': trigger,
    };

    final prefs = await SharedPreferences.getInstance();
    final log = prefs.getStringList(_auditLogKey) ?? [];
    log.add(jsonEncode(entry));

    // Keep only recent entries
    if (log.length > _maxAuditEntries) {
      log.removeRange(0, log.length - _maxAuditEntries);
    }

    await prefs.setStringList(_auditLogKey, log);
  }

  /// Retrieves the audit log for debugging.
  Future<List<Map<String, dynamic>>> getAuditLog() async {
    final prefs = await SharedPreferences.getInstance();
    final log = prefs.getStringList(_auditLogKey) ?? [];
    return log.map((json) => jsonDecode(json) as Map<String, dynamic>).toList();
  }

  // ============================================================
  // Firestore Sync
  // ============================================================

  /// Updates order status in Firestore. Runs in background,
  /// never blocks the UI, and fails silently if offline.
  Future<void> _updateOrderInFirestore(String orderId, String status) async {
    try {
      final db = FirebaseFirestore.instance;
      final storage = await StorageService.getInstance();
      final riderId = storage.getRiderId();

      final updateData = <String, dynamic>{
        'status': status,
        'updatedAt': Timestamp.now(),
      };

      // Add rider info on accept
      if (status == 'accepted') {
        updateData['assignedRiderId'] = riderId;
        updateData['acceptedAt'] = Timestamp.now();
      } else if (status == 'delivering') {
        updateData['pickedUpAt'] = Timestamp.now();
      } else if (status == 'delivered') {
        updateData['deliveredAt'] = Timestamp.now();
      } else if (status == 'declined') {
        updateData['declinedBy'] = FieldValue.arrayUnion([riderId]);
      }

      await db.collection('orders').doc(orderId).set(
        updateData,
        SetOptions(merge: true),
      );

      // Also log event in subcollection
      await db
          .collection('orders')
          .doc(orderId)
          .collection('events')
          .add({
        'timestamp': Timestamp.now(),
        'from': '',
        'to': status,
        'trigger': status,
        'riderId': riderId,
      });

      debugPrint('[QueueService] Firestore updated: $orderId -> $status');
    } catch (e) {
      debugPrint('[QueueService] Firestore update failed: $e');
      // Fail silently - local state is the source of truth
    }
  }

  @override
  void dispose() {
    _expirationTimer?.cancel();
    super.dispose();
  }
}
