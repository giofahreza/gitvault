import 'dart:typed_data';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:hive/hive.dart';

/// Manages secure storage of cryptographic keys
/// Uses Hive instead of FlutterSecureStorage to avoid KeyStore issues
class KeyStorage {
  late Box<String> _box;
  bool _isInitialized = false;

  static final ValueNotifier<int> githubCredentialsRevision =
      ValueNotifier<int>(0);

  static const String _boxName = 'secure_keys';
  static const String _rootKeyKey = 'gitvault_root_key';
  static const String _deviceIdKey = 'gitvault_device_id';
  static const String _duressKeyKey = 'gitvault_duress_key';
  static const String _githubTokenKey = 'gitvault_github_token';
  static const String _repoOwnerKey = 'gitvault_repo_owner';
  static const String _repoNameKey = 'gitvault_repo_name';
  static const String _biometricEnabledKey = 'gitvault_biometric_enabled';
  static const String _authLockTimeoutSecondsKey =
      'gitvault_auth_lock_timeout_seconds';
  static const String _clipboardClearSecondsKey =
      'gitvault_clipboard_clear_seconds';
  static const String _themeModeKey = 'gitvault_theme_mode';
  static const String _pinHashKey = 'gitvault_pin_hash';
  static const String _pinSaltKey = 'gitvault_pin_salt';
  static const String _pinLengthKey = 'gitvault_pin_length';
  static const String _pinFailedAttemptsKey = 'gitvault_pin_failed_attempts';
  static const String _pinThrottleUntilKey = 'gitvault_pin_throttle_until';
  static const String _autoSyncIntervalKey = 'gitvault_auto_sync_interval';
  static const String _localDeviceNameKey = 'gitvault_local_device_name';
  static const String _deviceRegistrationMethodKey =
      'gitvault_device_registration_method';
  static const String _pendingDeviceInviteIdKey =
      'gitvault_pending_device_invite_id';
  static const String _dismissedUnverifiedDeviceIdsKey =
      'gitvault_dismissed_unverified_device_ids';
  static const String _deviceRegistryKey = 'gitvault_device_registry';
  static const String _webBiometricCredentialIdKey =
      'gitvault_web_biometric_credential_id';
  static const String _webBiometricUserHandleKey =
      'gitvault_web_biometric_user_handle';
  // This state contains a Google account identifier and opaque remote record
  // IDs only. OAuth credentials remain in the platform sign-in provider and
  // are never copied into Hive, encrypted vault records, or GitHub sync.
  static const String _googleReminderSyncStateKey =
      'gitvault_google_reminder_sync_state';

  /// Initialize the storage box
  Future<void> initialize() async {
    if (_isInitialized) return;
    _box = await Hive.openBox<String>(_boxName);
    _isInitialized = true;
  }

  void _ensureInitialized() {
    if (!_isInitialized) {
      throw StateError('KeyStorage not initialized. Call initialize() first.');
    }
  }

  /// Stores the root encryption key securely
  Future<void> storeRootKey(Uint8List key) async {
    _ensureInitialized();
    final hexKey = _bytesToHex(key);
    await _box.put(_rootKeyKey, hexKey);
  }

  /// Retrieves the root encryption key
  /// Returns null if no key is stored (first launch)
  Future<Uint8List?> getRootKey() async {
    _ensureInitialized();
    final hexKey = _box.get(_rootKeyKey);
    if (hexKey == null) return null;

    return _hexToBytes(hexKey);
  }

  /// Checks if a root key exists
  Future<bool> hasRootKey() async {
    _ensureInitialized();
    final key = _box.get(_rootKeyKey);
    return key != null;
  }

  /// Deletes the root key (logout/reset)
  Future<void> deleteRootKey() async {
    _ensureInitialized();
    await _box.delete(_rootKeyKey);
  }

  /// Stores device ID
  Future<void> storeDeviceId(String deviceId) async {
    _ensureInitialized();
    await _box.put(_deviceIdKey, deviceId);
  }

  /// Retrieves device ID
  Future<String?> getDeviceId() async {
    _ensureInitialized();
    return _box.get(_deviceIdKey);
  }

