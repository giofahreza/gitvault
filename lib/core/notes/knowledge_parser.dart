import 'package:markdown/markdown.dart' as md;

import 'knowledge_syntax.dart';

class WikiNoteLink {
  final String target;
  final String? heading;
  final String label;

  const WikiNoteLink({
    required this.target,
    required this.label,
    this.heading,
  });
}

class NoteHeading {
  final int level;
  final String title;
  final String anchor;
  final int headingStart;
  final int bodyStart;
  final int sectionEnd;

  const NoteHeading({
    required this.level,
    required this.title,
    required this.anchor,
    required this.headingStart,
    required this.bodyStart,
    required this.sectionEnd,
  });
}

class NoteBlock {
  final String id;
  final String text;
  final int startOffset;
  final int endOffset;

  const NoteBlock({
    required this.id,
    required this.text,
    required this.startOffset,
    required this.endOffset,
  });
}

class NoteTask {
  final String text;
  final bool isChecked;
  final int lineStartOffset;
  final int lineEndOffset;
  final int checkboxOffset;
  final int groupIndex;
  final int indentLevel;
  final String sourceLine;

  const NoteTask({
    required this.text,
    required this.isChecked,
    required this.lineStartOffset,
    required this.lineEndOffset,
    required this.checkboxOffset,
    required this.groupIndex,
    required this.indentLevel,
    required this.sourceLine,
  });
}

class ParsedKnowledgeNote {
  final List<WikiNoteLink> wikiLinks;
  final List<String> blockReferences;
  final List<NoteHeading> headings;
  final List<NoteBlock> blocks;
  final List<NoteTask> tasks;
  final int taskCount;
  final int completedTaskCount;
  final String plainText;
  final String nonTaskPlainText;

  const ParsedKnowledgeNote({
    required this.wikiLinks,
    required this.blockReferences,
    required this.headings,
    required this.blocks,
    required this.tasks,
    required this.taskCount,
    required this.completedTaskCount,
    required this.plainText,
    required this.nonTaskPlainText,
  });
}

class KnowledgeNoteParser {
  const KnowledgeNoteParser();

  ParsedKnowledgeNote parse(String source) {
    final collector = _KnowledgeAstCollector();
    final document = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      inlineSyntaxes: knowledgeInlineSyntaxes(),
    );
    final nodes = document.parse(source);
    for (final node in nodes) {
      node.accept(collector);
    }

    final scan = _scanSource(source);
    final plainText = _extractPlainText(nodes);
    final nonTaskPlainText = scan.tasks.isEmpty
        ? plainText
        : _extractPlainText(
            md.Document(
              extensionSet: md.ExtensionSet.gitHubFlavored,
              inlineSyntaxes: knowledgeInlineSyntaxes(),
            ).parse(_withoutTaskLines(source, scan.tasks)),
          );

