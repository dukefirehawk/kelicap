import 'package:analyzer/dart/ast/ast.dart' hide Directive;
import 'package:analyzer/dart/constant/value.dart';
import 'package:analyzer/dart/element/element.dart';
import 'package:analyzer/dart/element/type.dart';
import 'package:analyzer/dart/element/visitor2.dart';
import 'package:analyzer/src/dart/element/element.dart';
import 'package:kelicap_common/kelicap_common.dart';

import '../../../compiler.dart';
import '../../compiler/analyzed_class.dart';
import '../../compiler/compile_metadata.dart';
import '../../compiler/expression_parser/ast.dart' as ast;
import '../../compiler/expression_parser/parser.dart'
    show ExpressionParser, ParseException;
import '../../compiler/output/convert.dart';
import '../../compiler/output/output_ast.dart' as o;
import '../../compiler/template_compiler.dart';
import '../../compiler/view_compiler/property_binder.dart'
    show isPrimitiveTypeName;
import '../../compiler/view_compiler/parse_utils.dart'
    show eventMemberWarning, findEventMember;
import '../common/annotation_matcher.dart';
import '../common/url_resolver.dart';
import '../../../../v2/analyzer.dart';
import '../../../../v2/context.dart';

import 'package:build/build.dart';
import 'package:collection/collection.dart' show IterableExtension;
import 'package:path/path.dart' as p;
import 'package:source_gen/source_gen.dart';

import 'annotation_information.dart';
import 'compile_metadata.dart';
import 'component_visitor_exceptions.dart';
import 'dart_object_utils.dart';
import 'lifecycle_hooks.dart';
import 'pipe_visitor.dart';

const String _visibilityProperty = 'visibility';

/// Given the target [library], returns relevant metadata.
KelicapArtifacts findComponentsAndDirectives(
  LibraryReader library,
  ComponentVisitorExceptionHandler exceptionHandler,
) {
  final visitor = _NormalizedComponentVisitor(library, exceptionHandler);
  library.element.accept(visitor);
  return KelicapArtifacts(
    components: visitor.components,
    directives: visitor.directives,
  );
}

/// Collects components and directives within a library.
class _NormalizedComponentVisitor extends RecursiveElementVisitor2<void> {
  final List<NormalizedComponentWithViewDirectives> components = [];
  final List<CompileDirectiveMetadata> directives = [];
  final LibraryReader _library;

  final ComponentVisitorExceptionHandler _exceptionHandler;

  /// The `@HostListener` methods already checked for a use of `$event`.
  ///
  /// A directive is visited for each component that uses it, so this keeps it
  /// from being warned about more than once.
  final _checkedHostListeners = <MethodElement>{};

  _NormalizedComponentVisitor(this._library, this._exceptionHandler);

  _ComponentVisitor _visitor() =>
      _ComponentVisitor(_library, _exceptionHandler, _checkedHostListeners);

  /// For each class, finds and extracts [CompileDirectiveMetadata].
  ///
  /// If there is a match, and that match is a component, the metadata is
  /// "normalized": the referenced components, directives, and pipe identifiers
  /// are also loaded and parsed into metadata so they can be referred to in
  /// later steps of the compile.
  ///
  /// **NOTE**: Only a max-depth of 1 is used to resolve references (i.e. this
  /// is not done recursively), so if component `A` uses `B` and component `B`
  /// uses `C`, normalizing `A` will resolve metadata for `B`, but will not
  /// attempt to resolve metadata for `C`.
  @override
  void visitClassElement(ClassElement element) {
    final directive = element.accept(_visitor());
    if (directive != null) {
      if (directive.isComponent) {
        final directives = _visitDirectives(element);
        final directiveTypes = _visitDirectiveTypes(element);
        final pipes = _visitPipes(element);
        _errorOnUnusedDirectiveTypes(
          element,
          directives,
          directiveTypes,
          _exceptionHandler,
        );
        components.add(
          NormalizedComponentWithViewDirectives(
            component: directive,
            directives: directives,
            directiveTypes: directiveTypes,
            pipes: pipes,
          ),
        );
      } else {
        directives.add(directive);
      }
    }
  }

  List<CompileDirectiveMetadata> _visitDirectives(ClassElement element) {
    final values = _getResolvedArgumentsOrFail(element, 'directives');
    return visitAll(values, (value) {
      return typeDeclarationOf(value)?.accept(_visitor());
    });
  }

  List<CompileTypedMetadata> _visitDirectiveTypes(ClassElement element) {
    final values = _getResolvedArgumentsOrFail(element, 'directiveTypes');
    final typedReader = TypedReader(element);
    final directiveTypes = <CompileTypedMetadata>[];
    for (final value in values) {
      directiveTypes.add(_typeMetadataFrom(typedReader.parse(value)));
    }
    return directiveTypes;
  }

  List<CompilePipeMetadata> _visitPipes(ClassElement element) {
    final values = _getResolvedArgumentsOrFail(element, 'pipes');
    return visitAll(values, (value) {
      return typeDeclarationOf(value)
          ?.accept(PipeVisitor(_library, _exceptionHandler));
    });
  }

