class LocationUpdate {
  final double latitude;
  final double longitude;
  final DateTime timestamp;
  final String riderId;

  const LocationUpdate({
    required this.latitude,
    required this.longitude,
    required this.timestamp,
    required this.riderId,
  });

  Map<String, dynamic> toMap() {
    return {
      'latitude': latitude,
      'longitude': longitude,
      'timestamp': timestamp.toIso8601String(),
      'riderId': riderId,
    };
  }

  factory LocationUpdate.fromMap(Map<String, dynamic> map) {
    return LocationUpdate(
      latitude: (map['latitude'] as num).toDouble(),
      longitude: (map['longitude'] as num).toDouble(),
      timestamp: DateTime.parse(map['timestamp'] as String),
      riderId: map['riderId'] as String,
    );
  }

  @override
  String toString() {
    return 'LocationUpdate(lat: $latitude, lng: $longitude, time: $timestamp)';
  }
}
