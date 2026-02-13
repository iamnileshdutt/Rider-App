import 'order_model.dart';

/// Base class for all queue states
sealed class QueueState {
  const QueueState();
}

/// No active or pending orders
final class QueueIdle extends QueueState {
  const QueueIdle();
}

/// Rider has one or more pending orders
final class QueueHasPending extends QueueState {
  final List<OrderModel> pendingOrders;

  const QueueHasPending(this.pendingOrders);
}

/// Rider accepted an order
final class QueueOrderAccepted extends QueueState {
  final OrderModel activeOrder;
  final List<OrderModel> pendingOrders;

  const QueueOrderAccepted(this.activeOrder, {this.pendingOrders = const []});
}

/// Rider is delivering the active order
final class QueueDelivering extends QueueState {
  final OrderModel activeOrder;
  final List<OrderModel> pendingOrders;

  const QueueDelivering(this.activeOrder, {this.pendingOrders = const []});
}