  /// Returns the arguments assigned to [field], ensuring they're resolved.
  ///
  /// This will immediately fail compilation and inform the user if any
  /// arguments can't be resolved. Failing here avoids misleading errors that
  /// arise from unresolved arguments later on in compilation.
  ///
  /// This assumes [field] expects a list of arguments.
  List<DartObject> _getResolvedArgumentsOrFail(
    ClassElement element,
    String field,
  ) {
    final annotationInfo = annotationWhere(
      element,
      safeMatcher(isComponent),
      _exceptionHandler,
    )!;
    if (annotationInfo.hasErrors) {
      _exceptionHandler.handle(
        KelicapAnalysisError(
          annotationInfo.constantEvaluationErrors,
          annotationInfo,
        ),
      );
      return [];
    }
    final annotation = annotationInfo.annotation;
    final values = coerceList(annotationInfo.constantValue, field);
    if (values.isEmpty) {
      // Two reasons we got to this point:
      // 1. The list argument was empty or omitted.
      // 2. One or more identifiers in the list were not resolved, potentially
      //    due to missing imports or dependencies.
      //
      // The latter is specifically tricky to debug, because it ends up failing
      // template parsing in a similar way to #1, but a user will look at the
      // code and not see a problem potentially.
      final annotationImpl = annotation as ElementAnnotationImpl;
      for (final Argument argument
          in annotationImpl.annotationAst.arguments!.arguments) {
        // `lexeme`, not `stringValue` -- see the note in `_extractExports`.
        if (argument is NamedArgument && argument.name.lexeme == field) {
          if (argument.argumentExpression is! ListLiteral) {
            // Something like
            //   directives: 'Ha Ha!'
            //
            // ... was attempted to be used.
            _exceptionHandler.handle(
              UnresolvedExpressionError(
                [argument.argumentExpression],
                element,
                annotationImpl.libraryFragment,
              ),
            );
            break;
          }
          final values = argument.argumentExpression as ListLiteral;
          if (values.elements.isNotEmpty &&
              values.elements.any(_isUnresolvedOrNotAnExpression)) {
            _exceptionHandler.handle(
              UnresolvedExpressionError(
                values.elements.where(_isUnresolvedOrNotAnExpression),
                element,
                annotationImpl.libraryFragment,
              ),
            );
          }
        }
      }
    }
    return values;
  }

  static bool _isUnresolvedOrNotAnExpression(CollectionElement e) {
    if (e is Expression) {
      return (e.staticType is DynamicType) != false;
    } else {
      return true;
    }
  }

  CompileTypedMetadata _typeMetadataFrom(TypedElement typed) {
    final typeLink = typed.typeLink;
    final typeArguments = <o.OutputType>[];
    for (final generic in typeLink.generics) {
      typeArguments.add(fromTypeLink(generic, _library));
    }
    return CompileTypedMetadata(
      typeLink.symbol,
      typeLink.import,
      typeArguments,
      on: typed.on,
    );
  }
}

