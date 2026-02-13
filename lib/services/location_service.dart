import 'dart:async';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';

import '../models/location_model.dart';
import 'notification_service.dart';
import 'storage_service.dart';

/// Background location tracking service.
///
/// Android: Runs as a foreground service with a persistent notification.
/// iOS: Uses background location updates within platform constraints.
///
/// Location updates are captured every ~15 seconds and persisted locally
/// via [StorageService]. When Firebase is integrated, swap the storage
/// call to write to Firestore instead.
class LocationService {
  static final FlutterBackgroundService _service = FlutterBackgroundService();
  static bool _initialized = false;

  // Stream controller to broadcast location updates to the UI
  static final StreamController<LocationUpdate> _locationController =
      StreamController<LocationUpdate>.broadcast();

  /// Stream of location updates for UI consumption.
  static Stream<LocationUpdate> get locationStream =>
      _locationController.stream;

  /// Initialize the background service with platform-specific configuration.
  static Future<void> initialize() async {
    if (_initialized) return;

    // Configure the notification for Android foreground service
    const AndroidNotificationChannel channel = AndroidNotificationChannel(
      NotificationService.locationTrackingChannelId,
      NotificationService.locationTrackingChannelName,
      description: 'Persistent notification while location tracking is active',
      importance: Importance.low,
    );

    final FlutterLocalNotificationsPlugin notificationsPlugin =
        FlutterLocalNotificationsPlugin();

    await notificationsPlugin
        .resolvePlatformSpecificImplementation<
            AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(channel);

    await _service.configure(
      androidConfiguration: AndroidConfiguration(
        onStart: _onServiceStart,
        autoStart: false,
        isForegroundMode: true,
        foregroundServiceTypes: [AndroidForegroundType.location],
        notificationChannelId:
            NotificationService.locationTrackingChannelId,
        initialNotificationTitle: 'Qmanja Rider',
        initialNotificationContent: 'Location tracking active',
        foregroundServiceNotificationId: 8888,
      ),
      iosConfiguration: IosConfiguration(
        autoStart: false,
        onForeground: _onServiceStart,
        onBackground: _onIosBackground,
      ),
    );

    _initialized = true;
    debugPrint('[LocationService] Initialized');
  }

  /// Check and request all required location permissions.
  /// Returns true if all necessary permissions are granted.
  static Future<bool> requestPermissions() async {
    // Step 1: Check if location services are enabled
    bool serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      debugPrint('[LocationService] Location services disabled');
      return false;
    }

    // Step 2: Request "When In Use" permission first
    PermissionStatus status = await Permission.locationWhenInUse.request();
    if (!status.isGranted) {
      debugPrint('[LocationService] When-in-use permission denied');
      return false;
    }

    // Step 3: Request "Always" permission for background tracking
    status = await Permission.locationAlways.request();
    if (!status.isGranted) {
      debugPrint(
          '[LocationService] Always permission denied - will use foreground only');
      // Can still work with whenInUse for foreground service
    }

    return true;
  }

  /// Start the background location tracking service.
  static Future<void> startService() async {
    if (!_initialized) {
      await initialize();
    }

    final bool isRunning = await _service.isRunning();
    if (isRunning) {
      debugPrint('[LocationService] Service already running');
      return;
    }

    await _service.startService();
    debugPrint('[LocationService] Service started');
  }

  /// Stop the background location tracking service.
  static Future<void> stopService() async {
    final bool isRunning = await _service.isRunning();
    if (!isRunning) return;

    _service.invoke('stop');
    debugPrint('[LocationService] Service stop requested');
  }

  /// Switch to high-frequency mode (2-second interval) for active delivery.
  static void setHighFrequency() {
    _service.invoke('setInterval', {'seconds': 2});
    debugPrint('[LocationService] Switched to 2s interval (delivery mode)');
  }

  /// Switch back to normal mode (15-second interval).
  static void setNormalFrequency() {
    _service.invoke('setInterval', {'seconds': 15});
    debugPrint('[LocationService] Switched to 15s interval (normal mode)');
  }

  /// Check if the service is currently running.
  static Future<bool> isRunning() async {
    return await _service.isRunning();
  }
}

// ============================================================
// Background Service Entry Points (must be top-level functions)
// ============================================================

/// Main service entry point - runs in an isolate on Android.
@pragma('vm:entry-point')
Future<void> _onServiceStart(ServiceInstance service) async {
  // Required for plugin access in background isolate
  DartPluginRegistrant.ensureInitialized();

  Timer? locationTimer;
  int intervalSeconds = 15;

  void startTimer() {
    locationTimer?.cancel();
    locationTimer = Timer.periodic(
      Duration(seconds: intervalSeconds),
      (_) => _captureLocation(service),
    );
  }

  // Listen for stop command
  service.on('stop').listen((_) {
    locationTimer?.cancel();
    service.stopSelf();
    debugPrint('[LocationService] Service stopped');
  });

  // Listen for interval change commands
  service.on('setInterval').listen((data) {
    if (data != null && data['seconds'] is int) {
      intervalSeconds = data['seconds'] as int;
      debugPrint('[LocationService] Interval changed to ${intervalSeconds}s');
      startTimer();
    }
  });

  // Update foreground notification (Android)
  if (service is AndroidServiceInstance) {
    service.on('setAsForeground').listen((_) {
      service.setAsForegroundService();
    });
    service.on('setAsBackground').listen((_) {
      service.setAsBackgroundService();
    });

    // Ensure we're running as foreground
    service.setAsForegroundService();
  }

  // Start periodic location updates
  startTimer();

  // Capture initial location immediately
  _captureLocation(service);
}

/// Captures current location, persists it locally, and updates Firestore.
Future<void> _captureLocation(ServiceInstance service) async {
  try {
    final LocationPermission permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      debugPrint('[LocationService] Permission not granted, skipping update');
      return;
    }

    final Position position = await Geolocator.getCurrentPosition(
      locationSettings: const LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: Duration(seconds: 10),
      ),
    );

    final StorageService storage = await StorageService.getInstance();
    final String riderId = storage.getRiderId();

    final LocationUpdate update = LocationUpdate(
      latitude: position.latitude,
      longitude: position.longitude,
      timestamp: DateTime.now(),
      riderId: riderId,
    );

    await storage.saveLocationUpdate(update);

    // Update rider location in Firestore
    if (riderId.isNotEmpty) {
      try {
        await Firebase.initializeApp();
        await FirebaseFirestore.instance
            .collection('riders')
            .doc(riderId)
            .set({
          'lastLocation': GeoPoint(position.latitude, position.longitude),
          'lastLocationAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (e) {
        debugPrint('[LocationService] Firestore update failed: $e');
      }
    }

    service.invoke('locationUpdate', update.toMap());

    if (service is AndroidServiceInstance) {
      service.setForegroundNotificationInfo(
        title: 'Qmanja Rider',
        content:
            'Tracking: ${position.latitude.toStringAsFixed(4)}, ${position.longitude.toStringAsFixed(4)}',
      );
    }
  } catch (e) {
    debugPrint('[LocationService] Error capturing location: $e');
  }
}

/// iOS background fetch handler.
@pragma('vm:entry-point')
Future<bool> _onIosBackground(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  await _captureLocation(service);
  return true;
}
