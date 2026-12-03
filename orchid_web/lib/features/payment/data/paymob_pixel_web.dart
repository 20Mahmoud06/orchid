import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

import 'paymob_pixel_types.dart';

/// Paymob's self-contained Pixel bundle. Pinning the version keeps a payment
/// page from changing underneath the checkout without a code review.
const String _pixelScriptUrl =
    'https://cdn.jsdelivr.net/npm/paymob-pixel@1.2.10/main.js';
const String _pixelScriptId = 'paymob-pixel-sdk';
const String _pixelFailureMessage = 'The secure card form could not be loaded.';

Future<void>? _scriptFuture;

/// Loads the Pixel bundle once per browser page. A failed load is retryable so
/// the caller can offer the hosted checkout without creating a new intention.
Future<void> _ensurePixelScriptLoaded() async {
  if (globalContext.has('Pixel')) return;

  final existing = _scriptFuture;
  if (existing != null) {
    try {
      await existing;
    } catch (_) {
      _scriptFuture = null;
      rethrow;
    }
    return;
  }

  final future = _loadPixelScript();
  _scriptFuture = future;
  try {
    await future;
  } catch (_) {
    _scriptFuture = null;
    rethrow;
  }
}

Future<void> _loadPixelScript() async {
  if (globalContext.has('Pixel')) return;

  // A previous attempt may have left a broken tag behind. Remove it so the
  // browser fetches the module again instead of reusing a failed script.
  web.document.getElementById(_pixelScriptId)?.remove();

  final script = web.HTMLScriptElement()
    ..id = _pixelScriptId
    ..type = 'module'
    ..src = _pixelScriptUrl;

  final completer = Completer<void>();
  final timer = Timer(const Duration(seconds: 15), () {
    if (!completer.isCompleted) {
      completer.completeError(StateError('Paymob Pixel script timed out.'));
    }
  });

  void finish() => timer.cancel();

  script.addEventListener(
    'load',
    ((web.Event event) {
      finish();
      if (!completer.isCompleted) completer.complete();
    }).toJS,
  );
  script.addEventListener(
    'error',
    ((web.Event event) {
      finish();
      if (!completer.isCompleted) {
        completer.completeError(
          StateError('Paymob Pixel script failed to load.'),
        );
      }
    }).toJS,
  );

  final head = web.document.head;
  if (head == null) {
    finish();
    throw StateError('The document head is unavailable.');
  }
  head.append(script);

  try {
    await completer.future;
  } catch (_) {
    script.remove();
    rethrow;
  }

  if (!globalContext.has('Pixel')) {
    script.remove();
    throw StateError('Paymob Pixel did not initialize.');
  }
}

/// The secure card form. Paymob renders the fields inside a shadow root owned
/// by the SDK; no card value is ever read by Dart or sent to Orchid.
class PaymobPixelView extends StatefulWidget {
  const PaymobPixelView({
    super.key,
    required this.publicKey,
    required this.clientSecret,
    required this.onReady,
    required this.onCardValidationChanged,
    required this.onPaymentComplete,
    required this.onInitializationFailed,
  });

  final String publicKey;
  final String clientSecret;
  final PaymobPixelReadyCallback onReady;
  final PaymobPixelValidationCallback onCardValidationChanged;
  final PaymobPixelPaymentCompleteCallback onPaymentComplete;
  final PaymobPixelFailureCallback onInitializationFailed;

  @override
  State<PaymobPixelView> createState() => _PaymobPixelViewState();
}

class _PaymobPixelViewState extends State<PaymobPixelView> {
  static int _nextViewId = 0;

  late final String _elementId;
  late final String _viewType;
  late final web.HTMLDivElement _element;
  Timer? _initializationTimeout;
  bool _failed = false;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    final id = _nextViewId++;
    final unique = DateTime.now().microsecondsSinceEpoch;
    _elementId = 'paymob-pixel-$id-$unique';
    _viewType = 'paymob-pixel-view-$id-$unique';

    _element = web.HTMLDivElement()
      ..id = _elementId
      ..style.width = '100%'
      ..style.height = '100%'
      ..style.boxSizing = 'border-box';

    ui_web.platformViewRegistry.registerViewFactory(
      _viewType,
      (int viewId) => _element,
    );

    _initializationTimeout = Timer(const Duration(seconds: 20), () {
      _fail('The secure card form took too long to load.');
    });

