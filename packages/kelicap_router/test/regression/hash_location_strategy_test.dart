import 'package:web/web.dart';

import 'package:test/test.dart';
import 'package:kelicap/kelicap.dart';

import 'package:kelicap_router/kelicap_router.dart';

import 'package:kelicap_test/kelicap_test.dart';

import '../fake_platform_location.dart';
import 'hash_location_strategy_test.template.dart' as ng;

final platformLocation = FakePlatformLocation();

void main() {
  setUp(() {
    platformLocation.reset();
  });

  tearDown(disposeAnyRunningTest);

  test('browser location should match clicked href', () async {
    final testBed = NgTestBed<AppComponent>(
      ng.createAppComponentFactory(),
      rootInjector: injectorFactory,
    );
    final testFixture = await testBed.create();
    expect(
      testFixture.assertOnlyInstance.anchor?.getAttribute('href'),
      '#/foo',
    );
    await testFixture.update((c) {
      c.anchor?.click();
    });
    expect(
      platformLocation.pushStateCalls.where(
        (call) => call.$2 == '' && call.$3 == '#/foo',
      ),
      hasLength(1),
    );
  });
}

PlatformLocation platformLocationFactory() => platformLocation;

@GenerateInjector([
  routerProvidersHash,
  FactoryProvider(PlatformLocation, platformLocationFactory),
])
InjectorFactory injectorFactory = ng.injectorFactory$Injector;

@Component(
  selector: 'app',
  template: '''
    <a #routerLink [routerLink]="fooRoute.toUrl()"></a>
    <router-outlet [routes]="routes"></router-outlet>
  ''',
  directives: [RouterLink, RouterOutlet],
)
class AppComponent {
  final RouteDefinition fooRoute = RouteDefinition(
    path: '/foo',
    component: ng.createFooComponentFactory(),
  );
  late final List<RouteDefinition> routes = [fooRoute];

  @ViewChild('routerLink')
  HTMLElement? anchor;
}

@Component(selector: 'foo', template: '')
class FooComponent {}
