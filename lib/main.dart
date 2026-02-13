import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app.dart';
import 'services/call_service.dart';
import 'services/fcm_service.dart';
import 'services/location_service.dart';
import 'services/notification_service.dart';
import 'services/permission_service.dart';
import 'services/queue_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  // 1. Initialize Firebase (graceful failure if not configured)
  try {
    await Firebase.initializeApp();

    // Register background handler
    FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
    debugPrint('[Main] Firebase initialized');
  } catch (e) {
    debugPrint('[Main] Firebase not configured: $e');
  }

  // 2. Initialize core services
  await NotificationService.initialize();
  CallService().initialize();

  // 3. End any stale CallKit notifications left over from background handler.
  //    The background handler shows CallKit on the lock screen, but when the
  //    app launches (either from accept tap or cold start), those notifications
  //    may linger and cause duplicate call screens. Clear them up front.
  await CallService().endAllCalls();

  // 4. Restore QueueService state from persistence
  final queueService = QueueService();
  await queueService.restoreState();

  // 5. Wire CallKit events -> QueueService
  CallService().onAccept.listen((order) {
    queueService.acceptOrder(order);
  });
  CallService().onDecline.listen((orderId) {
    queueService.declineOrder(orderId);
  });

  // 6. Initialize FCM if user is already logged in.
  //    If not logged in, FCM will be initialized after login via auth listener.
  try {
    if (FirebaseAuth.instance.currentUser != null) {
      await FcmService.initialize(queueService);
    } else {
      bool fcmInitialized = false;
      FirebaseAuth.instance.authStateChanges().listen((user) async {
        if (user != null && !fcmInitialized) {
          fcmInitialized = true;
          await FcmService.initialize(queueService);
        }
      });
    }
  } catch (e) {
    debugPrint('[Main] FCM not available: $e');
  }

  // 7. Request permissions ONCE (graceful - app works with reduced functionality)
  await PermissionService.requestAllOnce();

  // 8. Deferred heavy services
  Future.microtask(() {
    LocationService.initialize();
  });

  runApp(const QmanjaRiderApp());
}
