import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../crypto/crypto_manager.dart';
import '../crypto/key_storage.dart';
import '../services/github_service.dart';
import '../auth/biometric_auth.dart';
import '../auth/duress_manager.dart';
import '../auth/pin_auth.dart';
import '../crypto/blind_handshake.dart';
import '../services/autofill_service.dart';
import '../services/ime_service.dart';
import '../session/vault_session_controller.dart';
import '../theme/theme_provider.dart';
import '../services/note_reminder_service.dart';
import '../services/google_reminder_sync_service.dart';
import '../../data/repositories/vault_repository.dart';
import '../notes/knowledge_index.dart';
import '../../data/repositories/notes_repository.dart';
import '../../data/repositories/ssh_repository.dart';
import '../../data/models/vault_entry.dart';
import '../../data/models/note.dart';
import '../../data/models/ssh_credential.dart';
import '../../main.dart' show navigatorKey;

export '../theme/theme_provider.dart';

typedef GitHubServiceFactory = GitHubService Function({
  required String accessToken,
  required String repoOwner,
  required String repoName,
});

final gitHubServiceFactoryProvider = Provider<GitHubServiceFactory>(
  (ref) => ({
    required accessToken,
    required repoOwner,
    required repoName,
  }) =>
      GitHubService(
        accessToken: accessToken,
        repoOwner: repoOwner,
        repoName: repoName,
      ),
);

/// Provider for CryptoManager singleton
final cryptoManagerProvider = Provider<CryptoManager>((ref) {
  return CryptoManager();
});

/// Provider for KeyStorage singleton
final keyStorageProvider = Provider<KeyStorage>((ref) {
  return KeyStorage();
});

/// Provider for BiometricAuth singleton
final biometricAuthProvider = Provider<BiometricAuth>((ref) {
  return BiometricAuth(keyStorage: ref.watch(keyStorageProvider));
});

/// Incrementing signal used to request an app lock from any authenticated UI.
final appLockSignalProvider = StateProvider<int>((ref) => 0);

/// Single source of truth for whether sensitive vault data may be accessed.
final vaultSessionProvider =
    StateNotifierProvider<VaultSessionController, VaultSessionState>((ref) {
  return VaultSessionController();
});

/// Incrementing signal used to refresh UI that reflects GitHub credentials.
final githubCredentialsSignalProvider = StateProvider<int>((ref) => 0);

/// Storage-backed signal emitted whenever GitHub credentials change.
final githubCredentialsRevisionProvider =
    ChangeNotifierProvider<ValueNotifier<int>>((ref) {
  final revision =
      ValueNotifier<int>(KeyStorage.githubCredentialsRevision.value);

  void forwardRevision() {
    revision.value = KeyStorage.githubCredentialsRevision.value;
  }

  KeyStorage.githubCredentialsRevision.addListener(forwardRevision);
  ref.onDispose(
    () => KeyStorage.githubCredentialsRevision.removeListener(forwardRevision),
  );
  return revision;
});

/// Provider for checking if GitHub Sync credentials are configured.
final githubCredentialsConfiguredProvider = FutureProvider<bool>((ref) async {
  ref.watch(githubCredentialsSignalProvider);
  ref.watch(githubCredentialsRevisionProvider).value;
  final keyStorage = ref.watch(keyStorageProvider);
  await keyStorage.initialize();
  return keyStorage.hasGitHubCredentials();
});

/// Provider for DuressManager
final duressManagerProvider = Provider<DuressManager>((ref) {
  return DuressManager(
    keyStorage: ref.watch(keyStorageProvider),
    cryptoManager: ref.watch(cryptoManagerProvider),
  );
});

/// Provider for BlindHandshake
final blindHandshakeProvider = Provider<BlindHandshake>((ref) {
  return BlindHandshake(
    cryptoManager: ref.watch(cryptoManagerProvider),
  );
});

/// Provider for VaultRepository
final vaultRepositoryProvider = Provider<VaultRepository>((ref) {
  return VaultRepository(
    cryptoManager: ref.watch(cryptoManagerProvider),
    keyStorage: ref.watch(keyStorageProvider),
  );
});

/// Provider for AutofillService
final autofillServiceProvider = Provider<AutofillService>((ref) {
  return AutofillService(
    vaultRepository: ref.watch(vaultRepositoryProvider),
    navigatorKey: navigatorKey,
  );
});

/// Provider for checking if vault is set up
final isVaultSetupProvider = FutureProvider<bool>((ref) async {
  final keyStorage = ref.watch(keyStorageProvider);
  await keyStorage.initialize();
  return await keyStorage.hasRootKey();
});

/// Provider for checking if biometrics are available
final biometricsAvailableProvider = FutureProvider<bool>((ref) async {
  final biometricAuth = ref.watch(biometricAuthProvider);
  return await biometricAuth.isSupported();
});

/// Provider for vault entries list (auto-refreshes when invalidated)
final vaultEntriesProvider = FutureProvider<List<VaultEntry>>((ref) async {
  final repo = ref.watch(vaultRepositoryProvider);
  try {
    await repo.initialize();
    return await repo.getAllEntries();
  } catch (e) {
    return [];
  }
});

/// Provider for NotesRepository
final notesRepositoryProvider = Provider<NotesRepository>((ref) {
  return NotesRepository(
    cryptoManager: ref.watch(cryptoManagerProvider),
    keyStorage: ref.watch(keyStorageProvider),
  );
});

/// Provider for notes list (auto-refreshes when invalidated)
final notesProvider = FutureProvider.autoDispose<List<Note>>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  return repo.getAllNotes();
});

