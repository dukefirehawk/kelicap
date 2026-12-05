import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:build/build.dart';
import 'package:dart_style/dart_style.dart' show DartFormatter;
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;
import 'package:pub_semver/pub_semver.dart';

const List<String> _allowedDotFiles = <String>['.gitignore'];
final RegExp _binaryFileTypes = RegExp(
  r'\.(jpe?g|png|gif|ico|svg|ttf|eot|woff|woff2)$',
  caseSensitive: false,
);

Builder buildTemplate([BuilderOptions? options]) => _TemplateBuilder();

/// Whether a file of a project template, whose path inside the template
/// starts with [rootSegment], is copied into the projects it creates.
///
/// Leaves out the `build` folder, `pubspec.lock`, and the files and folders
/// whose name starts with a dot, except `.gitignore`.
bool isTemplateFile(String rootSegment) {
  if (rootSegment == 'build' || rootSegment == 'pubspec.lock') return false;
  if (_allowedDotFiles.contains(rootSegment)) return true;
  return !rootSegment.startsWith('.');
}

class _TemplateBuilder implements Builder {
  @override
  Future build(BuildStep buildStep) async {
    final name = p.basenameWithoutExtension(buildStep.inputId.path);
    final targetFile = AssetId(
      buildStep.inputId.package,
      'lib/src/templates/$name.g.dart',
    );

    final filteredAssets =
        await buildStep
              .findAssets(Glob('templates/$name/**'))
              .where((asset) => isTemplateFile(asset.pathSegments[2]))
              .toList()
          ..sort();

    final items = await _getLines(filteredAssets, buildStep)
        .map((item) {
          if (item.contains('\n')) {
            return "'''\n$item'''";
          }
          return "'$item'";
        })
        .join(',');

    await buildStep.writeAsString(
      targetFile,
      DartFormatter(languageVersion: Version(3, 13, 0)).format('''
// Generated code. Do not modify by hand (unless you know what you're doing).

part of '$name.dart';

const _data = <String>[$items];
'''),
    );
  }

  @override
  final buildExtensions = const {
    '.dart': ['.g.dart'],
    // r'$template$': ['src/template/hey.dart']
  };
}

// Copied from stagehand
Stream<String> _getLines(List<AssetId> ids, AssetReader reader) async* {
  for (final id in ids) {
    yield p.url.joinAll(id.pathSegments.skip(2));
    yield _binaryFileTypes.hasMatch(p.basename(id.path)) ? 'binary' : 'text';
    yield _base64encode(await reader.readAsBytes(id));
  }
}

// Copied from stagehand
String _base64encode(List<int> bytes) {
  final encoded = base64.encode(bytes);

  //
  // Logic to cut lines into 76-character chunks
  // – makes for prettier source code
  //
  final lines = <String>[];
  var index = 0;

  while (index < encoded.length) {
    final line = encoded.substring(index, math.min(index + 76, encoded.length));
    lines.add(line);
    index += line.length;
  }

  return lines.join('\r\n');
}
