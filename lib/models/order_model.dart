class OrderItem {
  final String name;
  final int quantity;
  final double price;

  const OrderItem({
    required this.name,
    required this.quantity,
    required this.price,
  });

  double get total => quantity * price;

  Map<String, dynamic> toMap() => {
    'name': name,
    'quantity': quantity,
    'price': price,
  };

  factory OrderItem.fromMap(Map<String, dynamic> map) {
    return OrderItem(
      name: map['name'] as String,
      quantity: map['quantity'] as int,
      price: (map['price'] as num).toDouble(),
    );
  }
}

class OrderModel {
  final String id;
  final String orderType;
  final String restaurantName;
  final String customerName;
  final String subtitle;
  final String status;
  final List<OrderItem> items;
  final double totalAmount;
  final DateTime createdAt;

  /// Wall-clock time the order was received by this device.
  final DateTime receivedAt;

  /// How long the rider has to accept before auto-expiration.
  final Duration timeoutDuration;

  const OrderModel({
    required this.id,
    required this.orderType,
    required this.restaurantName,
    required this.customerName,
    required this.subtitle,
    required this.status,
    required this.items,
    required this.totalAmount,
    required this.createdAt,
    required this.receivedAt,
    this.timeoutDuration = const Duration(seconds: 45),
  });

  /// Absolute time when this order expires.
  DateTime get expiresAt => receivedAt.add(timeoutDuration);

  /// Seconds remaining before expiration. Survives backgrounding
  /// because it's computed from wall-clock timestamps.
  int get remainingSeconds {
    final diff = expiresAt.difference(DateTime.now()).inSeconds;
    return diff.clamp(0, timeoutDuration.inSeconds);
  }

  /// Whether the acceptance window has closed.
  bool get isExpired => DateTime.now().isAfter(expiresAt);

  OrderModel copyWith({
    String? id,
    String? orderType,
    String? restaurantName,
    String? customerName,
    String? subtitle,
    String? status,
    List<OrderItem>? items,
    double? totalAmount,
    DateTime? createdAt,
    DateTime? receivedAt,
    Duration? timeoutDuration,
  }) {
    return OrderModel(
      id: id ?? this.id,
      orderType: orderType ?? this.orderType,
      restaurantName: restaurantName ?? this.restaurantName,
      customerName: customerName ?? this.customerName,
      subtitle: subtitle ?? this.subtitle,
      status: status ?? this.status,
      items: items ?? this.items,
      totalAmount: totalAmount ?? this.totalAmount,
      createdAt: createdAt ?? this.createdAt,
      receivedAt: receivedAt ?? this.receivedAt,
      timeoutDuration: timeoutDuration ?? this.timeoutDuration,
    );
  }

  Map<String, dynamic> toMap() => {
    'id': id,
    'orderType': orderType,
    'restaurantName': restaurantName,
    'customerName': customerName,
    'subtitle': subtitle,
    'status': status,
    'items': items.map((e) => e.toMap()).toList(),
    'totalAmount': totalAmount,
    'createdAt': createdAt.toIso8601String(),
    'receivedAt': receivedAt.toIso8601String(),
    'timeoutSeconds': timeoutDuration.inSeconds,
  };

  factory OrderModel.fromMap(Map<String, dynamic> map) {
    return OrderModel(
      id: map['id'] as String,
      orderType: map['orderType'] as String,
      restaurantName: map['restaurantName'] as String,
      customerName: map['customerName'] as String,
      subtitle: (map['subtitle'] as String?) ?? '',
      status: map['status'] as String,
      items: (map['items'] as List)
          .map((e) => OrderItem.fromMap(e as Map<String, dynamic>))
          .toList(),
      totalAmount: (map['totalAmount'] as num).toDouble(),
      createdAt: DateTime.parse(map['createdAt'] as String),
      receivedAt: map['receivedAt'] != null
          ? DateTime.parse(map['receivedAt'] as String)
          : DateTime.now(),
      timeoutDuration: Duration(
        seconds: (map['timeoutSeconds'] as int?) ?? 45,
      ),
    );
  }

}
