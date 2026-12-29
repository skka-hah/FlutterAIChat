import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../../tool/check_product_imports.dart';

void main() {
  late Directory root;
  void source(String file, String code) => File('${root.path}/lib/$file')
    ..createSync(recursive: true)
    ..writeAsStringSync(code);

  setUp(() {
    root = Directory.systemTemp.createTempSync('product-imports');
    source('labs/client.dart', 'class Client {}');
    source('main_labs.dart', 'void main() {}');
    source('main.dart', "import 'shared/a.dart';");
    source('shared/a.dart', "export 'package:ai_chat/shared/b.dart';");
    source('shared/b.dart', "import 'a.dart';");
  });
  tearDown(() => root.deleteSync(recursive: true));

  test('follows barrels and cycles but ignores comments and unrelated text',
      () {
    source('shared/b.dart', """
      import 'a.dart';
      // import '../labs/client.dart';
      const hint = 'package:ai_chat/labs/client.dart';
    """);
    expect(checkStandardImports(root), 3);
  });

  for (final directive in [
    "export '../labs/client.dart';",
    "import 'package:ai_chat/labs/client.dart';",
    "import 'a.dart' if (dart.library.js_interop) '../labs/client.dart';",
    "export 'a.dart' if (dart.library.io) 'package:ai_chat/main_labs.dart';",
    "part '../labs/client.dart';",
  ]) {
    test('blocks indirect $directive', () {
      source('shared/b.dart', directive);
      expect(
          () => checkStandardImports(root),
          throwsA(isA<StateError>()
              .having((e) => e.message, 'chain', contains('shared/b.dart'))));
    });
  }
}
