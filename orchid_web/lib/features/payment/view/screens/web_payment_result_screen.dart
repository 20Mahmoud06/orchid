import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../features/order/cubit/orders_cubit.dart';
import '../../data/paymob_payment_repository.dart';
import '../../models/paymob_payment.dart';
import '../widgets/web_payment_result_state.dart';
export '../widgets/web_payment_result_state.dart';
import '../widgets/web_payment_result_content.dart';

/// Dedicated, responsive Web-only payment return and reconciliation screen.
///
/// Handles provider returns that route here from Paymob Card or Kashier Wallet.
/// It NEVER trusts query parameters (e.g. `?success=true`) as proof of payment;
/// instead, it looks up the authoritative state in Supabase (`orders` +
/// `payment_attempts`) and polls automatically while the webhook is processing.
class WebPaymentResultScreen extends StatefulWidget {
  const WebPaymentResultScreen({
    super.key,
    this.orderId,
    this.attemptId,
    this.repository,
    this.ownerIsActive,
  });

  final String? orderId;
  final String? attemptId;
  final PaymobPaymentRepository? repository;
  final bool Function()? ownerIsActive;

  @override
  State<WebPaymentResultScreen> createState() => _WebPaymentResultScreenState();
}

class _WebPaymentResultScreenState extends State<WebPaymentResultScreen>
    with WidgetsBindingObserver {
  static const Duration _minimumConfirmedDisplayDuration = Duration(seconds: 3);

  late final PaymobPaymentRepository _repository;
  String? _resolvedOrderId;
  String? _resolvedAttemptId;
  String? _ownerId;
  bool _ownerChanged = false;
  StreamSubscription<AuthState>? _authSubscription;

  WebPaymentResultState _state = WebPaymentResultState.loading;
  PaymentSnapshot? _snapshot;
  String? _errorMessage;

  Timer? _pollTimer;
  Timer? _confirmationTimer;
  DateTime? _pollDeadline;
  bool _isChecking = false;
  bool _navigatedToConfirmation = false;
  bool _confirmationDelayStarted = false;

  void _openConfirmation(PaymentSnapshot snapshot) {
    if (!mounted ||
        _navigatedToConfirmation ||
        _confirmationDelayStarted ||
        !_ownerStillActive) {
      return;
    }

    final orderId = snapshot.orderId;
    final orderCode = snapshot.orderCode?.trim();

    if (orderId == null ||
        orderId.isEmpty ||
        orderCode == null ||
        orderCode.isEmpty) {
      return;
    }

    _confirmationDelayStarted = true;
    _stopPolling();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _navigatedToConfirmation || !_ownerStillActive) return;
      _confirmationTimer = Timer(_minimumConfirmedDisplayDuration, () {
        _confirmationTimer = null;
        _navigateToConfirmation(snapshot, orderCode);
      });
    });
  }

  void _navigateToConfirmation(PaymentSnapshot snapshot, String orderCode) {
    if (!mounted || _navigatedToConfirmation || !_ownerStillActive) return;

    _navigatedToConfirmation = true;

    CheckoutCubit.instance.restoreConfirmedOrder(
      orderId: snapshot.orderId!,
      orderCode: orderCode,
      ownerId: _ownerId,
    );

    unawaited(OrdersCubit.instance.load(force: true));

    if (!_ownerStillActive) return;
    Navigator.of(context).pushNamedAndRemoveUntil(
      AppRoutes.confirm,
      (_) => false,
      arguments: orderCode,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _repository = widget.repository ?? const PaymobPaymentRepository();
    _ownerId = Supabase.instance.client.auth.currentUser?.id;
    if (widget.repository == null && widget.ownerIsActive == null) {
      _authSubscription = Supabase.instance.client.auth.onAuthStateChange
          .listen((event) {
            if (event.session?.user.id == _ownerId) return;
            _ownerChanged = true;
            _stopPolling();
            _confirmationTimer?.cancel();
            _confirmationTimer = null;
            if (mounted) setState(() {});
          });
    }
    _determineIdentifiers();
    WidgetsBinding.instance.addPostFrameCallback((_) => _checkStatus());
  }

  @override
  void dispose() {
    _stopPolling();
    _confirmationTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_authSubscription?.cancel());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        (_state == WebPaymentResultState.pending ||
            _state == WebPaymentResultState.loading)) {
      _checkStatus();
    }
  }

  void _determineIdentifiers() {
    String? orderId = widget.orderId?.trim();
    if (orderId != null && orderId.isEmpty) orderId = null;

    String? attemptId = widget.attemptId?.trim();
    if (attemptId != null && attemptId.isEmpty) attemptId = null;

    if (orderId == null || attemptId == null) {
      try {
        final uri = Uri.base;
        orderId ??=
            uri.queryParameters['order_id'] ??
            uri.queryParameters['orderCode'] ??
            uri.queryParameters['order'] ??
            uri.queryParameters['id'];
        attemptId ??=
            uri.queryParameters['merchant_order_id'] ??
            uri.queryParameters['merchantOrderId'] ??
            uri.queryParameters['orderReference'];

        if (uri.fragment.isNotEmpty) {
          final fragUri = Uri.tryParse(uri.fragment);
          if (fragUri != null) {
            orderId ??=
                fragUri.queryParameters['order_id'] ??
                fragUri.queryParameters['orderCode'] ??
                fragUri.queryParameters['order'] ??
                fragUri.queryParameters['id'];
            attemptId ??=
                fragUri.queryParameters['merchant_order_id'] ??
                fragUri.queryParameters['merchantOrderId'] ??
                fragUri.queryParameters['orderReference'];
          }
        }
      } catch (_) {
        // In non-web test harness Uri.base may behave differently
      }
    }

    orderId = orderId?.trim();
    if (orderId != null && orderId.isEmpty) orderId = null;
    attemptId = attemptId?.trim();
    if (attemptId != null && attemptId.isEmpty) attemptId = null;

    // Fallback to recent checkout state if neither was found
    if (orderId == null && attemptId == null) {
      final lastId = CheckoutCubit.instance.lastOrderId;
      if (lastId != null && lastId.trim().isNotEmpty) {
        orderId = lastId.trim();
      } else {
        final lastCode = CheckoutCubit.instance.lastOrderCode;
        if (lastCode != null && lastCode.trim().isNotEmpty) {
          orderId = lastCode.trim();
        }
      }
    }

    _resolvedOrderId = orderId ?? attemptId;
    _resolvedAttemptId = attemptId;
  }

  void _beginPolling() {
    _pollTimer?.cancel();
    _pollDeadline = DateTime.now().add(const Duration(minutes: 5));
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) {
      final deadline = _pollDeadline;
      if (deadline != null && DateTime.now().isAfter(deadline)) {
        _stopPolling();
        if (mounted && _state == WebPaymentResultState.pending) {
          setState(() {
            _errorMessage =
                'Payment verification timed out. Please check your order history.';
          });
        }
        return;
      }
      _checkStatus(isPolling: true);
    });
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _checkStatus({bool isPolling = false}) async {
    if (!_ownerStillActive) return;
    final id = _resolvedOrderId;
    if (id == null || id.isEmpty) {
      if (mounted) {
        setState(() {
          _state = WebPaymentResultState.notFound;
          _errorMessage =
              'No order reference was provided. Please check your order history.';
        });
      }
      return;
    }

    if (_isChecking) return;
    _isChecking = true;

    if (!isPolling && mounted) {
      setState(() {
        _state = WebPaymentResultState.loading;
        _errorMessage = null;
      });
    }

    try {
      final snapshot = await _repository.fetchStatus(id);
      if (!mounted || !_ownerStillActive) return;

      // Fail-closed conflict detection: if both order and attempt references were
      // specified in the redirect and the attempt does not belong to this order,
      // never silently display or confirm an unrelated order.
      if (_resolvedAttemptId != null &&
          !snapshot.attemptIds.contains(_resolvedAttemptId)) {
        _stopPolling();
        setState(() {
          _snapshot = snapshot;
          _state = WebPaymentResultState.review;
          _errorMessage =
              'The payment reference could not be verified for this order. Please check your order history.';
        });
        return;
      }

      final nextState = _mapSnapshotToState(snapshot);
      if (snapshot.isPaid && !_hasAuthoritativeConfirmationDetails(snapshot)) {
        _stopPolling();
        setState(() {
          _snapshot = snapshot;
          _state = WebPaymentResultState.review;
          _errorMessage =
              'Payment was received, but the order details could not be verified. Please check your order history.';
        });
        return;
      }

      setState(() {
        _snapshot = snapshot;
        _state = nextState;
        _errorMessage = null;
      });

      if (nextState == WebPaymentResultState.confirmed) {
        _openConfirmation(snapshot);
      } else if (nextState == WebPaymentResultState.pending) {
        if (_pollTimer == null) {
          _beginPolling();
        }
      } else {
        _stopPolling();
      }
    } on PaymentException catch (e) {
      if (!mounted || !_ownerStillActive) return;
      _stopPolling();
      setState(() {
        _errorMessage = e.message;
        _state = WebPaymentResultState.networkError;
      });
    } catch (_) {
      if (!mounted || !_ownerStillActive) return;
      _stopPolling();
      setState(() {
        _errorMessage =
            'Could not connect to verify payment status. Please check your connection.';
        _state = WebPaymentResultState.networkError;
      });
    } finally {
      _isChecking = false;
    }
  }

  bool _hasAuthoritativeConfirmationDetails(PaymentSnapshot snapshot) {
    return snapshot.isPaid &&
        snapshot.orderId != null &&
        snapshot.orderId!.trim().isNotEmpty &&
        snapshot.orderCode != null &&
        snapshot.orderCode!.trim().isNotEmpty;
  }

  WebPaymentResultState _mapSnapshotToState(PaymentSnapshot snapshot) {
    if (snapshot.isPaid) {
      return WebPaymentResultState.confirmed;
    }
    if (snapshot.needsReview || snapshot.isQuarantined) {
      return WebPaymentResultState.review;
    }
    if (snapshot.isCanceled) {
      return WebPaymentResultState.canceled;
    }
    if (snapshot.isFailed) {
      return WebPaymentResultState.failed;
    }
    if (snapshot.isPending) {
      return WebPaymentResultState.pending;
    }
    return WebPaymentResultState.pending;
  }

  bool get _ownerStillActive {
    if (_ownerChanged) return false;
    final check = widget.ownerIsActive;
    if (check != null) return check();
    return _ownerId == null
        ? widget.repository != null
        : Supabase.instance.client.auth.currentUser?.id == _ownerId;
  }

  void _navHome() {
    if (!_ownerStillActive) return;
    _stopPolling();
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.mainNav, (_) => false);
  }

  void _navOrderHistory() {
    if (!_ownerStillActive) return;
    _stopPolling();
    Navigator.of(context).pushNamed(AppRoutes.orderHistory);
  }

  void _navRetryCheckout() {
    if (!_ownerStillActive) return;
    _stopPolling();
    Navigator.of(context).pushNamed(AppRoutes.cart);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ownerStillActive) {
      return const Scaffold(
        body: Center(
          child: Text('Account changed. Sign in again to continue.'),
        ),
      );
    }
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final isDesktop = constraints.maxWidth >= 768;
            return Center(
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: isDesktop ? 680 : double.infinity,
                ),
                child: SingleChildScrollView(
                  padding: EdgeInsets.symmetric(
                    horizontal: isDesktop ? 32 : 20,
                    vertical: 24,
                  ),
                  child: WebPaymentResultContent(
                    state: _state,
                    snapshot: _snapshot,
                    errorMessage: _errorMessage,
                    resolvedOrderId: _resolvedOrderId,
                    isDesktop: isDesktop,
                    onHome: _navHome,
                    onOrderHistory: _navOrderHistory,
                    onRetryCheckout: _navRetryCheckout,
                    onCheckStatus: () => _checkStatus(),
                    onContactSupport: () =>
                        Navigator.of(context).pushNamed(AppRoutes.contactUs),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