    return ParsedKnowledgeNote(
      wikiLinks: List.unmodifiable(collector.wikiLinks),
      blockReferences: List.unmodifiable(collector.blockReferences),
      headings: List.unmodifiable(scan.headings),
      blocks: List.unmodifiable(scan.blocks),
      tasks: List.unmodifiable(scan.tasks),
      taskCount: scan.taskCount,
      completedTaskCount: scan.completedTaskCount,
      plainText: plainText,
      nonTaskPlainText: nonTaskPlainText,
    );
  }

  String toggleTask(String source, NoteTask task) {
    _validateTask(source, task);
    final marker =
        source.substring(task.checkboxOffset, task.checkboxOffset + 1);
    return source.replaceRange(
      task.checkboxOffset,
      task.checkboxOffset + 1,
      marker == ' ' ? 'x' : ' ',
    );
  }

  String reorderTask(
    String source,
    List<NoteTask> tasks, {
    required int fromIndex,
    required int toIndex,
  }) {
    if (fromIndex < 0 ||
        fromIndex >= tasks.length ||
        toIndex < 0 ||
        toIndex >= tasks.length) {
      throw const KnowledgeParseException('task_not_found');
    }
    final fromTask = tasks[fromIndex];
    final toTask = tasks[toIndex];
    if (fromTask.groupIndex != toTask.groupIndex) {
      throw const KnowledgeParseException('task_list_mismatch');
    }
    final group =
        tasks.where((task) => task.groupIndex == fromTask.groupIndex).toList();
    for (final task in group) {
      _validateTask(source, task);
    }
    final fromLocalIndex = group.indexOf(fromTask);
    final toLocalIndex = group.indexOf(toTask);
    if (fromLocalIndex == toLocalIndex) return source;

    final movedLines = group.map((task) => task.sourceLine).toList();
    final moved = movedLines.removeAt(fromLocalIndex);
    movedLines.insert(toLocalIndex, moved);
    final first = group.first;
    final last = group.last;
    final region = source.substring(first.lineStartOffset, last.lineEndOffset);
    final lineEnding = region.contains('\r\n') ? '\r\n' : '\n';
    final hasTrailingNewline = region.endsWith('\n');
    final replacement = '${movedLines.join(lineEnding)}'
        '${hasTrailingNewline ? lineEnding : ''}';
    return source.replaceRange(
      first.lineStartOffset,
      last.lineEndOffset,
      replacement,
    );
  }

  String indentTask(String source, NoteTask task, {required bool indent}) {
    _validateTask(source, task);
    final line = task.sourceLine;
    final updatedLine = indent
        ? '  $line'
        : line.startsWith('\t')
            ? line.substring(1)
            : line.startsWith('  ')
                ? line.substring(2)
                : line;
    if (updatedLine == line) return source;
    final originalLine = source.substring(
      task.lineStartOffset,
      task.lineEndOffset,
    );
    final lineEnding = originalLine.endsWith('\r\n')
        ? '\r\n'
        : originalLine.endsWith('\n')
            ? '\n'
            : '';
    return source.replaceRange(
      task.lineStartOffset,
      task.lineEndOffset,
      '$updatedLine$lineEnding',
    );
  }

  String insertTask(
    String source,
    List<NoteTask> tasks, {
    required bool atTop,
  }) {
    if (tasks.isEmpty) {
      if (atTop) {
        return source.isEmpty ? '- [ ] ' : '- [ ] \n$source';
      }
      final separator = source.isEmpty || source.endsWith('\n') ? '' : '\n';
      return '$source$separator- [ ] ';
    }
    final group = tasks
        .where((task) => task.groupIndex == tasks.first.groupIndex)
        .toList();
    final first = group.first;
    final last = group.last;
    final region = source.substring(first.lineStartOffset, last.lineEndOffset);
    final lineEnding = region.contains('\r\n') ? '\r\n' : '\n';
    if (atTop) {
      return source.replaceRange(
        first.lineStartOffset,
        first.lineStartOffset,
        '- [ ] $lineEnding',
      );
    }
    final hasTrailingNewline = region.endsWith('\n');
    final insertion =
        hasTrailingNewline ? '- [ ] $lineEnding' : '$lineEnding- [ ] ';
    return source.replaceRange(
        last.lineEndOffset, last.lineEndOffset, insertion);
  }

  String moveCheckedTasksToBottom(String source, List<NoteTask> tasks) {
    final grouped = <int, List<NoteTask>>{};
    for (final task in tasks) {
      grouped.putIfAbsent(task.groupIndex, () => []).add(task);
    }
    final replacements = <({int start, int end, String text})>[];
    for (final group in grouped.values) {
      for (final task in group) {
        _validateTask(source, task);
      }
      final ordered = [
        ...group.where((task) => !task.isChecked),
        ...group.where((task) => task.isChecked),
      ];
      if (List.generate(group.length, (index) => ordered[index] == group[index])
          .every((samePosition) => samePosition)) {
        continue;
      }
      final first = group.first;
      final last = group.last;
      final region =
          source.substring(first.lineStartOffset, last.lineEndOffset);
      final lineEnding = region.contains('\r\n') ? '\r\n' : '\n';
      replacements.add((
        start: first.lineStartOffset,
        end: last.lineEndOffset,
        text: '${ordered.map((task) => task.sourceLine).join(lineEnding)}'
            '${region.endsWith('\n') ? lineEnding : ''}',
      ));
    }
    replacements.sort((left, right) => right.start.compareTo(left.start));
    var updated = source;
    for (final replacement in replacements) {
      updated = updated.replaceRange(
        replacement.start,
        replacement.end,
        replacement.text,
      );
    }
    return updated;
  }

  String withoutTaskLines(String source, List<NoteTask> tasks) =>
      _withoutTaskLines(source, tasks);

  void _validateTask(String source, NoteTask task) {
    final offset = task.checkboxOffset;
    if (offset < 0 ||
        offset >= source.length ||
        task.lineStartOffset < 0 ||
        task.lineEndOffset > source.length) {
      throw const KnowledgeParseException('task_not_found');
    }
    var lineEnd = task.lineEndOffset;
    while (lineEnd > task.lineStartOffset &&
        (source.codeUnitAt(lineEnd - 1) == 0x0a ||
            source.codeUnitAt(lineEnd - 1) == 0x0d)) {
      lineEnd--;
    }
    if (source.substring(task.lineStartOffset, lineEnd) != task.sourceLine) {
      throw const KnowledgeParseException('task_changed');
    }
    final marker = source.substring(offset, offset + 1);
    if (marker != ' ' && marker.toLowerCase() != 'x') {
      throw const KnowledgeParseException('task_changed');
    }
  }

  String replaceSection(
    String source, {
    required String heading,
    required String replacement,
  }) {
    final parsed = parse(source);
    final normalized = _normalizeHeadingReference(heading);
    final matches = parsed.headings.where((candidate) {
      return candidate.anchor == normalized ||
          candidate.title.trim().toLowerCase() == heading.trim().toLowerCase();
    }).toList();
    if (matches.isEmpty) {
      throw const KnowledgeParseException('heading_not_found');
    }
    if (matches.length > 1) {
      throw const KnowledgeParseException('heading_ambiguous');
    }

    final section = matches.single;
    final normalizedReplacement = replacement.trimRight();
    final needsTrailingNewline =
        section.sectionEnd < source.length && normalizedReplacement.isNotEmpty;
    final nextBody = needsTrailingNewline
        ? '$normalizedReplacement\n'
        : normalizedReplacement;
    return source.replaceRange(
      section.bodyStart,
      section.sectionEnd,
      nextBody,
    );
  }

  String markdownPreview(String source, {int maximumLength = 500}) {
    final value =
        parse(source).plainText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (value.length <= maximumLength) return value;
    return '${value.substring(0, maximumLength).trimRight()}...';
  }

  String _extractPlainText(List<md.Node> nodes) {
    final buffer = StringBuffer();
    const blockTags = <String>{
      'p',
      'h1',
      'h2',
      'h3',
      'h4',
      'h5',
      'h6',
      'li',
      'blockquote',
      'pre',
      'tr',
      'hr',
    };

    void visit(md.Node node) {
      if (node is md.Text) {
        buffer.write(node.textContent);
        return;
      }
      if (node is! md.Element) return;
      if (node.tag == blockAnchorElement) {
        return;
      }
      if (node.tag == blockReferenceElement) {
        buffer.write('referenced block');
        return;
      }
      if (node.tag == 'br') {
        buffer.writeln();
        return;
      }
      for (final child in node.children ?? const <md.Node>[]) {
        visit(child);
      }
      if (blockTags.contains(node.tag)) buffer.writeln();
    }

    for (final node in nodes) {
      visit(node);
      buffer.writeln();
    }
    return buffer
        .toString()
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  _SourceScan _scanSource(String source) {
    final sourceLines = _sourceLines(source);
    final headingDrafts = <_HeadingDraft>[];
    final blocks = <NoteBlock>[];
    final tasks = <NoteTask>[];
    String? fenceCharacter;
    var fenceLength = 0;
    var previousWasTask = false;
    var currentTaskGroup = -1;
    _SourceLine? previousContentLine;

    final anchorCounts = <String, int>{};
    for (final line in sourceLines) {
      final fence = RegExp(r'^ {0,3}(`{3,}|~{3,})').firstMatch(line.text);
      if (fenceCharacter != null) {
        if (fence != null &&
            fence.group(1)!.startsWith(fenceCharacter) &&
            fence.group(1)!.length >= fenceLength) {
          fenceCharacter = null;
          fenceLength = 0;
        }
        previousWasTask = false;
        continue;
      }
      if (fence != null) {
        fenceCharacter = fence.group(1)![0];
        fenceLength = fence.group(1)!.length;
        previousWasTask = false;
        continue;
      }

      final heading = RegExp(
        r'^ {0,3}(#{1,6})[ \t]+(.+?)[ \t]*#*[ \t]*$',
      ).firstMatch(line.text);
      if (heading != null) {
        var title = heading.group(2)!.trim();
        String? explicitAnchor;
        final explicit = RegExp(r'\s+\{#([A-Za-z0-9_-]+)\}$').firstMatch(title);
        if (explicit != null) {
          explicitAnchor = explicit.group(1)!;
          title = title.substring(0, explicit.start).trimRight();
        }
        final baseAnchor = explicitAnchor ?? slugifyHeading(title);
        final count = (anchorCounts[baseAnchor] ?? 0) + 1;
        anchorCounts[baseAnchor] = count;
        final anchor = count == 1 ? baseAnchor : '$baseAnchor-${count - 1}';
        headingDrafts.add(
          _HeadingDraft(
            level: heading.group(1)!.length,
            title: title,
            anchor: anchor,
            headingStart: line.startOffset,
            bodyStart: line.endOffset,
          ),
        );
        previousContentLine = null;
        previousWasTask = false;
        continue;
      }

      final task = RegExp(
        r'^(\s*(?:[-*+]|\d+[.)])\s+\[)([ xX])(\])(?:[ \t]+(.*))?$',
      ).firstMatch(line.text);
      if (task != null) {
        if (!previousWasTask) currentTaskGroup++;
        tasks.add(
          NoteTask(
            text: (task.group(4) ?? '').trimRight(),
            isChecked: task.group(2)!.toLowerCase() == 'x',
            lineStartOffset: line.startOffset,
            lineEndOffset: line.endOffset,
            checkboxOffset:
                line.startOffset + task.start + task.group(1)!.length,
            groupIndex: currentTaskGroup,
            indentLevel:
                RegExp(r'^[ \t]*').firstMatch(line.text)!.group(0)!.length,
            sourceLine: line.text,
          ),
        );
        previousWasTask = true;
      } else {
        previousWasTask = false;
      }

      final anchor = RegExp(
        r'(?:^|[ \t])\^([A-Za-z0-9][A-Za-z0-9_-]{0,99})[ \t]*$',
      ).firstMatch(line.text);
      if (anchor != null) {
        final id = anchor.group(1)!;
        final ownText = line.text.substring(0, anchor.start).trim();
        final sourceLine = ownText.isEmpty ? previousContentLine : line;
        final blockText = ownText.isEmpty
            ? (previousContentLine?.text.trim() ?? '')
            : ownText;
        if (sourceLine != null && blockText.isNotEmpty) {
          blocks.add(
            NoteBlock(
              id: id,
              text: blockText,
              startOffset: sourceLine.startOffset,
              endOffset: line.endOffset,
            ),
          );
        }
      }

      if (line.text.trim().isNotEmpty) {
        previousContentLine = line;
      }
    }

    final headings = <NoteHeading>[];
    for (var index = 0; index < headingDrafts.length; index++) {
      final current = headingDrafts[index];
      var sectionEnd = source.length;
      for (var next = index + 1; next < headingDrafts.length; next++) {
        if (headingDrafts[next].level <= current.level) {
          sectionEnd = headingDrafts[next].headingStart;
          break;
        }
      }
      headings.add(
        NoteHeading(
          level: current.level,
          title: current.title,
          anchor: current.anchor,
          headingStart: current.headingStart,
          bodyStart: current.bodyStart,
          sectionEnd: sectionEnd,
        ),
      );
    }

    return _SourceScan(
      headings: headings,
      blocks: blocks,
      tasks: tasks,
    );
  }

  String _withoutTaskLines(String source, List<NoteTask> tasks) {
    final buffer = StringBuffer();
    var offset = 0;
    for (final task in tasks) {
      if (task.lineStartOffset < offset) continue;
      buffer.write(source.substring(offset, task.lineStartOffset));
      offset = task.lineEndOffset;
    }
    buffer.write(source.substring(offset));
    return buffer.toString();
  }

  List<_SourceLine> _sourceLines(String source) {
    if (source.isEmpty) return const [];
    final lines = <_SourceLine>[];
    var start = 0;
    while (start < source.length) {
      final newline = source.indexOf('\n', start);
      final contentEnd = newline < 0 ? source.length : newline;
      var textEnd = contentEnd;
      if (textEnd > start && source.codeUnitAt(textEnd - 1) == 0x0d) {
        textEnd--;
      }
      lines.add(
        _SourceLine(
          text: source.substring(start, textEnd),
          startOffset: start,
          endOffset: newline < 0 ? source.length : newline + 1,
        ),
      );
      if (newline < 0) break;
      start = newline + 1;
    }
    return lines;
  }

  String _normalizeHeadingReference(String value) {
    final trimmed = value.trim();
    return trimmed.startsWith('#')
        ? trimmed.substring(1).toLowerCase()
        : slugifyHeading(trimmed);
  }

  static String slugifyHeading(String value) {
    final slug = value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s_-]'), '')
        .replaceAll(RegExp(r'[\s_]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    return slug.isEmpty ? 'section' : slug;
  }
}

class KnowledgeParseException implements Exception {
  final String code;

  const KnowledgeParseException(this.code);

  @override
  String toString() => 'KnowledgeParseException($code)';
}

class _KnowledgeAstCollector implements md.NodeVisitor {
  final List<WikiNoteLink> wikiLinks = [];
  final List<String> blockReferences = [];

  @override
  bool visitElementBefore(md.Element element) {
    if (element.tag == wikiLinkElement) {
      final heading = element.attributes['heading'];
      wikiLinks.add(
        WikiNoteLink(
          target: element.attributes['target']!,
          heading: heading == null || heading.isEmpty ? null : heading,
          label: element.textContent,
        ),
      );
    } else if (element.tag == blockReferenceElement) {
      blockReferences.add(element.attributes['id']!);
    }
    return true;
  }

  @override
  void visitElementAfter(md.Element element) {}

  @override
  void visitText(md.Text text) {}
}

class _SourceLine {
  final String text;
  final int startOffset;
  final int endOffset;

  const _SourceLine({
    required this.text,
    required this.startOffset,
    required this.endOffset,
  });
}

class _HeadingDraft {
  final int level;
  final String title;
  final String anchor;
  final int headingStart;
  final int bodyStart;

  const _HeadingDraft({
    required this.level,
    required this.title,
    required this.anchor,
    required this.headingStart,
    required this.bodyStart,
  });
}

class _SourceScan {
  final List<NoteHeading> headings;
  final List<NoteBlock> blocks;
  final List<NoteTask> tasks;

  const _SourceScan({
    required this.headings,
    required this.blocks,
    required this.tasks,
  });

  int get taskCount => tasks.length;

  int get completedTaskCount => tasks.where((task) => task.isChecked).length;
}
