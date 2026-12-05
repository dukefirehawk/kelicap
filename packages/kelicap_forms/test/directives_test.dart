import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'package:kelicap_forms/kelicap_forms.dart';
import 'package:kelicap_forms/src/directives/shared.dart';

class DummyControlValueAccessor implements ControlValueAccessor<dynamic> {
  dynamic writtenValue;

  @override
  void writeValue(dynamic obj) {
    writtenValue = obj;
  }

  @override
  void registerOnChange(fn) {}
  @override
  void registerOnTouched(fn) {}
  @override
  void onDisabledChanged(bool isDisabled) {}
}

class CustomValidatorDirective implements Validator {
  @override
  Map<String, dynamic>? validate(AbstractControl c) {
    return {'custom': true};
  }
}

Matcher throwsWith(String s) =>
    throwsA(predicate((e) => e.toString().contains(s)));

Future<void> flushMicrotasks() async => await Future.microtask(() => null);

void main() {
  group('Shared selectValueAccessor', () {
    late DefaultValueAccessor defaultAccessor;
    setUp(() {
      defaultAccessor = DefaultValueAccessor(null);
    });
    test('should throw when given an empty array', () {
      expect(
        () => selectValueAccessor([]),
        throwsWith('No valid value accessor for'),
      );
    });
    test('should return the default value accessor when no other provided', () {
      expect(selectValueAccessor([defaultAccessor]), defaultAccessor);
    });
    test('should return checkbox accessor when provided', () {
      var checkboxAccessor = CheckboxControlValueAccessor(
        web.document.createElement('input') as web.HTMLElement,
      );
      expect(
        selectValueAccessor([defaultAccessor, checkboxAccessor]),
        checkboxAccessor,
      );
    });
    test('should return select accessor when provided', () {
      var selectAccessor = SelectControlValueAccessor(
        web.document.createElement('select') as web.HTMLElement,
      );
      expect(
        selectValueAccessor([defaultAccessor, selectAccessor]),
        selectAccessor,
      );
    });
    test('should throw when more than one build-in accessor is provided', () {
      var checkboxAccessor = CheckboxControlValueAccessor(
        web.document.createElement('input') as web.HTMLElement,
      );
      var selectAccessor = SelectControlValueAccessor(
        web.document.createElement('select') as web.HTMLElement,
      );
      expect(
        () => selectValueAccessor([checkboxAccessor, selectAccessor]),
        throwsWith('More than one built-in value accessor matches'),
      );
    });
    test('should return custom accessor when provided', () {
      var customAccessor = FakeValueAccessor();
      var checkboxAccessor = CheckboxControlValueAccessor(
        web.document.createElement('input') as web.HTMLElement,
      );
      expect(
        selectValueAccessor([
          defaultAccessor,
          customAccessor,
          checkboxAccessor,
        ]),
        customAccessor,
      );
    });
    test('should throw when more than one custom accessor is provided', () {
      ControlValueAccessor<dynamic> customAccessor = FakeValueAccessor();
      expect(
        () => selectValueAccessor([customAccessor, customAccessor]),
        throwsWith('More than one custom value accessor matches'),
      );
    });
  });
  group('Shared composeValidators', () {
    setUp(() {
      DefaultValueAccessor(null);
    });
    test('should compose functions', () {
      Map<String, dynamic> dummy1(_) => {'dummy1': true};
      Map<String, dynamic> dummy2(_) => {'dummy2': true};
      var v = composeValidators([dummy1, dummy2]);

      expect(v!(Control('')), {'dummy1': true, 'dummy2': true});
    });
    test('should compose validator directives', () {
      Map<String, dynamic> dummy1(_) => {'dummy1': true};
      var v = composeValidators([dummy1, CustomValidatorDirective()]);
      expect(v!(Control('')), {'dummy1': true, 'custom': true});
    });
  });
}

/// A custom value accessor, which does nothing.
class FakeValueAccessor implements ControlValueAccessor<dynamic> {
  @override
  void writeValue(dynamic obj) {}

  @override
  void registerOnChange(ChangeFunction<dynamic> f) {}

  @override
  void registerOnTouched(TouchFunction f) {}

  @override
  void onDisabledChanged(bool isDisabled) {}
}
