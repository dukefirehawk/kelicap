import 'package:test/test.dart';

import 'package:kelicap_router/kelicap_router.dart';

import '../fake_platform_location.dart';

void main() {
  late LocationStrategy locationStrategy;
  late FakePlatformLocation platformLocation;

  group("empty URL doesn't overwrite query parameters", () {
    setUp(() {
      platformLocation = FakePlatformLocation()
        ..pathname = '/foo'
        ..search = '?bar=baz';
      locationStrategy = HashLocationStrategy(platformLocation, null);
    });

    test('on push', () {
      locationStrategy.pushState(null, '', '', '');
      expect(
        platformLocation.pushStateCalls,
        contains((null, '', '/foo?bar=baz')),
      );
    });

    test('on replace', () {
      locationStrategy.replaceState(null, '', '', '');
      expect(
        platformLocation.replaceStateCalls,
        contains((null, '', '/foo?bar=baz')),
      );
    });
  });
}
