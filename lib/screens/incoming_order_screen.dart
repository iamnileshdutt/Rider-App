import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/order_model.dart';
import '../services/queue_service.dart';

/// Full-screen call-style incoming order UI.
///
/// This is the in-app fallback for when CallKit/full-screen intent
/// shows the native call UI. When the app is in the foreground,
/// this screen provides a polished Accept/Decline experience.
///
/// Note: In the new queue architecture, pending orders are shown in
/// PendingOrdersScreen. This screen is kept as a fallback for
/// lock-screen/background scenarios where CallKit wakes the app.
class IncomingOrderScreen extends StatefulWidget {
  final OrderModel order;

  const IncomingOrderScreen({super.key, required this.order});

  @override
  State<IncomingOrderScreen> createState() => _IncomingOrderScreenState();
}

class _IncomingOrderScreenState extends State<IncomingOrderScreen>
    with SingleTickerProviderStateMixin {
  late AnimationController _pulseController;
  late Animation<double> _pulseAnimation;
  Timer? _timeoutTimer;

  @override
  void initState() {
    super.initState();

    // Pulsing animation for the accept button
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    )..repeat(reverse: true);

    _pulseAnimation = Tween<double>(begin: 1.0, end: 1.15).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );

    // Auto-dismiss when order expires
    _timeoutTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (widget.order.isExpired) {
        timer.cancel();
        _onTimeout();
      }
      setState(() {}); // Rebuild to update timer display
    });
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _timeoutTimer?.cancel();
    super.dispose();
  }

  void _onAccept() {
    HapticFeedback.mediumImpact();
    context.read<QueueService>().acceptOrder(widget.order);
    Navigator.of(context).pop();
  }

  void _onDecline() {
    HapticFeedback.mediumImpact();
    context.read<QueueService>().declineOrder(widget.order.id);
    Navigator.of(context).pop();

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Order declined'),
        duration: Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _onTimeout() {
    if (!mounted) return;
    Navigator.of(context).pop();

    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Order timed out'),
        duration: Duration(seconds: 3),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final remainingSeconds = order.remainingSeconds;

    return Scaffold(
      backgroundColor: const Color(0xFF1A237E),
      body: SafeArea(
        child: Column(
          children: [
            const SizedBox(height: 40),

            // Timer with circular progress
            _buildTimerSection(remainingSeconds),
            const SizedBox(height: 30),

            // Order type badge
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(26),
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                order.orderType.toUpperCase(),
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.5,
                ),
              ),
            ),
            const SizedBox(height: 24),

            // Restaurant icon
            Container(
              width: 80,
              height: 80,
              decoration: BoxDecoration(
                color: Colors.white.withAlpha(26),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Icon(
                Icons.restaurant,
                color: Colors.white,
                size: 40,
              ),
            ),
            const SizedBox(height: 20),

            // Restaurant name
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 24),
              child: Text(
                order.restaurantName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 28,
                  fontWeight: FontWeight.bold,
                ),
                textAlign: TextAlign.center,
              ),
            ),
            const SizedBox(height: 8),

            // Subtitle (distance, items)
            Text(
              order.subtitle,
              style: const TextStyle(
                color: Colors.white60,
                fontSize: 16,
              ),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),

            // Order ID
            Text(
              'Order #${order.id.split('-').last}',
              style: const TextStyle(
                color: Colors.white38,
                fontSize: 14,
              ),
            ),

            const Spacer(),

            // Total amount
            Text(
              '\u20B9${order.totalAmount.toStringAsFixed(0)}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 42,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 8),
            const Text(
              'Estimated Earnings',
              style: TextStyle(
                color: Colors.white60,
                fontSize: 14,
              ),
            ),

            const Spacer(),

            // Accept and Decline buttons
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 20),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  // Decline button
                  _buildActionButton(
                    icon: Icons.close,
                    label: 'Decline',
                    color: Colors.red,
                    onTap: _onDecline,
                  ),

                  // Accept button (with pulse animation)
                  AnimatedBuilder(
                    animation: _pulseAnimation,
                    builder: (context, child) {
                      return Transform.scale(
                        scale: _pulseAnimation.value,
                        child: child,
                      );
                    },
                    child: _buildActionButton(
                      icon: Icons.check,
                      label: 'Accept',
                      color: const Color(0xFF4CAF50),
                      onTap: _onAccept,
                      isLarge: true,
                    ),
                  ),
                ],
              ),
            ),

            const SizedBox(height: 40),
          ],
        ),
      ),
    );
  }

  Widget _buildTimerSection(int remainingSeconds) {
    final progress = remainingSeconds / widget.order.timeoutDuration.inSeconds;
    final isUrgent = remainingSeconds <= 10;

    return SizedBox(
      width: 80,
      height: 80,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CircularProgressIndicator(
            value: progress,
            strokeWidth: 4,
            backgroundColor: Colors.white.withAlpha(50),
            valueColor: AlwaysStoppedAnimation<Color>(
              isUrgent ? Colors.red : Colors.white,
            ),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${remainingSeconds}s',
                style: TextStyle(
                  color: isUrgent ? Colors.red : Colors.white,
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
    bool isLarge = false,
  }) {
    final double size = isLarge ? 72.0 : 60.0;
    final double iconSize = isLarge ? 36.0 : 28.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: onTap,
          child: Container(
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: [
                BoxShadow(
                  color: color.withAlpha(102),
                  blurRadius: 16,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Icon(
              icon,
              color: Colors.white,
              size: iconSize,
            ),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white70,
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }
}
