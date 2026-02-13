import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_background_service/flutter_background_service.dart';

import '../models/location_model.dart';
import '../services/location_service.dart';

/// Manages location tracking state and provides updates to the UI.
class LocationProvider extends ChangeNotifier {
  bool _isTracking = false;
  LocationUpdate? _lastLocation;
  StreamSubscription<Map<String, dynamic>?>? _serviceSubscription;

  /// Whether location tracking is currently active.
  bool get isTracking => _isTracking;

  /// The most recent location update.
  LocationUpdate? get lastLocation => _lastLocation;

  /// Start listening for location updates from the background service.
  void listenToLocationUpdates() {
    _serviceSubscription?.cancel();
    _serviceSubscription = FlutterBackgroundService()
        .on('locationUpdate')
        .listen(_onLocationUpdate);
    debugPrint('[LocationProvider] Listening for location updates');
  }

  /// Start background location tracking.
  Future<void> startTracking() async {
    final bool permissionsGranted = await LocationService.requestPermissions();
    if (!permissionsGranted) {
      debugPrint('[LocationProvider] Permissions not granted');
      return;
    }

    await LocationService.startService();
    listenToLocationUpdates();

    _isTracking = true;
    notifyListeners();
    debugPrint('[LocationProvider] Tracking started');
  }

  /// Stop background location tracking.
  Future<void> stopTracking() async {
    await LocationService.stopService();
    _serviceSubscription?.cancel();
    _serviceSubscription = null;

    _isTracking = false;
    notifyListeners();
    debugPrint('[LocationProvider] Tracking stopped');
  }

  /// Check if the background service is running and sync state.
  Future<void> syncTrackingState() async {
    _isTracking = await LocationService.isRunning();
    if (_isTracking) {
      listenToLocationUpdates();
    }
    notifyListeners();
  }

  void _onLocationUpdate(Map<String, dynamic>? data) {
    if (data == null) return;

    try {
      _lastLocation = LocationUpdate.fromMap(data);
      notifyListeners();
    } catch (e) {
      debugPrint('[LocationProvider] Error parsing location update: $e');
    }
  }

  @override
  void dispose() {
    _serviceSubscription?.cancel();
    super.dispose();
  }
}
