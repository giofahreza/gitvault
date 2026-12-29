import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/google_keep_takeout.dart';
import 'package:gitvault/core/notes/note_transfer.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  test('R-10 Takeout checklist and image survive GitVault bundle export', () {
    final imageBytes = Uint8List.fromList([0xff, 0xd8, 0x00, 0xff, 0xd9]);
    final takeout = Archive();
    final noteJson = utf8.encode(
      jsonEncode({
        'title': 'Packing list',
        'textContent': 'Trip essentials',
        'listContent': [
          {'text': 'Passport', 'isChecked': true},
          {'text': 'Camera', 'isChecked': false},
        ],
        'labels': [
          {'name': 'Travel'},
        ],
        'attachments': [
          {'filePath': 'attachments/photo.jpg', 'mimetype': 'image/jpeg'},
        ],
      }),
    );
    takeout.addFile(
      ArchiveFile('Takeout/Keep/packing.json', noteJson.length, noteJson),
    );
    takeout.addFile(
      ArchiveFile(
        'Takeout/Keep/attachments/photo.jpg',
        imageBytes.length,
        imageBytes,
      ),
    );
    final takeoutBytes = ZipEncoder().encode(takeout);

    final imported = const GoogleKeepTakeoutCodec().decode(
      Uint8List.fromList(takeoutBytes),
      importedAt: DateTime.utc(2026, 12, 28),
    );
    expect(imported, hasLength(1));
    expect(imported.single.markdownContent, contains('- [x] Passport'));
    expect(imported.single.markdownContent, contains('- [ ] Camera'));
    expect(imported.single.tags, ['Travel']);
    expect(imported.single.decodedMediaAttachments.single.bytes, imageBytes);

    final exportedBytes = const GoogleKeepTakeoutCodec().encodeBundle(imported);
    final exported = ZipDecoder().decodeBytes(exportedBytes);
    final markdownFile = exported.files.singleWhere(
      (file) => file.name.endsWith('.md'),
    );
    final transfer = const NoteTransferCodec().decode(
      utf8.decode(markdownFile.content as List<int>),
      fallbackName: 'packing.md',
    );
    expect(transfer.content, contains('- [x] Passport'));
    expect(transfer.content, contains('- [ ] Camera'));
    expect(transfer.tags, ['Travel']);
    expect(transfer.mediaAttachments, hasLength(1));
  });
}
