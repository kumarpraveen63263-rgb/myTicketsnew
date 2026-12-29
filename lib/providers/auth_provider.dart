import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:firebase_auth/firebase_auth.dart';
import '../data/models/user_model.dart';
import '../core/constants/app_constants.dart';
import '../core/utils/validator_utils.dart';
import '../data/repositories/auth_repository.dart';
import '../data/services/local_storage_service.dart';

final localStorageServiceProvider = Provider<LocalStorageService>(
  (ref) => LocalStorageService(),
);

final authRepositoryProvider = Provider<AuthRepository>(
  (ref) => AuthRepository(),
);

/// Provides a stream of Firebase auth state changes.
/// Use this to reactively update UI when the user logs in or out.
final firebaseAuthStreamProvider = StreamProvider<User?>((ref) {
  return ref.watch(authRepositoryProvider).authStateChanges;
});

class AuthState {
  final UserModel? user;
  final bool isLoading;
  final String? error;

  const AuthState({this.user, this.isLoading = false, this.error});

  bool get isLoggedIn => user != null;

  AuthState copyWith({UserModel? user, bool? isLoading, String? error}) {
    return AuthState(
      user: user ?? this.user,
      isLoading: isLoading ?? this.isLoading,
      error: error,
    );
  }
}

class AuthNotifier extends StateNotifier<AuthState> {
  final AuthRepository _repository;
  final LocalStorageService _storage;

  AuthNotifier(this._repository, this._storage) : super(const AuthState()) {
    _restoreSession();
  }

  void _restoreSession() async {
    if (AppConstants.demoMode) {
      final phone = _storage.userPhone;
      if (_storage.isLoggedIn && ValidatorUtils.validatePhone(phone) == null) {
        state = AuthState(
          user: UserModel(
            id: 'demo_$phone',
            phone: phone!,
            name: _storage.userName ?? 'Demo User',
          ),
        );
      }
      return;
    }
    final firebaseUser = _repository.currentUser;
    if (firebaseUser == null) return;
    state = const AuthState(isLoading: true);
    try {
      final profile = await _repository.getUserProfile().timeout(
        const Duration(seconds: 10),
      );
      if (mounted && _repository.currentUser?.uid == firebaseUser.uid) {
        state = AuthState(user: profile);
      }
    } catch (_) {
      if (mounted) {
        state = const AuthState(
          error: 'Could not restore session. Sign in again.',
        );
      }
    }
  }

  Future<void> _signedIn(UserModel user) async {
    if (AppConstants.demoMode) {
      await _storage.saveSession(phone: user.phone, name: user.name);
    }
    if (mounted) state = AuthState(user: user);
  }

  /// Sends an OTP to the given phone number via Firebase.
  Future<bool> sendOtp(String phone) async {
    if (state.isLoading) return false;
    state = state.copyWith(isLoading: true, error: null);
    try {
      await _repository.sendOtp(phone);
      final automatic = _repository.takeAutomaticUser();
      if (automatic != null) {
        await _signedIn(automatic);
      } else if (mounted) {
        state = state.copyWith(isLoading: false);
      }
      return true;
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString().replaceAll('Exception: ', ''),
      );
      return false;
    }
  }

  /// Verifies the OTP and signs in the user.
  Future<bool> verifyOtp(String phone, String otp) async {
    if (state.isLoading) return false;
    state = state.copyWith(isLoading: true, error: null);
    try {
      final user = await _repository.verifyOtp(phone, otp);
      await _signedIn(user);
      return true;
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString().replaceAll('Exception: ', ''),
      );
      return false;
    }
  }

  /// Signs in with Google and creates/fetches user profile.
  Future<bool> signInWithGoogle() async {
    if (state.isLoading) return false;
    state = state.copyWith(isLoading: true, error: null);
    try {
      final user = await _repository.signInWithGoogle();
      await _signedIn(user);
      return true;
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        error: e.toString().replaceAll('Exception: ', ''),
      );
      return false;
    }
  }

  /// Signs out from Firebase and clears local session.
  Future<void> logout() async {
    await _repository.logout();
    if (AppConstants.demoMode) await _storage.clearSession();
    state = const AuthState();
  }

  /// Updates the user's profile both in memory and Firestore.
  void updateProfile({String? name, String? email}) async {
    if (state.user == null) {
      return;
    }

    state = state.copyWith(
      user: state.user!.copyWith(name: name, email: email),
    );

    if (AppConstants.demoMode) {
      await _storage.saveSession(
        phone: state.user!.phone,
        name: state.user!.name,
      );
      return;
    }
    try {
      await _repository.updateUserProfile(name: name, email: email);
    } catch (_) {
      // Silently fail — local state is already updated
    }
  }
}

final authProvider = StateNotifierProvider<AuthNotifier, AuthState>((ref) {
  return AuthNotifier(
    ref.watch(authRepositoryProvider),
    ref.watch(localStorageServiceProvider),
  );
});
