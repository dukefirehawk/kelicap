import 'dart:convert';
import 'dart:io';

import 'package:kelicap_cli/src/util/builder.dart' show isTemplateFile;
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The command that regenerates the embedded templates.
const _regenerate = 'dart run build_runner build';

void main() {
  final generatedFiles =
      Directory('lib/src/templates')
          .listSync()
          .whereType<File>()
          .where((file) => file.path.endsWith('.g.dart'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));

  test('there is an embedded template', () {
    expect(generatedFiles, isNotEmpty);
  });

  for (final generated in generatedFiles) {
    final name = p.basename(generated.path).replaceAll('.g.dart', '');

    // `kelicap create` writes the copy of the template that is embedded in
    // lib/src/templates/<name>.g.dart, not the files in templates/<name>/.
    test('lib/src/templates/$name.g.dart matches templates/$name/', () {
      final embedded = _embeddedFiles(generated.readAsStringSync());
      final onDisk = _templateFiles(Directory(p.join('templates', name)));

      final missing = onDisk.keys.toSet().difference(embedded.keys.toSet());
      final extra = embedded.keys.toSet().difference(onDisk.keys.toSet());
      final changed = [
        for (final path in onDisk.keys)
          if (embedded.containsKey(path) && embedded[path] != onDisk[path])
            path,
      ];

      expect(
        [...missing, ...extra, ...changed],
        isEmpty,
        reason:
            'The embedded copy of templates/$name/ is out of date. '
            'Run `$_regenerate` in packages/kelicap_cli.\n'
            'Not embedded: ${missing.toList()..sort()}\n'
            'Embedded, but no longer in the template: '
            '${extra.toList()..sort()}\n'
            'Changed: ${changed..sort()}',
      );
    });
  }
}

/// The files of a generated template file: their paths and their contents,
/// in base64.
///
/// `_data` holds three strings for each file: its path, `text` or `binary`,
/// and its contents in base64.
Map<String, String> _embeddedFiles(String source) {
  final list = source.substring(
    source.indexOf('<String>[') + '<String>['.length,
    source.lastIndexOf(']'),
  );
  final strings = [
    for (final match in RegExp(
      r"'''(.*?)'''|'([^']*)'",
      dotAll: true,
    ).allMatches(list))
      match.group(1) ?? match.group(2)!,
  ];
  expect(strings.length % 3, 0, reason: 'Each file takes three strings.');
  return {
    for (var i = 0; i < strings.length; i += 3)
      strings[i]: strings[i + 2].replaceAll(RegExp(r'\s'), ''),
  };
}

/// The files of the template in [directory] that the builder embeds: their
/// paths inside it and their contents, in base64.
Map<String, String> _templateFiles(Directory directory) {
  final files = <String, String>{};
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File) continue;
    final path = p.relative(entity.path, from: directory.path);
    final segments = p.split(path);
    if (!isTemplateFile(segments.first)) continue;
    files[p.posix.joinAll(segments)] = base64.encode(entity.readAsBytesSync());
  }
  return files;
}
