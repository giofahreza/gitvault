import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'note_editor_context_menu_web_helper_stub.dart'
    if (dart.library.html) 'note_editor_context_menu_web_helper.dart' as helper;

void main() {
  test('web note fields suppress context menus without affecting other fields',
      () {
    if (!kIsWeb) return;

    expect(helper.contextMenuResults(), [true, false, false]);
  });
}
