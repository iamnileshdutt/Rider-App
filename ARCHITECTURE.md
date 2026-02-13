# Qmanja Rider App - Architecture Documentation

## Overview

The Qmanja Rider app is a Flutter-based delivery rider application that manages incoming delivery orders with a queue-based architecture, lock screen notifications, and Firebase Cloud Messaging (FCM) for real-time order delivery.

---

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [State Machine](#state-machine)
3. [Lock Screen Notifications](#lock-screen-notifications)
4. [Firebase Cloud Messaging](#firebase-cloud-messaging)
5. [Service Layer](#service-layer)
6. [Screen Navigation](#screen-navigation)
7. [Order Lifecycle](#order-lifecycle)
8. [Testing](#testing)
9. [Firebase Setup](#firebase-setup)

---

## Architecture Overview

### Core Principles

1. **Single Source of Truth**: `QueueService` manages all order state
2. **Declarative Navigation**: Screen shown is derived from queue state
3. **Passive Services**: Services emit events, don't mutate state directly
4. **Idempotent Operations**: All state transitions are safe to call multiple times
5. **Persistence**: Queue state survives app restart

### File Structure

```
lib/
├── main.dart                    # App entry point, service initialization
├── app.dart                     # MaterialApp with theme
├── app_shell.dart               # Declarative navigation via Consumer<QueueService>
│
├── models/
│   ├── order_model.dart         # Order data model with expiration logic
│   ├── queue_state.dart         # Sealed classes for FSM states
│   └── location_model.dart      # GPS location model
│
├── services/
│   ├── queue_service.dart       # FSM core - single source of truth
│   ├── call_service.dart        # CallKit lock screen notifications
│   ├── fcm_service.dart         # Firebase Cloud Messaging
│   ├── notification_service.dart # Local notifications
│   ├── location_service.dart    # GPS tracking
│   ├── permission_service.dart  # One-time permission requests
│   └── storage_service.dart     # Shared preferences helpers
│
├── providers/
│   └── location_provider.dart   # Location state for UI
│
└── screens/
    ├── home_screen.dart         # Idle state - waiting for orders
    ├── pending_orders_screen.dart # List of incoming orders
    ├── order_details_screen.dart  # Accepted order details
    ├── delivery_screen.dart       # Active delivery progress
    └── incoming_order_screen.dart # Full-screen order modal (fallback)
```

---

## State Machine

The app uses a formal finite state machine implemented with Dart 3 sealed classes:

```
                FCM order arrives
  ┌──────────┐ ─────────────────► ┌─────────────────────┐
  │   IDLE   │                    │  HAS_PENDING_ORDERS │
  └──────────┘                    └─────────────────────┘
       ▲                                    │
       │  complete/decline last             │ rider taps Accept
       │                                    ▼
       │                           ┌─────────────────────┐
       │                           │   ORDER_ACCEPTED    │
       │                           └─────────────────────┘
       │                                    │
       │                                    │ tap "Start Delivery"
       │                                    ▼
       │                           ┌─────────────────────┐
       └────────────────────────── │    DELIVERING       │
              order completed      └─────────────────────┘
```

### States (queue_state.dart)

```dart
sealed class QueueState { const QueueState(); }

final class QueueIdle extends QueueState {
  const QueueIdle();
}

final class QueueHasPending extends QueueState {
  final List<OrderModel> pendingOrders;
  const QueueHasPending(this.pendingOrders);
}

final class QueueOrderAccepted extends QueueState {
  final OrderModel activeOrder;
  final List<OrderModel> pendingOrders;
  const QueueOrderAccepted(this.activeOrder, {this.pendingOrders = const []});
}

final class QueueDelivering extends QueueState {
  final OrderModel activeOrder;
  final List<OrderModel> pendingOrders;
  const QueueDelivering(this.activeOrder, {this.pendingOrders = const []});
}
```

### State Transitions (queue_service.dart)

| Method | From State | To State | Triggers |
|--------|-----------|----------|----------|
| `enqueueOrder()` | Idle | HasPending | FCM, debug button |
| `enqueueOrder()` | HasPending | HasPending | Append to list |
| `acceptOrder()` | HasPending | OrderAccepted | UI button, CallKit |
| `startDelivery()` | OrderAccepted | Delivering | UI button |
| `completeDelivery()` | Delivering | Idle/HasPending | UI button |
| `declineOrder()` | HasPending | HasPending/Idle | UI button, CallKit |
| `cancelActiveOrder()` | OrderAccepted/Delivering | Idle/HasPending | UI button |

---

## Lock Screen Notifications

### How It Works

When a new order arrives, the app shows a **full-screen notification** that appears even when:
- Device is locked
- App is in background
- App is terminated

This is achieved using `flutter_callkit_incoming` package which provides:
- **Android**: Full-screen intent notification over lock screen
- **iOS**: Native CallKit UI (like a phone call)

### CallService (call_service.dart)

```dart
// Show lock screen notification for new order
CallService().showIncomingOrderCall(order);

// Dismiss notification when order is handled
CallService().endCall(orderId);

// Listen for user actions
CallService().onAccept.listen((order) => /* handle accept */);
CallService().onDecline.listen((orderId) => /* handle decline */);
```

### Integration with QueueService

The `QueueService` automatically manages CallKit notifications:

```dart
void enqueueOrder(OrderModel order, {bool showCallKit = true}) {
  // ... add to queue ...

  // Show lock screen notification
  if (showCallKit) {
    CallService().showIncomingOrderCall(order);
  }
}

void declineOrder(String orderId) {
  // ... remove from queue ...

  // Dismiss notification
  CallService().endCall(orderId);
}
```

### Android Configuration

The `AndroidManifest.xml` must include:

```xml
<!-- Full-screen intent permission -->
<uses-permission android:name="android.permission.USE_FULL_SCREEN_INTENT" />
<uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM" />

<!-- Foreground service for ongoing notification -->
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_PHONE_CALL" />
```

### Notification Parameters

```dart
CallKitParams(
  id: order.id,
  nameCaller: order.restaurantName,
  handle: '₹${order.totalAmount} • ${order.items.length} items',
  duration: 45000, // 45 second timeout
  textAccept: 'Accept Order',
  textDecline: 'Decline',
  extra: order.toMap(), // Full order data for callback

  android: AndroidParams(
    isShowFullLockedScreen: true, // Full-screen on lock screen
    backgroundColor: '#1A237E',   // Deep indigo
    actionColor: '#4CAF50',       // Green accept button
    ringtonePath: 'system_ringtone_default',
  ),
);
```

---

## Firebase Cloud Messaging

### Overview

Orders are delivered via FCM push notifications. The app handles three scenarios:

1. **Foreground**: App is visible → enqueue directly
2. **Background**: App is running but not visible → show CallKit + persist
3. **Terminated**: App was killed → persist for restoration

### FCM Service (fcm_service.dart)

```dart
// Initialize in main.dart
await FcmService.initialize(queueService);

// Register background handler
FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
```

### Expected FCM Payload

```json
{
  "data": {
    "order_id": "ORD-123456",
    "order_type": "Delivery",
    "restaurant_name": "Burger Palace",
    "customer_name": "John Smith",
    "subtitle": "2.3 km away",
    "total_amount": "27.45",
    "items": "[{\"name\":\"Burger\",\"quantity\":2,\"price\":8.99}]"
  }
}
```

### Background Handler

When FCM arrives while app is terminated or in background:

```dart
@pragma('vm:entry-point')
Future<void> firebaseMessagingBackgroundHandler(RemoteMessage message) async {
  // 1. Parse order from message data
  // 2. Persist to SharedPreferences (cannot access QueueService in isolate)
  // 3. Show CallKit notification
  // On next app open, QueueService.restoreState() picks up persisted orders
}
```

---

## Service Layer

### Initialization Order (main.dart)

```dart
Future<void> main() async {
  // 1. Firebase (graceful if not configured)
  await Firebase.initializeApp();
  FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);

  // 2. Core services
  await NotificationService.initialize();
  CallService().initialize();

  // 3. QueueService (restores persisted state)
  final queueService = QueueService();
  await queueService.restoreState();

  // 4. Wire CallKit events → QueueService
  CallService().onAccept.listen((order) => queueService.acceptOrder(order));
  CallService().onDecline.listen((id) => queueService.declineOrder(id));

  // 5. FCM → QueueService (graceful if Firebase not configured)
  await FcmService.initialize(queueService);

  // 6. Permissions (once per install)
  await PermissionService.requestAllOnce();

  // 7. Deferred heavy services
  Future.microtask(() => LocationService.initialize());

  runApp(const QmanjaRiderApp());
}
```

### Service Responsibilities

| Service | Responsibility |
|---------|---------------|
| `QueueService` | Order queue state, FSM transitions, persistence |
| `CallService` | Lock screen notifications, event emission |
| `FcmService` | FCM token management, message handling |
| `NotificationService` | Local notifications |
| `LocationService` | GPS tracking |
| `PermissionService` | One-time permission requests |

---

## Screen Navigation

### Declarative Navigation (app_shell.dart)

Navigation is driven entirely by `QueueService.state`:

```dart
class AppShell extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Consumer<QueueService>(
      builder: (context, queue, _) {
        return switch (queue.state) {
          QueueIdle() => const HomeScreen(),

          QueueHasPending(:final pendingOrders) =>
            PendingOrdersScreen(orders: pendingOrders),

          QueueOrderAccepted(:final activeOrder, :final pendingOrders) =>
            OrderDetailsScreen(order: activeOrder, pendingOrders: pendingOrders),

          QueueDelivering(:final activeOrder, :final pendingOrders) =>
            DeliveryScreen(order: activeOrder, pendingOrders: pendingOrders),
        };
      },
    );
  }
}
```

### Screen → State Mapping

| Queue State | Screen Shown |
|------------|--------------|
| `QueueIdle` | `HomeScreen` |
| `QueueHasPending` | `PendingOrdersScreen` |
| `QueueOrderAccepted` | `OrderDetailsScreen` |
| `QueueDelivering` | `DeliveryScreen` |

---

## Order Lifecycle

### 1. Order Arrival

```
FCM Message → FcmService → QueueService.enqueueOrder()
                                    ↓
                          Show CallKit notification
                                    ↓
                          UI switches to PendingOrdersScreen
```

### 2. Order Acceptance

```
User taps "Accept" (UI or CallKit)
          ↓
  QueueService.acceptOrder()
          ↓
    Dismiss CallKit notification
          ↓
  UI switches to OrderDetailsScreen
```

### 3. Delivery

```
User taps "Start Delivery"
          ↓
  QueueService.startDelivery()
          ↓
  UI switches to DeliveryScreen
          ↓
User taps "Complete Delivery"
          ↓
  QueueService.completeDelivery()
          ↓
  UI switches to HomeScreen (or PendingOrdersScreen if more orders)
```

### 4. Order Expiration

```
Order timeout (default 45 seconds)
          ↓
  QueueService._checkExpirations()
          ↓
    Remove from pending list
          ↓
    Dismiss CallKit notification
```

---

## Testing

### Debug Tools (HomeScreen)

The home screen includes debug tools for testing:

```dart
// Simulate a single incoming order
QueueService.instance.enqueueOrder(OrderModel.mock());

// Add multiple mock orders
for (int i = 0; i < 3; i++) {
  Future.delayed(Duration(milliseconds: i * 200), () {
    QueueService.instance.enqueueOrder(OrderModel.mock());
  });
}
```

### Testing Lock Screen Notifications

1. Launch app
2. Lock device
3. Send FCM test message (or use debug button before locking)
4. Verify full-screen notification appears
5. Test Accept/Decline buttons

### FCM Test Payload (Firebase Console)

```json
{
  "to": "<device-fcm-token>",
  "data": {
    "order_id": "ORD-TEST-001",
    "restaurant_name": "Test Restaurant",
    "customer_name": "Test Customer",
    "total_amount": "99.99",
    "items": "[{\"name\":\"Test Item\",\"quantity\":1,\"price\":99.99}]"
  }
}
```

---

## Firebase Setup

### Prerequisites

1. Create Firebase project at https://console.firebase.google.com
2. Add Android app with package name: `com.example.qmanja_rider`
3. Download `google-services.json`

### Android Configuration

1. Place `google-services.json` in `android/app/`

2. `android/build.gradle.kts`:
```kotlin
buildscript {
    dependencies {
        classpath("com.google.gms:google-services:4.4.2")
    }
}
```

3. `android/app/build.gradle.kts`:
```kotlin
plugins {
    id("com.google.gms.google-services")
}
```

### Graceful Degradation

If Firebase is not configured, the app still works:
- Mock orders via debug button
- Local state management
- All UI features functional

Firebase errors are caught and logged:
```
[Main] Firebase not configured: PlatformException(...)
[FcmService] Initialization failed: [core/no-app] No Firebase App...
```

---

## Persistence

### SharedPreferences Keys

| Key | Type | Description |
|-----|------|-------------|
| `queue_pending_orders` | List<String> | JSON-encoded pending orders |
| `queue_active_order` | String | JSON-encoded active order |
| `queue_is_delivering` | bool | Delivering state flag |
| `queue_audit_log` | List<String> | State transition history |
| `pending_fcm_orders` | List<String> | Orders from background FCM |
| `perm_asked_<permission>` | bool | Permission request tracking |

### Cold Start Restoration

On app launch, `QueueService.restoreState()`:
1. Loads pending orders from SharedPreferences
2. Filters out expired orders
3. Restores active order and delivering flag
4. Starts expiration timer if needed

---

## Audit Log

Every state transition is logged for debugging:

```dart
{
  "timestamp": "2024-01-15T10:30:00.000Z",
  "from": "Instance of 'QueueIdle'",
  "to": "Instance of 'QueueHasPending'",
  "orderId": "ORD-123456",
  "trigger": "enqueue"
}
```

Retrieve via:
```dart
final log = await QueueService.instance.getAuditLog();
```

---

## Error Handling

### Graceful Degradation

- Firebase not configured → App works without FCM
- Permissions denied → App works with reduced functionality
- CallKit fails → Orders still visible in UI

### Idempotent Operations

All queue operations are safe to call multiple times:
- Duplicate order IDs ignored
- Double-accept no-op
- Double-decline no-op

---

## Dependencies

```yaml
dependencies:
  flutter:
    sdk: flutter

  # State management
  provider: ^6.0.0

  # Firebase
  firebase_core: ^3.12.1
  firebase_messaging: ^15.2.5

  # Notifications
  flutter_callkit_incoming: ^2.0.0
  flutter_local_notifications: ^18.0.1

  # Location
  geolocator: ^13.0.2

  # Permissions
  permission_handler: ^11.3.1

  # Storage
  shared_preferences: ^2.3.5
```

---

## Troubleshooting

### Lock screen notification not showing

1. Check `USE_FULL_SCREEN_INTENT` permission in manifest
2. Verify notification channel importance is HIGH
3. Test on physical device (emulators may not support)
4. Check battery optimization settings

### FCM not receiving messages

1. Verify `google-services.json` is in place
2. Check FCM token in debug logs
3. Ensure notification permission is granted
4. Test with Firebase Console directly

### Orders not persisting

1. Check SharedPreferences access
2. Verify order serialization/deserialization
3. Look for errors in debug logs

---

## Future Enhancements

- [ ] Custom notification sounds
- [ ] Order batching/multi-pickup
- [ ] Real-time order tracking
- [ ] Backend API integration
- [ ] Analytics and reporting
- [ ] Offline mode improvements
