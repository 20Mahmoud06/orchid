import 'dart:async';
import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../features/checkout/cubit/checkout_cubit.dart';
import '../../../../features/order/cubit/orders_cubit.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/orchid_brand_widget.dart';
import '../../data/paymob_payment_repository.dart';
import '../../models/paymob_payment.dart';

/// The 6 distinct payment result states required for web return.
enum WebPaymentResultState {
  loading,
  pending,
  confirmed,
  failed,
  canceled,
  review,
  networkError,
  notFound,
}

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
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildHeader(),
                      const SizedBox(height: 28),
                      _buildCard(isDesktop),
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        const OrchidBrandWidget(
          flowerSize: 28,
          orchidFontSize: 22,
          flowerShopFontSize: 10,
          spacing: 2,
        ),
        TextButton.icon(
          onPressed: _navHome,
          icon: const Icon(
            Ionicons.home_outline,
            size: 18,
            color: AppColors.primary,
          ),
          label: const CustomText(
            text: 'Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 16,
            fontWeight: FontWeight.bold,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildCard(bool isDesktop) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [
          BoxShadow(
            color: Color(0x10000000),
            blurRadius: 18,
            offset: Offset(0, 6),
          ),
        ],
      ),
      padding: EdgeInsets.all(isDesktop ? 36 : 24),
      child: switch (_state) {
        WebPaymentResultState.loading => _buildLoadingState(),
        WebPaymentResultState.pending => _buildPendingState(),
        WebPaymentResultState.confirmed => _buildConfirmedState(),
        WebPaymentResultState.failed => _buildFailedState(),
        WebPaymentResultState.canceled => _buildCanceledState(),
        WebPaymentResultState.review => _buildReviewState(),
        WebPaymentResultState.networkError => _buildNetworkErrorState(),
        WebPaymentResultState.notFound => _buildNotFoundState(),
      },
    );
  }

  Widget _buildLoadingState() {
    return const Padding(
      padding: EdgeInsets.symmetric(vertical: 40),
      child: Column(
        children: [
          SizedBox(
            width: 48,
            height: 48,
            child: CircularProgressIndicator(
              strokeWidth: 3,
              color: AppColors.primary,
            ),
          ),
          SizedBox(height: 24),
          CustomText(
            text: 'Checking Payment Status',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 22,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
          ),
          SizedBox(height: 12),
          CustomText(
            text: 'Communicating with the payment processor...',
            textColor: AppColors.textSecondary,
            fontSize: 14,
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _buildPendingState() {
    return Column(
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: const Color(0xFFFFF3CD),
            shape: BoxShape.circle,
            border: Border.all(color: const Color(0xFFFFEEBA), width: 2),
          ),
          child: const Center(
            child: SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                strokeWidth: 3.5,
                color: Color(0xFF856404),
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Verifying Payment...',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'Waiting for Paymob and your bank to confirm the transaction. This usually takes just a few seconds.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        if (_errorMessage != null) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFFFF8E1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: CustomText(
              text: _errorMessage!,
              textColor: const Color(0xFFB78103),
              fontSize: 13,
              textAlign: TextAlign.center,
            ),
          ),
        ],
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        Row(
          children: [
            Expanded(
              child: CustomButton(
                label: 'CHECK NOW',
                fontFamily: AppFonts.goudyOldStyle,
                fontSize: 16,
                fontWeight: FontWeight.bold,
                textColor: AppColors.black,
                backgroundColor: AppColors.textFieldPink,
                height: 48,
                borderRadius: BorderRadius.circular(12),
                boxShadow: const [],
                onPressed: () => _checkStatus(),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: OutlinedButton(
                onPressed: _navOrderHistory,
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  side: const BorderSide(color: AppColors.primary),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: const CustomText(
                  text: 'View in Orders',
                  fontFamily: AppFonts.goudyOldStyle,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                  textColor: AppColors.primary,
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildConfirmedState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFE8F5E9),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.checkmark_circle,
              color: Color(0xFF2E7D32),
              size: 52,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Confirmed!',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 26,
          fontWeight: FontWeight.bold,
          textColor: AppColors.primary,
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'Thank you! Your transaction has been authoritatively verified. Orchid is now preparing your order.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'VIEW ORDER IN HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.white,
          backgroundColor: AppColors.primary,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: _navOrderHistory,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: _navHome,
          child: const CustomText(
            text: 'Continue Shopping',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 16,
            textColor: AppColors.primary,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  Widget _buildFailedState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFFFEBEE),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.close_circle,
              color: Color(0xFFC62828),
              size: 52,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Failed',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFFC62828),
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'Your payment could not be processed by your bank or the payment processor. No charges were captured.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'TRY AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: _navRetryCheckout,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: _navHome,
          child: const CustomText(
            text: 'Return Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildCanceledState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFFFF3E0),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.alert_circle,
              color: Color(0xFFEF6C00),
              size: 52,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Canceled',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFFEF6C00),
        ),
        const SizedBox(height: 10),
        const CustomText(
          text:
              'You canceled the payment session before completing it. You can resume checkout anytime.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'RESUME PAYMENT',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: _navRetryCheckout,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: _navHome,
          child: const CustomText(
            text: 'Return Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildReviewState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFEDE7F6),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.shield_checkmark,
              color: Color(0xFF512DA8),
              size: 48,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Payment Under Review',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFF512DA8),
        ),
        const SizedBox(height: 10),
        CustomText(
          text:
              _errorMessage ??
              'The payment processor reported an uncertain outcome or dispute for this transaction. Orchid support is reviewing it to ensure your account is protected.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        _buildDetailsTable(),
        const SizedBox(height: 28),
        CustomButton(
          label: 'VIEW IN ORDER HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.white,
          backgroundColor: AppColors.primary,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: _navOrderHistory,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: () => Navigator.of(context).pushNamed(AppRoutes.contactUs),
          child: const CustomText(
            text: 'Contact Orchid Support',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildNetworkErrorState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFFBE9E7),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(
              Ionicons.cloud_offline,
              color: Color(0xFFD84315),
              size: 48,
            ),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Connection Error',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFFD84315),
        ),
        const SizedBox(height: 10),
        CustomText(
          text:
              _errorMessage ??
              'Could not reach the payment verification server. Please check your internet connection.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        CustomButton(
          label: 'RETRY NOW',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: () => _checkStatus(),
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: _navOrderHistory,
          child: const CustomText(
            text: 'Check Order History',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildNotFoundState() {
    return Column(
      children: [
        Container(
          width: 76,
          height: 76,
          decoration: const BoxDecoration(
            color: Color(0xFFECEFF1),
            shape: BoxShape.circle,
          ),
          child: const Center(
            child: Icon(Ionicons.search, color: Color(0xFF455A64), size: 44),
          ),
        ),
        const SizedBox(height: 20),
        const CustomText(
          text: 'Order Not Found',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 24,
          fontWeight: FontWeight.bold,
          textColor: Color(0xFF455A64),
        ),
        const SizedBox(height: 10),
        CustomText(
          text:
              _errorMessage ??
              'We could not locate this order session. You can review your recent orders.',
          textColor: AppColors.textSecondary,
          fontSize: 14,
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 28),
        CustomButton(
          label: 'GO TO MY ORDERS',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 50,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [],
          onPressed: _navOrderHistory,
        ),
        const SizedBox(height: 12),
        TextButton(
          onPressed: _navHome,
          child: const CustomText(
            text: 'Return Home',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 15,
            textColor: AppColors.primary,
          ),
        ),
      ],
    );
  }

  Widget _buildDetailsTable() {
    final code = _snapshot?.orderCode ?? _resolvedOrderId ?? '—';
    final amountText = _snapshot?.amountCents != null
        ? '${((_snapshot!.amountCents!) / 100.0).toStringAsFixed(2)} ${_snapshot?.currency ?? "EGP"}'
        : '—';
    final pStatus = _snapshot?.orderPaymentStatus ?? '—';

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFFF9F9F9),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE8E8E8)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        children: [
          _buildRow('Order Reference', code),
          const Divider(height: 16),
          _buildRow('Amount', amountText),
          const Divider(height: 16),
          _buildRow('Payment Status', pStatus.toUpperCase()),
        ],
      ),
    );
  }

  Widget _buildRow(String label, String value) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        CustomText(
          text: label,
          fontSize: 13,
          textColor: AppColors.textSecondary,
        ),
        CustomText(
          text: value,
          fontSize: 13,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
        ),
      ],
    );
  }
}