/// Provider for archived notes list
final archivedNotesProvider =
    FutureProvider.autoDispose<List<Note>>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  return repo.getArchivedNotes();
});

/// Notes retained in Trash during their seven-day recovery window.
final trashedNotesProvider =
    FutureProvider.autoDispose<List<Note>>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  return repo.getTrashNotes();
});

/// Active and archived notes that have a reminder; Trash is excluded.
final noteRemindersProvider =
    FutureProvider.autoDispose<List<Note>>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  final notes = await repo.getAllStoredNotes();
  final reminders = notes
      .where((note) =>
          !note.isTemplate && note.trashedAt == null && note.reminderAt != null)
      .toList();
  reminders.sort((a, b) => NoteReminderService.instance
      .nextOccurrence(a.reminderAt!, a.reminderRecurrence)
      .compareTo(
        NoteReminderService.instance
            .nextOccurrence(b.reminderAt!, b.reminderRecurrence),
      ));
  return reminders;
});

/// Optional, device-local Google Tasks and Calendar publisher for reminders.
/// OAuth credentials stay inside the platform sign-in implementation; only
/// opaque remote record links are held in KeyStorage.
final googleReminderSyncServiceProvider =
    Provider<GoogleReminderSyncService>((ref) {
  return GoogleReminderSyncService(
    auth: GoogleSignInReminderAuth(),
    stateStore: KeyStorageGoogleReminderSyncStateStore(
      ref.watch(keyStorageProvider),
    ),
  );
});

/// Refreshable token-free state for the optional Google reminder controls.
final googleReminderConnectionProvider =
    FutureProvider.autoDispose<GoogleReminderConnectionState>((ref) async {
  return ref.watch(googleReminderSyncServiceProvider).connectionState();
});

/// Encrypted note templates, synchronized as hidden note records.
final noteTemplatesProvider =
    FutureProvider.autoDispose<List<Note>>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  return repo.getTemplates();
});

final noteLabelsProvider =
    FutureProvider.autoDispose<List<String>>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  return repo.getLabels();
});

/// Derived knowledge graph. It lives only in memory and is rebuilt from
/// decrypted notes after provider invalidation.
final knowledgeIndexProvider =
    FutureProvider.autoDispose<KnowledgeIndex>((ref) async {
  final repo = ref.watch(notesRepositoryProvider);
  await repo.initialize();
  final notes = await repo.getAllStoredNotes();
  return KnowledgeIndex.build(
    notes.where((note) => note.trashedAt == null).toList(),
  );
});

/// Provider for SshRepository
final sshRepositoryProvider = Provider<SshRepository>((ref) {
  return SshRepository(
    cryptoManager: ref.watch(cryptoManagerProvider),
    keyStorage: ref.watch(keyStorageProvider),
  );
});

/// Provider for SSH credentials list (auto-refreshes when invalidated)
final sshCredentialsProvider = FutureProvider<List<SshCredential>>((ref) async {
  final repo = ref.watch(sshRepositoryProvider);
  try {
    await repo.initialize();
    return await repo.getAllCredentials();
  } catch (e) {
    return [];
  }
});

/// Provider for PinAuth
final pinAuthProvider = Provider<PinAuth>((ref) {
  return PinAuth(keyStorage: ref.watch(keyStorageProvider));
});

/// Provider for checking if PIN is set up
final pinEnabledProvider = FutureProvider<bool>((ref) async {
  final pinAuth = ref.watch(pinAuthProvider);
  return await pinAuth.isPinSetup();
});

/// Provider for biometric enabled state (persisted via secure storage)
/// Initialized from storage at app startup via loadPersistedSettings()
final biometricEnabledProvider = StateProvider<bool>((ref) => true);

/// Provider for auth lock timeout in seconds (0 = immediately)
/// Initialized from storage at app startup via loadPersistedSettings()
final authLockTimeoutSecondsProvider = StateProvider<int>((ref) => 0);

/// Provider for clipboard auto-clear seconds (persisted via secure storage)
/// Initialized from storage at app startup via loadPersistedSettings()
final clipboardClearSecondsProvider = StateProvider<int>((ref) => 30);

/// Provider for auto-sync interval in minutes (0 = off)
/// Initialized from storage at app startup via loadPersistedSettings()
final autoSyncIntervalProvider = StateProvider<int>((ref) => 5);

/// Provider for IMEService (custom keyboard integration)
final imeServiceProvider = Provider<IMEService>((ref) {
  return IMEService(
    vaultRepository: ref.watch(vaultRepositoryProvider),
  );
});

/// Loads persisted settings from secure storage into state providers
Future<void> loadPersistedSettings(ProviderContainer container) async {
  final keyStorage = container.read(keyStorageProvider);
  await keyStorage.initialize(); // Initialize before use
  final biometric = await keyStorage.getBiometricEnabled();
  final authLockTimeoutSeconds = await keyStorage.getAuthLockTimeoutSeconds();
  final clipboard = await keyStorage.getClipboardClearSeconds();
  final themeMode = await keyStorage.getThemeMode();
  final autoSyncInterval = await keyStorage.getAutoSyncInterval();
  container.read(biometricEnabledProvider.notifier).state = biometric;
  container.read(authLockTimeoutSecondsProvider.notifier).state =
      authLockTimeoutSeconds;
  container.read(clipboardClearSecondsProvider.notifier).state = clipboard;
  container.read(themeModeProvider.notifier).state =
      AppThemeMode.fromString(themeMode);
  container.read(autoSyncIntervalProvider.notifier).state = autoSyncInterval;
}
