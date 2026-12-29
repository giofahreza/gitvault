import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/knowledge_index.dart';
import 'package:gitvault/core/notes/knowledge_parser.dart';
import 'package:gitvault/core/notes/note_templates.dart';
import 'package:gitvault/core/notes/note_transfer.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  const parser = KnowledgeNoteParser();

  test('parses Markdown knowledge syntax without interpreting code spans', () {
    const source = '''# Plan

- [ ] Ship Linux
- [x] Ship web

See [[Architecture#Storage|storage design]] and ((decision-1)).

Decision accepted. ^decision-1

`[[not-a-link]] ((not-a-block))`

```text
[[also-not-a-link]]
```
''';

    final result = parser.parse(source);

    expect(result.headings.single.title, 'Plan');
    expect(result.headings.single.anchor, 'plan');
    expect(result.taskCount, 2);
    expect(result.completedTaskCount, 1);
    expect(result.wikiLinks.single.target, 'Architecture');
    expect(result.wikiLinks.single.heading, 'Storage');
    expect(result.wikiLinks.single.label, 'storage design');
    expect(result.blockReferences, ['decision-1']);
    expect(result.blocks.single.id, 'decision-1');
    expect(result.blocks.single.text, 'Decision accepted.');
    expect(
      result.plainText,
      'Plan\nShip Linux\nShip web\nSee storage design and referenced block.\n'
      'Decision accepted.\n[[not-a-link]] ((not-a-block))\n'
      '[[also-not-a-link]]',
    );
  });

  test('parses task rows and toggles only the selected checkbox', () {
    const source = '''Intro paragraph

- [ ] Open task
  * [X] Nested task
1. [ ] Numbered task

```md
- [ ] Code sample
```
''';

    final parsed = parser.parse(source);

    expect(parsed.tasks.map((task) => task.text), [
      'Open task',
      'Nested task',
      'Numbered task',
    ]);
    expect(parsed.tasks.map((task) => task.isChecked), [false, true, false]);
    expect(parsed.taskCount, 3);
    expect(parsed.completedTaskCount, 1);
    expect(
      parser.toggleTask(source, parsed.tasks.first),
      source.replaceFirst('- [ ] Open task', '- [x] Open task'),
    );
    expect(parsed.nonTaskPlainText, contains('Intro paragraph'));
    expect(parsed.nonTaskPlainText, contains('Code sample'));
    expect(parsed.nonTaskPlainText, isNot(contains('Open task')));
  });

  test('task toggle rejects a stale task position', () {
    const source = '- [ ] Open task';
    final task = parser.parse(source).tasks.single;

    expect(
      () => parser.toggleTask('- [x] Other task', task),
      throwsA(isA<KnowledgeParseException>()),
    );
  });

  test('extracts underlined text without exposing Markdown tags', () {
    final parsed = parser.parse('Keep this <u>important phrase</u> visible.');

    expect(parsed.plainText, 'Keep this important phrase visible.');
  });

  test('reorders and indents task lines without changing surrounding text', () {
    const source = 'Intro\n- [ ] First\n- [x] Second\n\nNotes after list\n';
    final parsed = parser.parse(source);

    final reordered = parser.reorderTask(
      source,
      parsed.tasks,
      fromIndex: 0,
      toIndex: 1,
    );
    expect(reordered, 'Intro\n- [x] Second\n- [ ] First\n\nNotes after list\n');

    final firstTask = parser.parse(source).tasks.first;
    final indented = parser.indentTask(source, firstTask, indent: true);
    expect(
        indented, 'Intro\n  - [ ] First\n- [x] Second\n\nNotes after list\n');
    final nestedTask = parser.parse(indented).tasks.first;
    expect(
      parser.indentTask(indented, nestedTask, indent: false),
      source,
    );
  });

  test('moves checked items to the bottom of their own task list', () {
    const source = '- [x] First\n- [ ] Second\n- [X] Third\n';
    final parsed = parser.parse(source);

    expect(
      parser.moveCheckedTasksToBottom(source, parsed.tasks),
      '- [ ] Second\n- [x] First\n- [X] Third\n',
    );
  });

  test('inserts a task at the configured end of a task list', () {
    const source = 'Intro\n- [ ] First\n- [x] Second\nAfter list\n';
    final tasks = parser.parse(source).tasks;

    expect(
      parser.insertTask(source, tasks, atTop: true),
      'Intro\n- [ ] \n- [ ] First\n- [x] Second\nAfter list\n',
    );
    expect(
      parser.insertTask(source, tasks, atTop: false),
      'Intro\n- [ ] First\n- [x] Second\n- [ ] \nAfter list\n',
    );
    expect(parser.insertTask('', const [], atTop: true), '- [ ] ');
  });

  test('replaces only the selected heading section', () {
    const source = '''# First
old
## Child
old child
# Second
keep
''';

    final updated = parser.replaceSection(
      source,
      heading: 'first',
      replacement: 'new body',
    );

    expect(updated, '# First\nnew body\n# Second\nkeep\n');
  });

  test('generates deterministic unique anchors for repeated headings', () {
    final headings = parser.parse('# Notes\n## Notes\n## Notes\n').headings;
    expect(headings.map((heading) => heading.anchor), [
      'notes',
      'notes-1',
      'notes-2',
    ]);
  });

  test('knowledge index resolves aliases, backlinks, mentions, and blocks', () {
    final target = _note(
      id: 'target-id',
      title: 'Architecture',
      aliases: const ['System design'],
      content: '# Storage\nDecision. ^storage-decision',
    );
    final linked = _note(
      id: 'linked',
      title: 'Plan',
      content: 'Read [[System design#Storage]].',
    );
    final mentioned = _note(
      id: 'mentioned',
      title: 'Review',
      content: 'Architecture needs another review.',
    );
    final index = KnowledgeIndex.build([target, linked, mentioned]);

    expect(index.resolveLink('System design').note?.uuid, target.uuid);
    expect(index.resolveLink('target-id').note?.uuid, target.uuid);
    final backlinks = index.backlinksFor(target.uuid);
    expect(backlinks.map((item) => item.source.uuid), ['linked', 'mentioned']);
    expect(backlinks.last.isUnlinkedMention, isTrue);
    expect(
      index.resolveBlock('storage-decision').single.note.uuid,
      target.uuid,
    );
    expect(index.graphEdges.single.sourceId, linked.uuid);
  });

  test('legacy checklist exposes canonical Markdown without mutation', () {
    final note = _note(
      id: 'legacy',
      title: 'Tasks',
      content: '',
      isChecklist: true,
      checklistItems: const [
        ChecklistItem(text: 'Open', isChecked: false),
        ChecklistItem(text: 'Done', isChecked: true),
      ],
    );

    expect(note.markdownContent, '- [ ] Open\n- [x] Done');
    expect(note.formatVersion, 1);
  });

  test('Markdown transfer round trips structured front matter', () {
    final note = _note(
      id: 'exported',
      title: 'Quoted: "title"',
      content: '# Body\n\n[[Other]]',
      aliases: const ['Alias one'],
      tags: const ['work'],
      journalDate: DateTime.utc(2026, 8, 1),
    );
    const codec = NoteTransferCodec();

    final imported = codec.decode(
      codec.encode(note),
      fallbackName: 'fallback.md',
    );

    expect(imported.title, note.title);
    expect(imported.content, note.content);
    expect(imported.aliases, note.aliases);
    expect(imported.tags, note.tags);
    expect(imported.journalDate, note.journalDate);
  });

  test('template expansion uses stable date placeholders', () {
    final expanded = expandNoteTemplate(
      '{{date}} {{year}} {{month}} {{day}}',
      DateTime.utc(2026, 8, 1, 23, 30),
    );
    expect(expanded, '2026-08-01 2026 08 01');
  });

  test('Markdown transfer accepts CRLF front matter', () {
    const codec = NoteTransferCodec();
    const source = '---\r\n'
        'title: Windows note\r\n'
        'tags:\r\n'
        '  - imported\r\n'
        '---\r\n'
        '# Body\r\n';

    final imported = codec.decode(source, fallbackName: 'fallback.md');

    expect(imported.title, 'Windows note');
    expect(imported.tags, ['imported']);
    expect(imported.content, '# Body\n');
  });
}

Note _note({
  required String id,
  required String title,
  required String content,
  List<String> aliases = const [],
  List<String> tags = const [],
  bool isChecklist = false,
  List<ChecklistItem> checklistItems = const [],
  DateTime? journalDate,
}) {
  return Note(
    uuid: id,
    title: title,
    content: content,
    aliases: aliases,
    tags: tags,
    isChecklist: isChecklist,
    checklistItems: checklistItems,
    journalDate: journalDate,
    createdAt: DateTime.utc(2026, 8, 1),
    modifiedAt: DateTime.utc(2026, 8, 1),
  );
}
