import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'services/queue_service.dart';
import 'models/queue_state.dart';

import 'screens/home_screen.dart';
import 'screens/pending_orders_screen.dart';
import 'screens/order_details_screen.dart';
import 'screens/delivery_screen.dart';

class AppShell extends StatelessWidget {
  const AppShell({super.key});

  @override
  Widget build(BuildContext context) {
    return Consumer<QueueService>(
      builder: (context, queue, _) {
        final state = queue.state;

        return switch (state) {
          QueueIdle() => const HomeScreen(),

          QueueHasPending(:final pendingOrders) => PendingOrdersScreen(
            orders: pendingOrders,
          ),

          QueueOrderAccepted(:final activeOrder, :final pendingOrders) =>
            OrderDetailsScreen(
              order: activeOrder,
              pendingOrders: pendingOrders,
            ),

          QueueDelivering(:final activeOrder, :final pendingOrders) =>
            DeliveryScreen(order: activeOrder, pendingOrders: pendingOrders),
        };
      },
    );
  }
}