  /// Stores duress (panic) key for decoy vault
  Future<void> storeDuressKey(Uint8List key) async {
    _ensureInitialized();
    final hexKey = _bytesToHex(key);
    await _box.put(_duressKeyKey, hexKey);
  }

  /// Retrieves duress key
  Future<Uint8List?> getDuressKey() async {
    _ensureInitialized();
    final hexKey = _box.get(_duressKeyKey);
    if (hexKey == null) return null;

    return _hexToBytes(hexKey);
  }

  /// Checks if duress mode is configured
  Future<bool> hasDuressKey() async {
    _ensureInitialized();
    final key = _box.get(_duressKeyKey);
    return key != null;
  }

  /// Stores GitHub credentials
  Future<void> storeGitHubCredentials({
    required String token,
    required String repoOwner,
    required String repoName,
  }) async {
    _ensureInitialized();
    await _box.put(_githubTokenKey, token);
    await _box.put(_repoOwnerKey, repoOwner);
    await _box.put(_repoNameKey, repoName);
    githubCredentialsRevision.value++;
  }

  /// Removes GitHub sync credentials without wiping the local vault key.
  Future<void> clearGitHubCredentials() async {
    _ensureInitialized();
    await _box.delete(_githubTokenKey);
    await _box.delete(_repoOwnerKey);
    await _box.delete(_repoNameKey);
    await _box.delete(_pendingDeviceInviteIdKey);
    await _box.put(_autoSyncIntervalKey, '0');
    githubCredentialsRevision.value++;
  }

  /// Retrieves GitHub token
  Future<String?> getGitHubToken() async {
    _ensureInitialized();
    return _box.get(_githubTokenKey);
  }

  /// Retrieves GitHub repo owner
  Future<String?> getRepoOwner() async {
    _ensureInitialized();
    return _box.get(_repoOwnerKey);
  }

  /// Retrieves GitHub repo name
  Future<String?> getRepoName() async {
    _ensureInitialized();
    return _box.get(_repoNameKey);
  }

  /// Checks if GitHub is configured
  Future<bool> hasGitHubCredentials() async {
    _ensureInitialized();
    final token = _box.get(_githubTokenKey);
    return token != null && token.isNotEmpty;
  }

  /// Stores biometric enabled preference
  Future<void> setBiometricEnabled(bool enabled) async {
    _ensureInitialized();
    await _box.put(_biometricEnabledKey, enabled.toString());
  }

  /// Retrieves biometric enabled preference (defaults to false)
  Future<bool> getBiometricEnabled() async {
    _ensureInitialized();
    final value = _box.get(_biometricEnabledKey);
    if (value == null) return false; // Default to disabled
    return value == 'true';
  }

  /// Stores how long the app may stay inactive before requiring unlock.
  /// A value of 0 means lock immediately when leaving the app.
  Future<void> setAuthLockTimeoutSeconds(int seconds) async {
    _ensureInitialized();
    await _box.put(_authLockTimeoutSecondsKey, seconds.toString());
  }

  /// Retrieves auth lock timeout in seconds (defaults to immediate lock).
  Future<int> getAuthLockTimeoutSeconds() async {
    _ensureInitialized();
    final value = _box.get(_authLockTimeoutSecondsKey);
    final seconds = int.tryParse(value ?? '') ?? 0;
    if (seconds < 0) return 0;
    return seconds;
  }

  /// Stores the WebAuthn credential used for browser biometric unlock.
  Future<void> storeWebBiometricCredential({
    required String credentialId,
    required String userHandle,
  }) async {
    _ensureInitialized();
    await _box.put(_webBiometricCredentialIdKey, credentialId);
    await _box.put(_webBiometricUserHandleKey, userHandle);
  }

  /// Retrieves the registered WebAuthn credential id.
  Future<String?> getWebBiometricCredentialId() async {
    _ensureInitialized();
    return _box.get(_webBiometricCredentialIdKey);
  }

  /// Retrieves the registered WebAuthn user handle.
  Future<String?> getWebBiometricUserHandle() async {
    _ensureInitialized();
    return _box.get(_webBiometricUserHandleKey);
  }

