import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'fcm_service.dart';
import 'storage_service.dart';

/// Manages Firebase Email/Password authentication with a manual admin approval system.
///
/// This service handles:
/// 1. User Authentication (Sign up/Sign in/Sign out via Firebase Auth).
/// 2. Approval Verification (Checking Firestore for the 'isApproved' flag).
/// 3. Post-Auth Setup (Updating status, syncing FCM tokens, and local storage).
/// 4. State Management (Notifying the UI of loading states and errors).
class AuthService extends ChangeNotifier {
  // Singleton pattern to ensure only one instance of AuthService exists in the app.
  AuthService._internal();
  static final AuthService instance = AuthService._internal();
  factory AuthService() => instance;

  // Firebase service instances.
  final FirebaseAuth _auth = FirebaseAuth.instance;
  final FirebaseFirestore _db = FirebaseFirestore.instance;

  /// CRITICAL: Session-level guard flag.
  ///
  /// Purpose: Prevents an infinite loop where:
  /// Firestore Write -> Stream Trigger -> Widget Rebuild -> onApprovalGranted() -> Firestore Write.
  ///
  /// By setting this to true once, we ensure the heavy 'online' status update
  /// and FCM sync only happen once per session.
  bool _isPostAuthSetupComplete = false;

  /// Current Firebase user (null if signed out).
  User? get currentUser => _auth.currentUser;

  /// Returns true if there is a currently authenticated Firebase user.
  bool get isLoggedIn => _auth.currentUser != null;

  /// The unique identifier for the authenticated rider.
  String? get riderId => _auth.currentUser?.uid;

  /// A reactive stream that emits the User object whenever sign-in state changes.
  /// The UI (AuthGate) listens to this to decide whether to show Login or App content.
  Stream<User?> get authStateChanges => _auth.authStateChanges();

  // Internal state for UI feedback.
  bool _isLoading = false;
  bool get isLoading => _isLoading;

  String? _errorMessage;
  String? get errorMessage => _errorMessage;

