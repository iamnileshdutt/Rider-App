import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'app_shell.dart';
import 'providers/location_provider.dart';
import 'screens/login_screen.dart';
import 'screens/pending_approval_screen.dart';
import 'services/auth_service.dart';
import 'services/queue_service.dart';

class QmanjaRiderApp extends StatelessWidget {
  const QmanjaRiderApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: AuthService.instance),
        ChangeNotifierProvider.value(value: QueueService.instance),
        ChangeNotifierProvider(create: (_) => LocationProvider()),
      ],
      child: MaterialApp(
        title: 'Qmanja Rider',
        debugShowCheckedModeBanner: false,
        theme: _buildTheme(),
        home: const _AuthGate(),
      ),
    );
  }

  ThemeData _buildTheme() {
    const Color primaryColor = Color(0xFF1A237E); // Deep Indigo
    const Color secondaryColor = Color(0xFF4CAF50); // Green

    return ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: primaryColor,
        primary: primaryColor,
        secondary: secondaryColor,
        brightness: Brightness.light,
      ),
      appBarTheme: const AppBarTheme(
        centerTitle: true,
        elevation: 0,
        backgroundColor: primaryColor,
        foregroundColor: Colors.white,
      ),
      cardTheme: CardThemeData(
        elevation: 2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(double.infinity, 48),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      floatingActionButtonTheme: const FloatingActionButtonThemeData(
        elevation: 4,
        backgroundColor: secondaryColor,
        foregroundColor: Colors.white,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }
}

/// Auth gate that reactively switches between Login, Pending Approval, and App.
///
/// Flow:
/// 1. Not signed in → [LoginScreen]
/// 2. Signed in but `isApproved == false` → [PendingApprovalScreen]
/// 3. Signed in and `isApproved == true` → [AppShell]
///
/// Uses a Firestore real-time stream on `riders/{uid}` so the transition
/// from Pending → App happens automatically when the admin approves.
class _AuthGate extends StatelessWidget {
  const _AuthGate();

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: AuthService().authStateChanges,
      builder: (context, authSnapshot) {
        // Still checking auth state
        if (authSnapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final user = authSnapshot.data;

        // Not logged in -> show login screen
        if (user == null) {
          return const LoginScreen();
        }

        // Logged in -> check approval status via Firestore stream
        return StreamBuilder<DocumentSnapshot>(
          stream: FirebaseFirestore.instance
              .collection('riders')
              .doc(user.uid)
              .snapshots(),
          builder: (context, riderSnapshot) {
            // While loading rider data, show a loading screen
            if (riderSnapshot.connectionState == ConnectionState.waiting) {
              return const Scaffold(
                body: Center(child: CircularProgressIndicator()),
              );
            }

            final data = riderSnapshot.data?.data() as Map<String, dynamic>?;
            final isApproved = data?['isApproved'] as bool? ?? false;

            if (!isApproved) {
              // Signed in but not yet approved
              return const PendingApprovalScreen();
            }

            // Approved! Run post-auth setup if not already done
            // (fire-and-forget — the AppShell shows immediately)
            Future.microtask(() => AuthService().onApprovalGranted());

            return const AppShell();
          },
        );
      },
    );
  }
}