  /// Removes the stored WebAuthn credential reference.
  Future<void> clearWebBiometricCredential() async {
    _ensureInitialized();
    await _box.delete(_webBiometricCredentialIdKey);
    await _box.delete(_webBiometricUserHandleKey);
  }

  /// Stores clipboard auto-clear seconds preference
  Future<void> setClipboardClearSeconds(int seconds) async {
    _ensureInitialized();
    await _box.put(_clipboardClearSecondsKey, seconds.toString());
  }

  /// Retrieves clipboard auto-clear seconds (defaults to 30)
  Future<int> getClipboardClearSeconds() async {
    _ensureInitialized();
    final value = _box.get(_clipboardClearSecondsKey);
    if (value == null) return 30;
    return int.tryParse(value) ?? 30;
  }

  /// Stores theme mode preference
  Future<void> setThemeMode(String mode) async {
    _ensureInitialized();
    await _box.put(_themeModeKey, mode);
  }

  /// Retrieves theme mode preference (defaults to 'system')
  Future<String> getThemeMode() async {
    _ensureInitialized();
    final value = _box.get(_themeModeKey);
    return value ?? 'system';
  }

  /// Stores PIN hash, salt, and length.
  /// The hash may include version/profile metadata for migration.
  Future<void> storePinHash(
    String hash,
    String salt, {
    int? length,
  }) async {
    _ensureInitialized();
    await _box.put(_pinHashKey, hash);
    await _box.put(_pinSaltKey, salt);
    if (length != null) {
      await _box.put(_pinLengthKey, length.toString());
    }
  }

  /// Retrieves PIN hash
  Future<String?> getPinHash() async {
    _ensureInitialized();
    return _box.get(_pinHashKey);
  }

  /// Retrieves PIN salt
  Future<String?> getPinSalt() async {
    _ensureInitialized();
    return _box.get(_pinSaltKey);
  }

  /// Retrieves PIN length if available
  Future<int?> getPinLength() async {
    _ensureInitialized();
    final value = _box.get(_pinLengthKey);
    if (value == null) return null;
    return int.tryParse(value);
  }

  /// Stores PIN length for legacy PINs after successful verification
  Future<void> storePinLength(int length) async {
    _ensureInitialized();
    await _box.put(_pinLengthKey, length.toString());
  }

  /// Retrieves failed PIN attempt count
  Future<int> getPinFailedAttempts() async {
    _ensureInitialized();
    final value = _box.get(_pinFailedAttemptsKey);
    return int.tryParse(value ?? '') ?? 0;
  }

  /// Stores failed PIN attempt count
  Future<void> storePinFailedAttempts(int attempts) async {
    _ensureInitialized();
    await _box.put(_pinFailedAttemptsKey, attempts.toString());
  }

  /// Retrieves PIN throttle expiry time
  Future<DateTime?> getPinThrottleUntil() async {
    _ensureInitialized();
    final value = _box.get(_pinThrottleUntilKey);
    if (value == null) return null;
    return DateTime.tryParse(value);
  }

  /// Stores PIN throttle expiry time
  Future<void> storePinThrottleUntil(DateTime until) async {
    _ensureInitialized();
    await _box.put(_pinThrottleUntilKey, until.toIso8601String());
  }

  /// Clears failed PIN attempt and throttle state
  Future<void> clearPinThrottle() async {
    _ensureInitialized();
    await _box.delete(_pinFailedAttemptsKey);
    await _box.delete(_pinThrottleUntilKey);
  }

  /// Checks if PIN is configured
  Future<bool> hasPinSetup() async {
    _ensureInitialized();
    return _box.get(_pinHashKey) != null;
  }

  /// Removes PIN
  Future<void> removePin() async {
    _ensureInitialized();
    await _box.delete(_pinHashKey);
    await _box.delete(_pinSaltKey);
    await _box.delete(_pinLengthKey);
    await clearPinThrottle();
  }

  /// Stores auto-sync interval in minutes (0 = off)
  Future<void> setAutoSyncInterval(int minutes) async {
    _ensureInitialized();
    await _box.put(_autoSyncIntervalKey, minutes.toString());
  }