class _ComponentVisitor
    extends RecursiveElementVisitor2<CompileDirectiveMetadata> {
  final _fieldInputs = <String, String>{};
  final _setterInputs = <String, String>{};
  final _inputs = <String, String>{};
  final _inputTypes = <String, CompileTypeMetadata>{};
  final _nonNullableInputs = <String>{};
  final _jsEventOutputs = <String>{};
  final _outputs = <String, String>{};
  final _hostBindings = <String, ast.AST>{};
  final _hostListeners = <String, String>{};
  final _queries = <CompileQueryMetadata>[];
  final _viewQueries = <CompileQueryMetadata>[];

  final LibraryReader _library;
  final ComponentVisitorExceptionHandler _exceptionHandler;

  /// Whether the component being visited re-implements 'noSuchMethod'.
  bool _implementsNoSuchMethod = false;

  /// Element of the current directive being visited.
  ///
  /// This is used to look up resolved type information.
  ClassElement? _directiveClassElement;

  /// The `@HostListener` methods already checked for a use of `$event`.
  final Set<MethodElement> _checkedHostListeners;

  _ComponentVisitor(
    this._library,
    this._exceptionHandler,
    this._checkedHostListeners,
  );

  @override
  CompileDirectiveMetadata? visitClassElement(ClassElement element) {
    AnnotationInformation<ClassElement>? directiveInfo;
    AnnotationInformation<ClassElement>? linkInfo;

    for (var index = 0; index < element.metadata.annotations.length; index++) {
      final annotation = element.metadata.annotations[index];
      final annotationInfo = AnnotationInformation(
        element,
        annotation,
        index,
        _exceptionHandler,
      );
      final constantValue = annotationInfo.constantValue;
      if (constantValue == null) {
        _exceptionHandler.handleWarning(
          KelicapAnalysisError(
            annotationInfo.constantEvaluationErrors,
            annotationInfo,
          ),
        );
      } else if (safeMatcher(isDirective)(annotation)) {
        directiveInfo = annotationInfo;
      } else if ($ChangeDetectionLink.isExactlyType(constantValue.type!)) {
        linkInfo = annotationInfo;
      }
      if (directiveInfo != null && linkInfo != null) {
        break;
      }
    }

    if (directiveInfo == null) return null;
    if (element.isPrivate) {
      log.severe('Components and directives must be public: $element');
      return null;
    }
    return _createCompileDirectiveMetadata(directiveInfo, linkInfo);
  }

  @override
  CompileDirectiveMetadata? visitFieldElement(FieldElement element) {
    super.visitFieldElement(element);
    _visitClassMember(
      element,
      isGetter: element.getter != null,
      isSetter: element.setter != null,
    );
    return null;
  }

  @override
  CompileDirectiveMetadata? visitGetterElement(GetterElement element) {
    super.visitGetterElement(element);
    _visitClassMember(element, isGetter: true, isSetter: false);
    return null;
  }

  @override
  CompileDirectiveMetadata? visitSetterElement(SetterElement element) {
    super.visitSetterElement(element);
    _visitClassMember(element, isGetter: false, isSetter: true);
    return null;
  }

  void _visitClassMember(
    Element element, {
    bool isGetter = false,
    bool isSetter = false,
  }) {
    if (_directiveClassElement == null) {
      return;
    }

    for (
      var annotationIndex = 0;
      annotationIndex < element.metadata.annotations.length;
      annotationIndex++
    ) {
      var annotation = element.metadata.annotations[annotationIndex];
      final annotationInfo = AnnotationInformation(
        element,
        annotation,
        annotationIndex,
        _exceptionHandler,
      );
      if (annotationInfo.isInputType) {
        if (isSetter && element.isPublic) {
          // TODO(b/198420237): remove this explicit `bool` type when no longer
          // needed to work around
          // https://github.com/dart-lang/language/issues/1785
          final bool isField = // ignore: omit_local_variable_types
              element is FieldElement;
          if (isField) {
            _refuseLateFinalInputs(element);
          }
          final setter = _setterFor(element);
          if (setter == null) {
            return;
          }
          final propertyType = setter.formalParameters.first.type;

          // Resolves unspecified or bounded generic type parameters.
          //
          // `resolveToBound` moved from `DartType` to `TypeSystem`, and now
          // takes the type to resolve rather than the bound to fall back to.
          // An unbounded type parameter resolves to `Object?` there, so keep
          // falling back to `dynamic` to preserve the original behaviour.
          final DartType resolvedType;
          if (propertyType is TypeParameterType &&
              propertyType.element.bound == null) {
            resolvedType = setter.library.typeProvider.dynamicType;
          } else {
            resolvedType = setter.library.typeSystem.resolveToBound(
              propertyType,
            );
          }

          // A type parameter, or `dynamic`, may be nullable, so only a type
          // that is certainly not nullable is recorded. A derived input
          // overrides an inherited one, which is visited first.
          if (setter.library.typeSystem.isNonNullable(propertyType)) {
            _nonNullableInputs.add(element.displayName);
          } else {
            _nonNullableInputs.remove(element.displayName);
          }

          final typeName = getTypeName(resolvedType);
          _addPropertyBindingTo(
            isField ? _fieldInputs : _setterInputs,
            annotation,
            element,
            immutableBindings: _inputs,
          );
          if (typeName != null) {
            if (isPrimitiveTypeName(typeName)) {
              _inputTypes[element.displayName] = CompileTypeMetadata(
                name: typeName,
              );
            } else {
              // Convert any generic type parameters from the input's type to
              // our internal output AST.
              var typeArguments = resolvedType.alias?.typeArguments;
              if (typeArguments == null) {
                if (resolvedType is InterfaceType) {
                  typeArguments = resolvedType.typeArguments;
                } else {
                  typeArguments = const <DartType>[];
                }
              }
              _inputTypes[element.displayName] = CompileTypeMetadata(
                moduleUrl: moduleUrl(element),
                name: typeName,
                typeArguments: List.from(typeArguments.map(fromDartType)),
              );
            }
          }
        } else {
          log.severe(
            '@Input can only be used on a public setter or non-final '
            'field, but was found on $element.',
          );
        }
      } else if (annotationInfo.isOutputType) {
        if (isGetter && element.isPublic) {
          _addPropertyBindingTo(_outputs, annotation, element);
          // A derived output overrides an inherited one, which is visited
          // first.
          if (_emitsJsObjects(element)) {
            _jsEventOutputs.add(element.displayName);
          } else {
            _jsEventOutputs.remove(element.displayName);
          }
        } else {
          log.severe(
            '@Output can only be used on a public getter or field, '
            'but was found on $element.',
          );
        }
      } else if (annotationInfo.isContentType) {
        if (isSetter && element.isPublic) {
          final setter = _setterFor(element);
          if (setter == null) {
            return;
          }
          final queryType = setter.formalParameters.first.type;
          final contentQuery = _getQuery(
            annotationInfo,
            // Avoid emitting the '=' part of the setter.
            element.displayName,
            queryType,
          );
          if (contentQuery.first) {
            _refuseNonNullableSingleChildQueries(element, queryType);
          }
          if (element is FieldElement) {
            _refuseLateQueries(element);
          }
          _queries.add(contentQuery);
        } else {
          log.severe(
            '@ContentChild or @ContentChildren can only be used on a '
            'public setter or non-final field, but was found on $element.',
          );
        }
      } else if (annotationInfo.isViewType) {
        if (isSetter && element.isPublic) {
          final setter = _setterFor(element);
          if (setter == null) {
            return;
          }
          final queryType = setter.formalParameters.first.type;
          final viewQuery = _getQuery(
            annotationInfo,
            // Avoid emitting the '=' part of the setter.
            element.displayName,
            queryType,
          );
          if (viewQuery.first) {
            _refuseNonNullableSingleChildQueries(element, queryType);
          }
          if (element is FieldElement) {
            _refuseLateQueries(element);
          }
          _viewQueries.add(viewQuery);
        } else {
          log.severe(
            '@ViewChild or @ViewChildren can only be used on a public '
            'setter or non-final field, but was found on $element.',
          );
        }
      }
    }
  }

  void _refuseLateFinalInputs(FieldElement field) {
    if (field.isLate && field.isFinal) {
      CompileContext.current.reportAndRecover(
        BuildError.forElement(
          field,
          'Inputs cannot be "late final".\n\n'
          'Kelicap sets an input again each time the value bound to it '
          'changes, and a "late final" field throws when it is set a second '
          'time. Declare the input "late" without "final", or make it '
          'nullable, or give it a setter.',
        ),
      );
    }
  }

  void _refuseNonNullableSingleChildQueries(Element member, DartType type) {
    if (type.isExplicitlyNonNullable) {
      CompileContext.current.reportAndRecover(
        BuildError.forElement(
          member,
          'ViewChild and ContentChild queries must be nullable.\n\n'
          'Kelicap sets the query to null when no child matches it, such as '
          'when the child is inside an *ngIf that is false. Declare its type '
          'nullable, such as "HTMLElement?".',
        ),
      );
    }
  }

  void _refuseLateQueries(FieldElement field) {
    if (field.isLate) {
      CompileContext.current.reportAndRecover(
        BuildError.forElement(
          field,
          'View and content queries cannot be "late".\n\n'
          'A query may have no result yet, or none at all, such as when its '
          'child is inside an *ngIf that is false, and reading a "late" '
          'field before it is set throws. Declare a single-child query '
          'nullable, such as "HTMLElement?", and give a list query an '
          'initial value, such as "List<HTMLElement> items = [];".',
        ),
      );
    }
  }

  /// Attempts to return a valid setter for [element].
  ///
  /// May return null if no setter corresponds to [element], or the [element]
  /// itself is invalid (e.g. a setter without parameters or a body).
  PropertyAccessorElement? _setterFor(Element element) {
    final dclass = _directiveClassElement!;
    // Resolves specified generic type parameters.
    final setter = dclass.thisType.lookUpSetter(
      element.displayName,
      dclass.library,
    )!;
    if (setter.formalParameters.isEmpty) {
      CompileContext.current.reportAndRecover(
        BuildError.forElement(
          element,
          'Invalid setter, please check build log for syntax errors.',
        ),
      );
      return null;
    }
    return setter;
  }

  List<CompileTokenMetadata> _getSelectors(
    AnnotationInformation annotationInfo,
  ) {
    var value = annotationInfo.constantValue;
    var selector = getField(value, 'selector');
    if (isNull(selector)) {
      _exceptionHandler.handle(
        ErrorMessageForAnnotation(
          annotationInfo,
          'Missing selector argument for "@${value!.type!.getDisplayString()}"',
        ),
      );
      return [];
    }
    var selectorString = selector?.toStringValue();
    if (selectorString != null) {
      return selectorString
          .split(',')
          .map((s) => CompileTokenMetadata(value: s))
          .toList();
    }
    // Un-erased, as for `read:` below: a query selector is matched by identity
    // against what the element publishes, and the erased `toTypeValue()` would
    // report `package:web`'s extension types as `dart:_interceptors`' `JSObject`
    // -- which matches nothing, and drags a private SDK library into the
    // generated template. See [unerasedTypeValueOf].
    var selectorType = unerasedTypeValueOf(selector!) ?? selector.toTypeValue();
    if (selectorType == null) {
      // NOTE(deboer): This code is untested and probably unreachable.
      _exceptionHandler.handle(
        ErrorMessageForAnnotation(
          annotationInfo,
          'Only a value of `String` or `Type` for "@${value!.type!.getDisplayString()}" is '
          'supported',
        ),
      );
      return [];
    }
    return [
      CompileTokenMetadata(
        identifier: CompileIdentifierMetadata(
          name: _typeName(selectorType),
          moduleUrl: moduleUrl(selectorType.element!),
        ),
      ),
    ];
  }

  /// The name of the class of [type] in a query, which matches the tokens of
  /// the directives of that class.
  ///
  /// Not its display string: the analyzer displays a type literal of a generic
  /// class, such as `GenericComponent`, with its type arguments instantiated to
  /// bounds (`GenericComponent<dynamic>`), which matches no directive.
  static String _typeName(DartType type) =>
      type.element?.name ?? type.getDisplayString();

  static final _coreIterable = TypeChecker.fromUrl('dart:core#Iterable');
  static final _htmlElement = TypeChecker.fromUrl('dart:html#Element');

  CompileQueryMetadata _getQuery(
    AnnotationInformation annotationInfo,
    String propertyName,
    DartType? propertyType,
  ) {
    final value = annotationInfo.constantValue;
    // Un-erased: `read:` is matched by identity against the tokens an element
    // publishes, which include `package:web`'s `Element` and `HTMLElement`.
    // Those are extension types, so the erased `toTypeValue()` yields `JSObject`
    // from `dart:_interceptors`, which matches nothing and silently drops the
    // query. See [unerasedTypeValueOf].
    final readField = getField(value, 'read');
    final readType = readField == null
        ? null
        : unerasedTypeValueOf(readField) ?? readField.toTypeValue();
    CompileTokenMetadata? readMetadata;

    if (readType != null) {
      readMetadata = CompileTokenMetadata(
        identifier: CompileIdentifierMetadata(
          name: _typeName(readType),
          moduleUrl: moduleUrl(readType.element!),
        ),
      );
    }

    return CompileQueryMetadata(
      selectors: _getSelectors(annotationInfo),
      descendants: coerceBool(value, 'descendants', defaultTo: false),
      first: coerceBool(value, 'first', defaultTo: false),
      propertyName: propertyName,
      isElementType:
          propertyType!.element != null &&
              _htmlElement.isAssignableFromType(propertyType) ||
          // A bit imprecise, but this will cover 'Iterable' and 'List'.
          _coreIterable.isAssignableFromType(propertyType) &&
              propertyType is ParameterizedType &&
              _htmlElement.isAssignableFromType(
                propertyType.typeArguments.first,
              ),
      read: readMetadata,
    );
  }

  void _addHostBinding(Element element, DartObject value) {
    final property = coerceString(
      value,
      'hostPropertyName',
      defaultTo: element.name,
    )!;
    // Allows using static members for @HostBinding. For example:
    //
    // class Foo {
    //   @HostBinding('title')
    //   static const title = 'Hello';
    // }
    var bindTo = ast.PropertyRead(ast.ImplicitReceiver(), element.name!);
    if (element is PropertyAccessorElement && element.isStatic ||
        element is FieldElement && element.isStatic) {
      if (element.enclosingElement != _directiveClassElement) {
        // We do not want to inherit static members.
        return;
      }
      var classId = CompileIdentifierMetadata(
        name: _directiveClassElement!.displayName,
        moduleUrl: moduleUrl(_directiveClassElement!.library),
        analyzedClass: AnalyzedClass(_directiveClassElement!),
      );
      bindTo = ast.PropertyRead(ast.StaticRead(classId), element.name!);
    }
    _hostBindings[property] = bindTo;
  }

  void _addHostListener(MethodElement element, DartObject value) {
    var eventName = coerceString(value, 'eventName')!;
    var methodName = element.name;
    var methodArgs = coerceStringList(value, 'args');
    if (methodArgs.isEmpty && element.formalParameters.length == 1) {
      // Infer $event.
      methodArgs = const [r'$event'];
    }
    _hostListeners[eventName] = '$methodName(${methodArgs.join(', ')})';
    _warnOnEventMemberRead(element, methodArgs);
  }

  /// Whether the output [element] is a `Stream` of JavaScript objects, such as
  /// the `UIEvent` of `package:web`, whose members cannot be read dynamically
  /// in a release build (dart2js).
  ///
  /// A `Stream` of a type parameter, `dynamic` or `Object` may emit Dart
  /// objects, so it is not one.
  static bool _emitsJsObjects(Element element) {
    final type = switch (element) {
      FieldElement() => element.type,
      GetterElement() => element.returnType,
      _ => null,
    };
    if (type is! InterfaceType) return false;
    final streamElement = element.library!.typeProvider.streamElement;
    final eventType = type.asInstanceOf(streamElement)?.typeArguments.single;
    if (eventType is! InterfaceType) return false;
    bool isJsAny(InterfaceType type) =>
        type.element.name == 'JSAny' &&
        type.element.library.uri.toString() == 'dart:js_interop';
    return isJsAny(eventType) || eventType.element.allSupertypes.any(isJsAny);
  }

  /// Warns if an argument of the `@HostListener` on [element] uses a member of
  /// `$event`, which is a DOM event.
  ///
  /// This is checked once, in the library that declares [element], rather
  /// than for each element that the directive matches.
  void _warnOnEventMemberRead(MethodElement element, List<String> args) {
    if (element.library != _library.element) return;
    if (!_checkedHostListeners.add(element)) return;
    for (final arg in args) {
      String? member;
      try {
        member = findEventMember(
          _expressionParser.parseAction(arg, '', const []).ast,
        );
      } on ParseException {
        // Reported when the host listener is bound.
        continue;
      }
      if (member != null) {
        log.warning(
          BuildError.forElement(element, eventMemberWarning(member)).toString(),
        );
        return;
      }
    }
  }

  static final _expressionParser = ExpressionParser();

  /// Adds a property binding for [element] to [bindings].
  ///
  /// The property binding maps [element]'s display name to a binding name. By
  /// default, [element]'s name is used as the binding name. However, if
  /// [annotation] has a `bindingPropertyName` field, its value is used instead.
  ///
  /// Property bindings are immutable by default, to prevent derived classes
  /// from overriding inherited binding names. The optional [immutableBindings]
  /// may be provided to restrict a different set of property bindings than
  /// [bindings].
  void _addPropertyBindingTo(
    Map<String, String> bindings,
    ElementAnnotation annotation,
    Element element, {
    Map<String, String>? immutableBindings,
  }) {
    final value = annotation.computeConstantValue();
    final propertyName = element.displayName;
    final bindingName = coerceString(
      value,
      'bindingPropertyName',
      defaultTo: propertyName,
    )!;
    _prohibitBindingChange(
      element.enclosingElement as InterfaceElement?,
      propertyName,
      bindingName,
      immutableBindings ?? bindings,
    );
    bindings[propertyName] = bindingName;
  }

  /// Collects inheritable metadata declared on [element].
  void _collectInheritableMetadataOn(InterfaceElement element) {
    // Skip 'Object' since it can't have metadata and we only want to record
    // whether a user type implements 'noSuchMethod'.
    if (element is ClassElement && element.isDartCoreObject) return;

    // Skip checking for noSuchMethod for opted-in libraries.
    if (!CompileContext.current.emitNullSafeCode &&
        element.getMethod('noSuchMethod') != null) {
      _implementsNoSuchMethod = true;
    }

    // Collect metadata from field and property accessor annotations.
    element.visitChildren(this);

    // Merge field and setter inputs, so that a derived field input binding is
    // not overridden by an inherited setter input.
    _inputs
      ..addAll(_fieldInputs)
      ..addAll(_setterInputs);
    _fieldInputs.clear();
    _setterInputs.clear();
  }

  /// Collects inheritable metadata from [element] and its supertypes.
  void _collectInheritableMetadata(ClassElement element) {
    // Reverse supertypes to traverse inheritance hierarchy from top to bottom
    // so that derived bindings overwrite their inherited definition.
    for (var type in element.allSupertypes.reversed) {
      _collectInheritableMetadataOn(type.element);
    }
    _collectInheritableMetadataOn(element);
  }

  CompileDirectiveMetadata? _createCompileDirectiveMetadata(
    AnnotationInformation<ClassElement> directiveInfo,
    AnnotationInformation<ClassElement>? linkInfo,
  ) {
    final element = directiveInfo.element;

    _directiveClassElement = element;
    DirectiveVisitor(
      onHostBinding: _addHostBinding,
      onHostListener: _addHostListener,
    ).visitDirective(element.firstFragment);
    _collectInheritableMetadata(element);
    final isComponent = directiveInfo.isComponent;
    final annotationValue = directiveInfo.constantValue;

    if (directiveInfo.hasErrors) {
      _exceptionHandler.handle(
        KelicapAnalysisError(
          directiveInfo.constantEvaluationErrors,
          directiveInfo,
        ),
      );
      return null;
    }

    // Some directives won't have templates but the template parser is going to
    // assume they have at least defaults.
    var componentType = element.accept(
      CompileTypeMetadataVisitor(_library, directiveInfo, _exceptionHandler),
    )!;

    final template = isComponent
        ? _createTemplateMetadata(directiveInfo, componentType)
        : CompileTemplateMetadata();

    // _createTemplateMetadata failed to create the metadata.
    if (template == null) return null;

    final analyzedClass = AnalyzedClass(
      element,
      isMockLike: _implementsNoSuchMethod,
    );
    final lifecycleHooks = extractLifecycleHooks(element);
    _validateLifecycleHooks(lifecycleHooks, element, isComponent);

    final selector = coerceString(annotationValue, 'selector');
    if (selector == null || selector.isEmpty) {
      _exceptionHandler.handle(
        ErrorMessageForAnnotation(
          directiveInfo,
          'Selector is required, got "$selector"',
        ),
      );
    }

    var changeDetection = _changeDetection(element, annotationValue);

    // TODO(b/198420237): remove this explicit `bool` type when no longer needed
    // to work around https://github.com/dart-lang/language/issues/1785
    final bool isChangeDetectionLink = // ignore: omit_local_variable_types
        linkInfo != null;
    if (isChangeDetectionLink &&
        !(isComponent && changeDetection == ChangeDetectionStrategy.onPush)) {
      _exceptionHandler.handle(
        ErrorMessageForAnnotation(
          linkInfo,
          'Only supported on components that use "OnPush" change detection',
        ),
      );
    }

    return CompileDirectiveMetadata(
      type: componentType,
      originType: componentType,
      metadataType: isComponent
          ? CompileDirectiveMetadataType.component
          : CompileDirectiveMetadataType.directive,
      selector: coerceString(annotationValue, 'selector'),
      exportAs: coerceString(annotationValue, 'exportAs'),
      changeDetection: changeDetection,
      inputs: _inputs,
      inputTypes: _inputTypes,
      nonNullableInputs: _nonNullableInputs,
      outputs: _outputs,
      jsEventOutputs: _jsEventOutputs,
      hostBindings: _hostBindings,
      hostListeners: _hostListeners,
      analyzedClass: analyzedClass,
      lifecycleHooks: lifecycleHooks,
      providers: _extractProviders(directiveInfo, 'providers'),
      viewProviders: _extractProviders(directiveInfo, 'viewProviders'),
      exports: _extractExports(directiveInfo),
      queries: _queries,
      viewQueries: _viewQueries,
      template: template,
      visibility: coerceEnum(
        annotationValue,
        _visibilityProperty,
        Visibility.values,
        defaultTo: Visibility.local,
      ),
      isChangeDetectionLink: isChangeDetectionLink,
    );
  }

  void _validateLifecycleHooks(
    List<LifecycleHooks> lifecycleHooks,
    ClassElement element,
    bool isComp,
  ) {
    if (lifecycleHooks.contains(LifecycleHooks.doCheck)) {
      final ngDoCheck =
          element.getMethod('ngDoCheck') ??
          element.lookUpInheritedMethod(
            methodName: 'ngDoCheck',
            library: element.library,
          );
      if (ngDoCheck != null && ngDoCheck.firstFragment.isAsynchronous) {
        CompileContext.current.reportAndRecover(
          BuildError.forElement(
            ngDoCheck,
            'ngDoCheck should not be "async". The "ngDoCheck" lifecycle event '
            'must be strictly synchronous, and should not invoke any methods '
            '(or getters/setters) that directly run asynchronous code (such as '
            'microtasks, timers).',
          ),
        );
      }
    }
  }

  CompileTemplateMetadata? _createTemplateMetadata(
    AnnotationInformation annotationInfo,
    CompileTypeMetadata? componentType,
  ) {
    final component = annotationInfo.constantValue;
    var template = component;
    var templateContent = coerceString(template, 'template');
    var templateUrl = coerceString(template, 'templateUrl');
    if (templateContent != null && templateUrl != null) {
      _exceptionHandler.handle(
        ErrorMessageForAnnotation(
          annotationInfo,
          'Cannot supply both "template" and "templateUrl" for an @Component',
        ),
      );
      return null;
    }
    // Verify that templateUrl can be parsed.
    if (templateUrl != null) {
      try {
        Uri.parse(templateUrl);
      } on FormatException catch (formatException) {
        _exceptionHandler.handle(
          ErrorMessageForAnnotation(
            annotationInfo,
            '@Component.templateUrl is not a valid URI. '
            'Parsing produced an error: ${formatException.message}',
          ),
        );
        return null;
      }
    }
    final styleUrls = coerceStringList(template, 'styleUrls');
    for (final styleUrl in styleUrls) {
      if (!p.extension(styleUrl).endsWith('.css')) {
        _exceptionHandler.handle(
          ErrorMessageForAnnotation(
            annotationInfo,
            'Unsupported extension in styleUrls: "$styleUrl". Only ".css" is supported',
          ),
        );
      }
    }
    return CompileTemplateMetadata(
      encapsulation: _encapsulation(template),
      template: templateContent,
      templateUrl: templateUrl,
      templateOffset: _templateOffsetForAnnotation(annotationInfo),
      styles: coerceStringList(template, 'styles'),
      styleUrls: coerceStringList(template, 'styleUrls'),
      preserveWhitespace: coerceBool(
        component,
        'preserveWhitespace',
        defaultTo: false,
      ),
    );
  }

  int _templateOffsetForAnnotation(AnnotationInformation annotationInfo) {
    var templateExpression =
        (annotationInfo.annotation as ElementAnnotationImpl)
                .annotationAst
                .arguments
                ?.arguments
                .firstWhereOrNull(
                  (Argument argument) =>
                      argument is NamedArgument &&
                      // `lexeme` -- see the note in `_extractExports`.
                      argument.name.lexeme == 'template',
                )
            as NamedArgument?;
    if (templateExpression != null) {
      if (templateExpression.argumentExpression is SingleStringLiteral) {
        return (templateExpression.argumentExpression as SingleStringLiteral)
            .contentsOffset;
      }
      if (templateExpression.argumentExpression is AdjacentStrings) {
        var offset =
            (templateExpression.argumentExpression as AdjacentStrings).offset;
        return offset;
      }
    }
    return 0;
  }

  ViewEncapsulation _encapsulation(DartObject? value) => coerceEnum(
    value,
    'encapsulation',
    ViewEncapsulation.values,
    defaultTo: ViewEncapsulation.emulated,
  );

  ChangeDetectionStrategy _changeDetection(
    ClassElement clazz,
    DartObject? value,
  ) {
    return coerceEnum(
      value,
      'changeDetection',
      ChangeDetectionStrategy.values,
      defaultTo: ChangeDetectionStrategy.checkAlways,
    );
  }

  List<CompileProviderMetadata> _extractProviders(
    AnnotationInformation annotationInfo,
    String providerField,
  ) => visitAll(
    const ModuleReader().extractProviderObjects(
      getField(annotationInfo.constantValue, providerField),
    ),
    CompileTypeMetadataVisitor(
      _library,
      annotationInfo,
      _exceptionHandler,
    ).createProviderMetadata,
  );

  List<CompileIdentifierMetadata> _extractExports(
    AnnotationInformation<ClassElement> annotationInfo,
  ) {
    final annotation = annotationInfo.annotation as ElementAnnotationImpl;
    final element = annotationInfo.element;
    var exports = <CompileIdentifierMetadata>[];

    // There is an implicit "export" for the directive class itself
    exports.add(
      CompileIdentifierMetadata(
        name: element.displayName,
        moduleUrl: moduleUrl(element.library),
        analyzedClass: AnalyzedClass(element),
      ),
    );

    var arguments = annotation.annotationAst.arguments!.arguments;
    var exportsArg = arguments.whereType<NamedArgument>().firstWhereOrNull(
      // `lexeme`, not `stringValue`: `NamedArgument.name` is a `Token`, and
      // `Token.stringValue` is the token *type's* canonical lexeme -- null for
      // identifier tokens by design. `stringValue` type-checks here but never
      // matches, so every `exports:` entry was silently dropped and templates
      // fell back to resolving the name against the component instance.
      (arg) => arg.name.lexeme == 'exports',
    );
    if (exportsArg == null || exportsArg.argumentExpression is! ListLiteral) {
      return exports;
    }

    var staticNames = (exportsArg.argumentExpression as ListLiteral).elements;

    final unresolvedExports = <AstNode>[];
    for (var staticName in staticNames) {
      String name;
      String? prefix;
      Element? staticElement;

      if (staticName is TypeLiteral) {
        // A bare type name in an expression position resolves to a
        // `TypeLiteral` wrapping a `NamedType`, not to a `SimpleIdentifier`, so
        // `exports: [SomeClass]` lands here. Enums and classes are the common
        // case; the `Identifier` branch below still covers exported top-level
        // functions and constants.
        final namedType = staticName.type;
        name = namedType.name.lexeme;
        final importPrefix = namedType.importPrefix;
        if (importPrefix != null) {
          // We only allow prefixed identifiers to have library prefixes.
          if (importPrefix.element is! PrefixElement) {
            _exceptionHandler.handle(
              ErrorMessageForAnnotation(
                annotationInfo,
                'Item $staticName in the "exports" field must be either a '
                'simple identifier or an identifier with a library prefix',
              ),
            );
            return exports;
          }
          prefix = importPrefix.name.lexeme;
        }
        staticElement = namedType.element;
      } else if (staticName is Identifier) {
        if (staticName is PrefixedIdentifier) {
          // We only allow prefixed identifiers to have library prefixes.
          if (staticName.prefix.element is! PrefixElement) {
            _exceptionHandler.handle(
              ErrorMessageForAnnotation(
                annotationInfo,
                'Item $staticName in the "exports" field must be either a '
                'simple identifier or an identifier with a library prefix',
              ),
            );
            return exports;
          }
          name = staticName.identifier.name;
          prefix = staticName.prefix.name;
        } else {
          name = staticName.name;
        }
        staticElement = staticName.element;
      } else {
        _exceptionHandler.handle(
          ErrorMessageForAnnotation(
            annotationInfo,
            'Item $staticName in the "exports" field must be an identifier',
          ),
        );
        return exports;
      }

      AnalyzedClass? analyzedClass;
      if (staticElement is ClassElement) {
        analyzedClass = AnalyzedClass(staticElement);
      } else if (staticElement == null) {
        unresolvedExports.add(staticName);
        continue;
      }

      // TODO(het): Also store the `DartType` since we know it statically.
      exports.add(
        CompileIdentifierMetadata(
          name: name,
          prefix: prefix,
          moduleUrl: moduleUrl(staticElement!.library!),
          analyzedClass: analyzedClass,
        ),
      );
    }
    if (unresolvedExports.isNotEmpty) {
      _exceptionHandler.handle(
        UnresolvedExpressionError(
          unresolvedExports,
          _directiveClassElement!,
          annotation.libraryFragment,
        ),
      );
    }
    return exports;
  }
}

