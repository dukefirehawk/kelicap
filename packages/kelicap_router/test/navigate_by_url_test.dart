import 'package:collection/collection.dart';
import 'package:test/test.dart';

import 'package:kelicap_router/kelicap_router.dart';
import 'package:kelicap_router/src/router/router_impl.dart';
import 'package:kelicap_router/testing.dart';

import 'package:kelicap_test/kelicap_test.dart';

void main() {
  tearDown(disposeAnyRunningTest);
  late RecordingRouter router;

  group('navigateByUrl', () {
    setUp(() {
      router = RecordingRouter();
    });

    test('invokes navigate', () {
      router.navigateByUrl('/to/path');
      router.expectNavigated('/to/path', navigationParams());
    });

    test('invokes navigate with query parameters', () {
      router.navigateByUrl('/to/path?q=hello%20world');
      router.expectNavigated(
        '/to/path',
        navigationParams(queryParameters: {'q': 'hello world'}),
      );
    });

    test('invokes navigate with fragment identifier', () {
      router.navigateByUrl('/to/path#with-fragment');
      router.expectNavigated(
        '/to/path',
        navigationParams(fragment: 'with-fragment'),
      );
    });

    test('invokes navigate with reload', () {
      router.navigateByUrl('/to/path', reload: true);
      router.expectNavigated('/to/path', navigationParams(reload: true));
    });

    test('invokes navigate with replace', () {
      router.navigateByUrl('/to/path', replace: true);
      router.expectNavigated('/to/path', navigationParams(replace: true));
    });
  });
}

/// A router whose [navigate] only records its arguments, to test what
/// [navigateByUrl] passes to it.
class RecordingRouter extends RouterImpl {
  /// The arguments of each call to [navigate], in order.
  final navigateCalls = <(String, NavigationParams?)>[];

  RecordingRouter() : super(Location(MockLocationStrategy()), null);

  @override
  Future<NavigationResult> navigate(
    String path, [
    NavigationParams? navigationParams,
  ]) {
    navigateCalls.add((path, navigationParams));
    return Future.value(NavigationResult.success);
  }

  /// Expects [navigate] to have been called once, with [path] and with
  /// navigation parameters that match [params].
  void expectNavigated(String path, Matcher params) {
    expect(navigateCalls, hasLength(1));
    final (navigatedPath, navigationParams) = navigateCalls.single;
    expect(navigatedPath, path);
    expect(navigationParams, params);
  }
}

Matcher navigationParams({
  Map<String, String> queryParameters = const {},
  String fragment = '',
  bool reload = false,
  bool replace = false,
}) => NavigationParamsMatcher(
  NavigationParams(
    queryParameters: queryParameters,
    fragment: fragment,
    reload: reload,
    replace: replace,
  ),
);

class NavigationParamsMatcher extends Matcher {
  final NavigationParams navigationParams;

  NavigationParamsMatcher(this.navigationParams);

  @override
  bool matches(item, void _) {
    return item is NavigationParams &&
        const MapEquality().equals(
          item.queryParameters,
          navigationParams.queryParameters,
        ) &&
        item.fragment == navigationParams.fragment &&
        item.reload == navigationParams.reload &&
        item.replace == navigationParams.replace &&
        item.updateUrl == navigationParams.updateUrl;
  }

  @override
  Description describe(Description description) {
    return _describeNavigationParams(
      description.add('NavigationParams with '),
      navigationParams,
    );
  }

  @override
  Description describeMismatch(
    item,
    Description mismatchDescription,
    Map<dynamic, dynamic> matchState,
    bool verbose,
  ) {
    if (item is NavigationParams) {
      return _describeNavigationParams(mismatchDescription.add('has '), item);
    }
    return super.describeMismatch(
      item,
      mismatchDescription,
      matchState,
      verbose,
    );
  }

  Description _describeNavigationParams(
    Description description,
    NavigationParams navigationParams,
  ) {
    return description
        .add('{ queryParameters: ')
        .addDescriptionOf(navigationParams.queryParameters)
        .add(', fragment: ')
        .addDescriptionOf(navigationParams.fragment)
        .add(', reload: ')
        .addDescriptionOf(navigationParams.reload)
        .add(', replace: ')
        .addDescriptionOf(navigationParams.replace)
        .add(', updateUrl: ')
        .addDescriptionOf(navigationParams.updateUrl)
        .add('}');
  }
}