  /// Attempts to sign in a user with email and password.
  ///
  /// If successful, it checks the approval status. If already approved,
  /// it triggers the post-auth setup immediately.
  Future<bool> signIn(String email, String password) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final credential = await _auth.signInWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );

      if (credential.user == null) {
        _errorMessage = 'Login failed. Please try again.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      // Perform a one-time check of approval status during login.
      final isApproved = await _checkApproval(credential.user!.uid);
      if (isApproved) {
        await _onAuthenticated(credential.user!);
      }

      _isLoading = false;
      notifyListeners();
      return true;
    } on FirebaseAuthException catch (e) {
      _errorMessage = _mapAuthError(e.code);
      _isLoading = false;
      notifyListeners();
      return false;
    } catch (e) {
      _errorMessage = 'An unexpected error occurred. Please try again.';
      debugPrint('[AuthService] Sign in error: $e');
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  /// Registers a new user account.
  ///
  /// This creates the Firebase Auth record and then initializes the
  /// Firestore 'rider' document with 'isApproved' set to false.
  Future<bool> signUp(String email, String password) async {
    _isLoading = true;
    _errorMessage = null;
    notifyListeners();

    try {
      final credential = await _auth.createUserWithEmailAndPassword(
        email: email.trim(),
        password: password,
      );

      if (credential.user == null) {
        _errorMessage = 'Sign up failed. Please try again.';
        _isLoading = false;
        notifyListeners();
        return false;
      }

      // Initialize the profile in Firestore.
      await _createRiderDocument(credential.user!);

      _isLoading = false;
      notifyListeners();
      return true;
    } on FirebaseAuthException catch (e) {
      _errorMessage = _mapAuthError(e.code);
      _isLoading = false;
      notifyListeners();
      return false;
    } catch (e) {
      _errorMessage = 'An unexpected error occurred. Please try again.';
      debugPrint('[AuthService] Sign up error: $e');
      _isLoading = false;
      notifyListeners();
      return false;
    }
  }

  /// Signs the user out and clears the session state.
  Future<void> signOut() async {
    try {
      // IMPORTANT: Reset the guard flag so the next user (or same user logging back in)
      // can trigger the post-auth setup again.
      _isPostAuthSetupComplete = false;
      await _auth.signOut();
      debugPrint('[AuthService] Signed out');
    } catch (e) {
      debugPrint('[AuthService] Sign out error: $e');
    }
    notifyListeners();
  }

  // ============================================================
  // Approval System Logic
  // ============================================================

  /// Returns whether the current logged-in user is marked as approved in Firestore.
  Future<bool> checkCurrentUserApproval() async {
    final user = _auth.currentUser;
    if (user == null) return false;
    return _checkApproval(user.uid);
  }

  /// Triggered by the UI (e.g., PendingApprovalScreen) when it detects a status change.
  ///
  /// The 'Infinite Loop' fix is applied here: if the setup has already been
  /// performed for this session, the method returns immediately without writing to Firestore.
  Future<void> onApprovalGranted() async {
    final user = _auth.currentUser;

    // Safety check: Don't run if no user is present or if we've already done this.
    if (user == null || _isPostAuthSetupComplete) return;

    await _onAuthenticated(user);
    notifyListeners();
  }

  /// Fetches the rider document from Firestore to verify the 'isApproved' field.
  Future<bool> _checkApproval(String uid) async {
    try {
      final doc = await _db.collection('riders').doc(uid).get();

      // Fallback: If Auth exists but Firestore doc doesn't, create it as pending.
      if (!doc.exists) {
        debugPrint('[AuthService] Rider doc not found for $uid, creating...');
        await _db.collection('riders').doc(uid).set({
          'email': _auth.currentUser?.email ?? '',
          'isApproved': false,
          'isActive': false,
          'status': 'pending_approval',
          'businessIds': <String>[],
          'createdAt': Timestamp.now(),
        });
        return false;
      }

      final data = doc.data();
      final isApproved = data?['isApproved'] as bool? ?? false;
      debugPrint('[AuthService] Rider $uid isApproved: $isApproved');
      return isApproved;
    } catch (e) {
      debugPrint('[AuthService] Approval check failed: $e');
      return false;
    }
  }

  /// Creates the initial rider profile in Firestore.
  ///
  /// All new accounts start with 'isApproved: false' and 'status: pending_approval'.
  Future<void> _createRiderDocument(User user) async {
    try {
      await _db.collection('riders').doc(user.uid).set({
        'email': user.email ?? '',
        'name': '',
        'phone': '',
        'vehicleType': '',
        'isApproved': false,
        'isActive': false,
        'status': 'pending_approval',
        'rating': 0.0,
        'totalDeliveries': 0,
        'businessIds': <String>[],
        'currentOrderId': null,
        'createdAt': Timestamp.now(),
        'lastSeenAt': Timestamp.now(),
      });
      debugPrint('[AuthService] Rider document created for: ${user.uid}');
    } catch (e) {
      debugPrint('[AuthService] Failed to create rider document: $e');
    }
  }

  // ============================================================
  // Post-Authentication & Session Setup
  // ============================================================

  /// Runs the necessary side-effects once a user is authenticated AND approved.
  ///
  /// 1. Marks the session setup as complete (to prevent loops).
  /// 2. Sets the rider ID in local storage.
  /// 3. Updates Firestore status to 'online'.
  /// 4. Syncs the FCM Push Notification token.
  Future<void> _onAuthenticated(User user) async {
    // Set flag immediately to block concurrent/recursive execution.
    _isPostAuthSetupComplete = true;

    debugPrint('[AuthService] Running one-time session setup for: ${user.uid}');

    final storage = await StorageService.getInstance();
    await storage.setRiderId(user.uid);

    try {
      // Set 'online' status. Note: This write is what triggers the Firestore stream.
      await _db.collection('riders').doc(user.uid).set({
        'status': 'online',
        'lastSeenAt': Timestamp.now(),
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('[AuthService] Failed to update rider status: $e');
      // If the write fails, we reset the flag so the system can try again later.
      _isPostAuthSetupComplete = false;
    }

    try {
      // Sync the messaging token so the backend can send notifications to this device.
      await FcmService.syncCurrentToken();
      debugPrint('[AuthService] FCM token synced for rider: ${user.uid}');
    } catch (e) {
      debugPrint('[AuthService] FCM token sync failed: $e');
    }
  }

  /// Toggles the rider's online/offline status in Firestore.
  Future<void> setActiveStatus(bool isActive) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null) return;

    try {
      await _db.collection('riders').doc(uid).set({
        'isActive': isActive,
        'lastSeenAt': Timestamp.now(),
      }, SetOptions(merge: true));
      debugPrint('[AuthService] isActive set to $isActive');
    } catch (e) {
      debugPrint('[AuthService] Failed to set active status: $e');
    }
  }

  /// Clears the error message from the state.
  void clearError() {
    _errorMessage = null;
    notifyListeners();
  }

  /// Converts technical Firebase Auth codes into human-readable strings.
  String _mapAuthError(String code) {
    switch (code) {
      case 'user-not-found':
        return 'No account found with this email.';
      case 'wrong-password':
        return 'Incorrect password. Please try again.';
      case 'invalid-email':
        return 'Please enter a valid email address.';
      case 'user-disabled':
        return 'This account has been disabled.';
      case 'too-many-requests':
        return 'Too many attempts. Please try again later.';
      case 'email-already-in-use':
        return 'An account already exists with this email.';
      case 'weak-password':
        return 'Password is too weak. Use at least 6 characters.';
      case 'invalid-credential':
        return 'Invalid email or password.';
      case 'network-request-failed':
        return 'Network error. Please check your connection.';
      default:
        return 'Authentication failed. Please try again.';
    }
  }
}