/// Ensures that all entries in [directiveTypes] match an entry in [directives].
void _errorOnUnusedDirectiveTypes(
  ClassElement element,
  List<CompileDirectiveMetadata?> directives,
  List<CompileTypedMetadata> directiveTypes,
  ComponentVisitorExceptionHandler exceptionHandler,
) {
  if (directiveTypes.isEmpty) return;

  // Creates a unique key given a module URL and symbol name.
  String key(String? moduleUrl, String name) => '$moduleUrl#$name';

  // The set of directives declared for use.
  var used = directives.map((d) => key(d!.type.moduleUrl, d.type.name)).toSet();

  // Throw if the user attempts to type any directives that aren't used.
  for (var directiveType in directiveTypes) {
    var typed = key(directiveType.moduleUrl, directiveType.name);
    if (!used.contains(typed)) {
      exceptionHandler.handle(UnusedDirectiveTypeError(element, directiveType));
    }
  }
}

void _prohibitBindingChange(
  InterfaceElement? element,
  String propertyName,
  String? bindingName,
  Map<String, String?> bindings,
) {
  if (bindings.containsKey(propertyName) &&
      bindings[propertyName] != bindingName) {
    log.severe(
      "'${element!.displayName}' overwrites the binding name of property "
      "'$propertyName' from '${bindings[propertyName]}' to '$bindingName'.",
    );
  }
}
