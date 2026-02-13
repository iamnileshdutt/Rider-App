# Production Upgrade Plan — Qmanja Rider

## Overview
This plan covers 9 major changes across 25+ files to make the app production-grade.

---

## 1. NOTIFICATION: Full-screen only, no heads-up banner
**Files:** `OrderNotificationHelper.kt`, `OrderNotificationHelper` notification builder

**What changes:**
- Change notification channel importance from `IMPORTANCE_HIGH` to `IMPORTANCE_LOW` — this prevents the heads-up banner from popping while still keeping the notification in the tray as a backup.
- Remove `setCustomHeadsUpContentView` from the notification builder (no heads-up view needed).
- Keep `setFullScreenIntent` → `IncomingOrderActivity` for lock screen / screen off.
- Keep the explicit `startActivity(IncomingOrderActivity)` when screen is ON.
- The notification in the tray (collapsed/expanded) stays as a silent fallback with Accept/Reject buttons.
- Result: Rider always sees the full-screen `IncomingOrderActivity`, never a heads-up banner.

---

## 2. FULL-SCREEN: Bind real API data to IncomingOrderActivity
**Files:** `IncomingOrderActivity.kt`, `activity_incoming_order.xml`, `OrderFirebaseMessagingService.kt`

**What changes:**
- Add more fields to the `IncomingOrderActivity` layout: customer name, items list, order type, distance
- Pass all FCM data fields through the intent extras (business_id, customer_name, items_text, order_type, distance, pickup_address, drop_address)
- Update `OrderFirebaseMessagingService.kt` to forward all FCM data fields
- Update `OrderNotificationHelper.showNotification()` signature to accept all fields and pass them through to IncomingOrderActivity's intent
- Update the Flutter-side `CallService._showAndroidNotification()` to pass all fields via MethodChannel
- Update `MainActivity.kt` MethodChannel handler to pass all fields to `OrderNotificationHelper`

---

## 3. LOCATION: Update lat/lng every 2 seconds during active delivery
**Files:** `location_service.dart`, `location_provider.dart`, `queue_service.dart`, `storage_service.dart`

**What changes:**
- Add a high-frequency location mode (`startHighFrequencyTracking` / `stopHighFrequencyTracking`) that captures location every 2 seconds instead of 15 seconds.
- When `QueueService` transitions to `QueueOrderAccepted` or `QueueDelivering`, start high-frequency mode.
- When delivery completes or order is cancelled, revert to normal 15-second interval (or stop entirely if rider goes offline).
- Write high-frequency updates to Firestore `riders/{uid}/locations` so backend can track in real-time.
- Also update the `orders/{orderId}` doc with `riderLat` and `riderLng` fields every 2 seconds for customer-facing tracking.

---

## 4. BUSINESS FILTERING: Filter orders by rider's allowed businessIds
**Files:** `auth_service.dart`, `order_model.dart`, `fcm_service.dart`, `queue_service.dart`, `OrderFirebaseMessagingService.kt`

**What changes:**
- **Firestore rider doc** gets a new `businessIds: List<String>` field (list of allowed business IDs).
- **OrderModel** gets a new `businessId: String` field.
- `_createRiderDocument()` initializes `businessIds: []` (admin sets these).
- `AuthService` loads and caches the rider's `businessIds` on login.
- `FcmService._handleMessage()` checks if the incoming order's `business_id` is in the rider's `businessIds` list before enqueuing. If not allowed, silently ignore.
- `OrderFirebaseMessagingService.kt` (native): reads the rider's allowed businessIds from SharedPreferences (cached by Flutter on login) and filters before showing notification.
- FCM payload must include `business_id` field.

---

## 5. NAVIGATION: Back buttons on appropriate pages
**Files:** `order_details_screen.dart`, `delivery_screen.dart`, `pending_orders_screen.dart`

**What changes:**
- `order_details_screen.dart`: Add `leading: BackButton` in AppBar that navigates back / cancels (since it's state-driven, pressing back won't navigate but we can add a visual back button that triggers cancel confirmation dialog or goes back to pending orders).
- `delivery_screen.dart`: No back button (rider must complete delivery — back button would be dangerous).
- `pending_orders_screen.dart`: Add back button (decline all pending and go idle).
- Note: Since navigation is state-driven via `AppShell`, back buttons trigger state transitions (e.g., decline/cancel) rather than `Navigator.pop()`.

---

## 6. ORDER HISTORY: Orders list page (received + completed)
**Files:** NEW `lib/screens/order_history_screen.dart`, `app_shell.dart`, `home_screen.dart`

