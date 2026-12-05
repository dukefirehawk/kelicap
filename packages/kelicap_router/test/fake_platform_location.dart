import 'package:web/web.dart' show EventListener;

import 'package:kelicap_router/kelicap_router.dart';

/// A [PlatformLocation] that returns the [pathname], [search] and [hash] that
/// a test sets, and records the calls to [pushState] and [replaceState].
class FakePlatformLocation implements PlatformLocation {
  @override
  String pathname = '';

  @override
  String search = '';

  @override
  String hash = '';

  /// The arguments of each call to [pushState], in order.
  final pushStateCalls = <(Object?, String, String?)>[];

  /// The arguments of each call to [replaceState], in order.
  final replaceStateCalls = <(Object?, String, String?)>[];

  @override
  String? getBaseHrefFromDOM() => null;

  @override
  void onPopState(EventListener fn) {}

  @override
  void onHashChange(EventListener fn) {}

  @override
  void pushState(Object? state, String title, String? url) {
    pushStateCalls.add((state, title, url));
  }

  @override
  void replaceState(Object? state, String title, String? url) {
    replaceStateCalls.add((state, title, url));
  }

  @override
  void forward() {}

  @override
  void back() {}

  /// Forgets the recorded calls and the location that a test set.
  void reset() {
    pathname = '';
    search = '';
    hash = '';
    pushStateCalls.clear();
    replaceStateCalls.clear();
  }
}
