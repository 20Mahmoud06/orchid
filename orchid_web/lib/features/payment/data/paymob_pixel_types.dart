typedef PaymobPixelReadyCallback = void Function();

typedef PaymobPixelValidationCallback = void Function(bool isValid);

typedef PaymobPixelPaymentCompleteCallback = void Function();

typedef PaymobPixelFailureCallback = void Function(String message);