**What changes:**
- Create `OrderHistoryScreen` with two tabs: "Received" and "Completed".
- **Received tab**: Firestore query `orders` where `assignedRiderId == currentRiderId` ordered by `acceptedAt` desc.
- **Completed tab**: Firestore query `orders` where `assignedRiderId == currentRiderId AND status == 'delivered'` ordered by `deliveredAt` desc.
- Each order card shows: restaurant name, customer, amount, status badge, timestamp.
- Navigate to it from HomeScreen via an "Order History" button or bottom nav.
- Add a bottom navigation bar to `AppShell` (Home, Orders, Profile) visible only in idle state.

---

## 7. RIDER PROFILE: Profile page
**Files:** NEW `lib/screens/profile_screen.dart`, `app_shell.dart`

**What changes:**
- Create `ProfileScreen` showing rider's info from Firestore: name, email, phone, vehicle type, rating, total deliveries, business IDs, account status.
- Edit capability for name, phone, vehicle type.
- Accessible from bottom navigation.

---

## 8. isActive TOGGLE: Online/offline status with location control
**Files:** `auth_service.dart`, `home_screen.dart`, `location_provider.dart`, `fcm_service.dart`, `main.dart`, `app.dart`, `OrderFirebaseMessagingService.kt`

**What changes:**
- **Firestore rider doc** gets `isActive: bool` field (default false).
- **HomeScreen**: Replace the static "Online" badge with a toggle switch. When toggled:
  - **ON (isActive=true)**: Update Firestore `riders/{uid}.isActive = true`, start location tracking, enable FCM processing.
  - **OFF (isActive=false)**: Update Firestore `riders/{uid}.isActive = false`, stop location tracking service, suppress order notifications.
- **FCM filtering**: Before enqueuing an order, check cached `isActive` status. If false, silently discard.
- **Native side** (`OrderFirebaseMessagingService.kt`): Check SharedPreferences for `rider_is_active` flag before showing notification. If false, skip.
- **AuthService._onAuthenticated**: Set `isActive` to the last known value (default false on first login).
- **On signOut**: Set `isActive = false` and stop location.

---

## 9. LOGIN: Remove signup, add approval check
**Files:** `login_screen.dart`

**What changes:**
- Remove the Sign Up toggle and `_buildToggleRow()` entirely.
- Remove the `_isSignUp` state variable and all conditional Sign Up logic.
- Always show "Sign In" mode only.
- The `_submit()` method always calls `AuthService().signIn()`.
- The AuthGate already checks `isApproved` and routes to `PendingApprovalScreen` if false — this flow stays the same.

---

## 10. PRODUCTION CLEANUP: Remove debug tools
**Files:** `home_screen.dart`, `main.dart`, `seed_service.dart`, `order_model.dart`

**What changes:**
- **home_screen.dart**: Remove the entire `_buildDebugSection()` method and its invocation. Remove `_DebugInfo` class, `_debugInfoFuture`, and all debug-related state.
- **main.dart**: Remove `appVerificationDisabledForTesting: true` (use proper App Check in production). Keep the comment as a note.
- **seed_service.dart**: Delete the file entirely (or keep but never call it).
- **order_model.dart**: Remove `OrderModel.mock()` factory (only used for debug simulation).
- Remove all debug `debugPrint` statements that leak sensitive data (FCM tokens, rider IDs) — keep structural ones but remove token values.

---

## Implementation Order
1. **Login cleanup** (smallest, independent)
2. **Debug tools removal** (independent)
3. **isActive toggle** (required by others)
4. **Notification: no heads-up** (independent)
5. **Full-screen API data binding** (depends on #4)
6. **Business ID filtering** (depends on #3)
7. **Location 2-second updates** (depends on #3)
8. **Order history page** (independent)
9. **Profile page** (independent)
10. **Back buttons** (independent)

---

## Files Created (New)
- `lib/screens/order_history_screen.dart`
- `lib/screens/profile_screen.dart`

## Files Modified
- `OrderNotificationHelper.kt` (#1, #2)
- `IncomingOrderActivity.kt` (#2)
- `activity_incoming_order.xml` (#2)
- `OrderFirebaseMessagingService.kt` (#2, #4, #8)
- `MainActivity.kt` (#2)
- `location_service.dart` (#3)
- `location_provider.dart` (#3)
- `queue_service.dart` (#3, #4)
- `storage_service.dart` (#3)
- `auth_service.dart` (#4, #8)
- `order_model.dart` (#4, #10)
- `fcm_service.dart` (#4, #8)
- `call_service.dart` (#2)
- `home_screen.dart` (#8, #10)
- `app_shell.dart` (#6, #7)
- `app.dart` (theme adjustments)
- `login_screen.dart` (#9)
- `main.dart` (#10)
- `order_details_screen.dart` (#5)
- `delivery_screen.dart` (#5)
- `pending_orders_screen.dart` (#5)
- `seed_service.dart` (delete or keep unused)
- `AndroidManifest.xml` (if needed)
- `pubspec.yaml` (if new deps needed)

## Files Deleted
- `lib/services/seed_service.dart` (dev-only)