    // The platform view must be attached to the document before Pixel looks up
    // its container by id, so wait for the first frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => _initialize());
  }

  Future<void> _initialize() async {
    if (!mounted || _disposed) return;
    try {
      await _ensurePixelScriptLoaded();
      if (!mounted || _disposed) return;

      await _waitForContainer();
      if (!mounted || _disposed) return;

      final pixel = globalContext['Pixel'] as JSFunction?;
      if (pixel == null) {
        throw StateError('Paymob Pixel is unavailable.');
      }

      pixel.callAsConstructor<JSObject>(_buildOptions());
      if (!mounted || _disposed) return;

      _initializationTimeout?.cancel();
      widget.onReady();
    } catch (_) {
      _fail(_pixelFailureMessage);
    }
  }

  Future<void> _waitForContainer() async {
    for (var attempt = 0; attempt < 20; attempt++) {
      if (web.document.getElementById(_elementId) != null) return;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      if (!mounted || _disposed) return;
    }
    throw StateError('Paymob Pixel container is unavailable.');
  }

  void _fail(String message) {
    if (_failed || _disposed || !mounted) return;
    _failed = true;
    _initializationTimeout?.cancel();
    widget.onInitializationFailed(message);
  }

  JSObject _buildOptions() {
    final labelText = JSObject()
      ..['cardLabel'] = 'Card details'.toJS
      ..['savedCardsLabel'] = 'Saved cards'.toJS
      ..['saveCardConsentLabel'] = 'Save this card'.toJS
      ..['cardEndingLabel'] = 'ending in'.toJS;

    final placeholderText = JSObject()
      ..['holderName'] = 'Name as shown on card'.toJS
      ..['cardNumber'] = 'Card number'.toJS
      ..['expiryDate'] = 'MM / YY'.toJS
      ..['securityCode'] = 'CVV'.toJS;

    final customStyle = JSObject()
      ..['Font_Family'] = 'Goudy Old Style, Inria Serif, Georgia, serif'.toJS
      ..['Font_Size_Label'] = '14'.toJS
      ..['Font_Size_Input_Fields'] = '15'.toJS
      ..['Font_Weight_Label'] = 600.toJS
      ..['Font_Weight_Input_Fields'] = 400.toJS
      ..['Color_Container'] = '#FFFFFF'.toJS
      ..['Color_Border_Input_Fields'] = '#F0A9C2'.toJS
      ..['Color_Border_Payment_Button'] = '#0F570C'.toJS
      ..['Radius_Border'] = '14'.toJS
      ..['Color_Disabled'] = '#E6CFD7'.toJS
      ..['Color_Error'] = '#D32F2F'.toJS
      ..['Color_Primary'] = '#0F570C'.toJS
      ..['Color_Input_Fields'] = '#F9EFF6'.toJS
      ..['Text_Color_For_Label'] = '#1B4403'.toJS
      ..['Text_Color_For_Payment_Button'] = '#FFFFFF'.toJS
      ..['Text_Color_For_Input_Fields'] = '#575356'.toJS
      ..['Color_For_Text_Placeholder'] = '#9E8E8C'.toJS
      ..['Width_of_Container'] = '100%'.toJS
      // Pixel maps this to the card input height (not outer padding).
      ..['Vertical_Padding'] = '48'.toJS
      ..['Vertical_Spacing_between_components'] = '14'.toJS
      ..['Container_Padding'] = '0'.toJS
      ..['HideCardLabel'] = true.toJS
      ..['Label_Text'] = labelText
      ..['Placeholder_Text'] = placeholderText;

    return JSObject()
      ..['publicKey'] = widget.publicKey.toJS
      ..['clientSecret'] = widget.clientSecret.toJS
      ..['paymentMethods'] = <JSString>['card'.toJS].toJS
      ..['elementId'] = _elementId.toJS
      ..['disablePay'] = true.toJS
      ..['showSaveCard'] = false.toJS
      ..['forceSaveCard'] = false.toJS
      ..['cardValidationChanged'] = ((JSBoolean isValid) {
        if (!mounted || _disposed) return;
        widget.onCardValidationChanged(isValid.toDart);
      }).toJS
      ..['afterPaymentComplete'] = ((JSAny? response) {
        if (!mounted || _disposed) return;
        // Only asks Orchid to re-read the backend. It never confirms payment.
        widget.onPaymentComplete();
      }).toJS
      ..['customStyle'] = customStyle;
  }

  @override
  void dispose() {
    _disposed = true;
    _initializationTimeout?.cancel();
    _element.remove();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HtmlElementView(viewType: _viewType);
  }
}

/// Fires Paymob's official custom-button event. Returns false only when the
/// browser rejects the event; the caller can then offer the hosted fallback.
bool payWithPaymobPixel() {
  try {
    web.window.dispatchEvent(web.Event('payFromOutside'));
    return true;
  } catch (_) {
    return false;
  }
}
