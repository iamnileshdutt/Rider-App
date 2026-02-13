import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../models/location_model.dart';

/// Local data persistence service.
/// Designed as a drop-in replacement target for Firebase Firestore.
/// When Firebase is integrated, swap this service's implementation
/// without changing the rest of the app.
class StorageService {
  static const String _locationHistoryKey = 'location_history';
  static const String _riderIdKey = 'rider_id';
  static const int _maxStoredLocations = 500;

  static StorageService? _instance;
  late final SharedPreferences _prefs;

  StorageService._();

  static Future<StorageService> getInstance() async {
    if (_instance == null) {
      _instance = StorageService._();
      _instance!._prefs = await SharedPreferences.getInstance();
    }
    return _instance!;
  }

  /// Returns the authenticated rider's ID, or generates and persists
  /// a fallback UUID if no rider is logged in.
  String getRiderId() {
    String? riderId = _prefs.getString(_riderIdKey);
    if (riderId == null || riderId.isEmpty) {
      riderId = const Uuid().v4();
      _prefs.setString(_riderIdKey, riderId);
    }
    return riderId;
  }

  /// Sets the rider ID explicitly (e.g., after authentication).
  Future<void> setRiderId(String id) async {
    await _prefs.setString(_riderIdKey, id);
  }

  /// Saves a location update to local storage.
  /// Maintains a rolling window of [_maxStoredLocations] entries.
  Future<void> saveLocationUpdate(LocationUpdate update) async {
    await _writeLocationToFirestore(update);

    final List<String> history =
        _prefs.getStringList(_locationHistoryKey) ?? [];

    history.add(jsonEncode(update.toMap()));

    // Keep only the most recent entries
    if (history.length > _maxStoredLocations) {
      history.removeRange(0, history.length - _maxStoredLocations);
    }

    await _prefs.setStringList(_locationHistoryKey, history);
  }

  /// Retrieves stored location history.
  List<LocationUpdate> getLocationHistory() {
    final List<String> history =
        _prefs.getStringList(_locationHistoryKey) ?? [];

    return history.map((json) {
      return LocationUpdate.fromMap(
        jsonDecode(json) as Map<String, dynamic>,
      );
    }).toList();
  }

  /// Clears all stored location data.
  Future<void> clearLocationHistory() async {
    await _prefs.remove(_locationHistoryKey);
  }

  Future<void> _writeLocationToFirestore(LocationUpdate update) async {
    try {
      final db = FirebaseFirestore.instance;
      final riderRef = db.collection('riders').doc(update.riderId);
      await riderRef.set(
        {
          'lastSeenAt': Timestamp.fromDate(update.timestamp),
        },
        SetOptions(merge: true),
      );
      await riderRef.collection('locations').add({
        'lat': update.latitude,
        'lng': update.longitude,
        'timestamp': Timestamp.fromDate(update.timestamp),
      });
    } catch (_) {
      // Fail silently to avoid breaking location flow when offline.
    }
  }
}
