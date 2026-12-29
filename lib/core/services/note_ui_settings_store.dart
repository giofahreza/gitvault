import 'package:hive/hive.dart';

/// Stores device-local Notes feed preferences such as layout and sort order.
abstract class NoteUiSettingsStore {
  Future<String?> read(String key);
  Future<void> writeAll(Map<String, String> values);
}

class HiveNoteUiSettingsStore implements NoteUiSettingsStore {
  static const _boxName = 'ui_settings';

  @override
  Future<String?> read(String key) async {
    final box = await Hive.openBox<String>(_boxName);
    return box.get(key);
  }

  @override
  Future<void> writeAll(Map<String, String> values) async {
    final box = await Hive.openBox<String>(_boxName);
    await box.putAll(values);
  }
}