  /// Retrieves auto-sync interval in minutes (defaults to 5)
  Future<int> getAutoSyncInterval() async {
    _ensureInitialized();
    final value = _box.get(_autoSyncIntervalKey);
    if (value == null) return 5;
    return int.tryParse(value) ?? 5;
  }

  /// Stores local device name
  Future<void> storeLocalDeviceName(String name) async {
    _ensureInitialized();
    await _box.put(_localDeviceNameKey, name);
  }

  /// Retrieves local device name
  Future<String?> getLocalDeviceName() async {
    _ensureInitialized();
    return _box.get(_localDeviceNameKey);
  }

  /// Stores how this device was first added to the vault.
  Future<void> storeDeviceRegistrationMethod(String method) async {
    _ensureInitialized();
    await _box.put(_deviceRegistrationMethodKey, method);
  }

  /// Retrieves how this device was first added to the vault.
  Future<String?> getDeviceRegistrationMethod() async {
    _ensureInitialized();
    return _box.get(_deviceRegistrationMethodKey);
  }

  /// Stores the pending invite this device consumed during Link New Device.
  Future<void> storePendingDeviceInviteId(String inviteId) async {
    _ensureInitialized();
    await _box.put(_pendingDeviceInviteIdKey, inviteId);
  }

  /// Retrieves the pending invite this device consumed during Link New Device.
  Future<String?> getPendingDeviceInviteId() async {
    _ensureInitialized();
    return _box.get(_pendingDeviceInviteIdKey);
  }

  /// Clears the consumed pending invite once it is written to the registry.
  Future<void> clearPendingDeviceInviteId() async {
    _ensureInitialized();
    await _box.delete(_pendingDeviceInviteIdKey);
  }

  /// Stores locally dismissed device-warning ids.
  Future<void> storeDismissedUnverifiedDeviceIds(String json) async {
    _ensureInitialized();
    await _box.put(_dismissedUnverifiedDeviceIdsKey, json);
  }

  /// Retrieves locally dismissed device-warning ids.
  Future<String?> getDismissedUnverifiedDeviceIds() async {
    _ensureInitialized();
    return _box.get(_dismissedUnverifiedDeviceIdsKey);
  }

  /// Stores device registry JSON (cached for UI)
  Future<void> storeDeviceRegistry(String json) async {
    _ensureInitialized();
    await _box.put(_deviceRegistryKey, json);
  }

  /// Retrieves cached device registry JSON
  Future<String?> getDeviceRegistry() async {
    _ensureInitialized();
    return _box.get(_deviceRegistryKey);
  }

  /// One cache envelope binds the display data to a repository and observation.
  Future<void> storeDeviceRegistrySnapshot(String envelope) async {
    _ensureInitialized();
    await _box.put('${_deviceRegistryKey}_snapshot', envelope);
  }

  Future<String?> getDeviceRegistrySnapshot() async {
    _ensureInitialized();
    return _box.get('${_deviceRegistryKey}_snapshot');
  }

  /// Stores device-local links for optional Google reminder publishing.
  ///
  /// [state] must not contain OAuth access or refresh tokens. It is not part
  /// of the encrypted GitVault data repository and is intentionally not synced.
  Future<void> storeGoogleReminderSyncState(String state) async {
    _ensureInitialized();
    await _box.put(_googleReminderSyncStateKey, state);
  }

  /// Retrieves device-local Google reminder mapping state.
  Future<String?> getGoogleReminderSyncState() async {
    _ensureInitialized();
    return _box.get(_googleReminderSyncStateKey);
  }

  /// Removes device-local Google reminder mappings after disconnecting.
  Future<void> clearGoogleReminderSyncState() async {
    _ensureInitialized();
    await _box.delete(_googleReminderSyncStateKey);
  }

  /// Wipes all stored keys (emergency)
  Future<void> wipeAllKeys() async {
    _ensureInitialized();
    await _box.clear();
    githubCredentialsRevision.value++;
  }

  /// Converts bytes to hex string
  String _bytesToHex(Uint8List bytes) {
    return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  /// Converts hex string to bytes
  Uint8List _hexToBytes(String hex) {
    final result = Uint8List(hex.length ~/ 2);
    for (int i = 0; i < result.length; i++) {
      result[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return result;
  }
}
