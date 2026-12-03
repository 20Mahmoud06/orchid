import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/constants/app_colors.dart';
import '../../../../core/constants/app_fonts.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../shared/widgets/custom_app_bar.dart';
import '../../../../shared/widgets/custom_button.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../checkout/cubit/checkout_cubit.dart';
import '../../../order/cubit/orders_cubit.dart';
import '../../cubit/paymob_payment_cubit.dart';
import '../../cubit/paymob_payment_state.dart';
import '../../data/paymob_payment_repository.dart';
import '../../helpers/payment_result_helper.dart';
import '../../models/paymob_payment.dart';
import '../../widgets/status_card.dart';

/// Dedicated post-payment return verification screen for online payments.
///
/// Status-only: verifies payment strictly against Supabase via
/// [PaymobPaymentRepository.fetchStatus] and [PaymobPaymentCubit.refresh].
/// It NEVER trusts URL parameters (such as `success=...` or `txn_response_code=...`)
/// and NEVER initiates a new checkout, charge, or payment attempt.
class PaymentResultScreen extends StatefulWidget {
  const PaymentResultScreen({
    super.key,
    this.orderId,
    this.repository,
    this.cubit,
    this.ownerIsActive,
  });

  final String? orderId;
  final PaymobPaymentRepository? repository;
  final PaymobPaymentCubit? cubit;
  final bool Function()? ownerIsActive;

  @override
  State<PaymentResultScreen> createState() => _PaymentResultScreenState();
}

class _PaymentResultScreenState extends State<PaymentResultScreen>
    with WidgetsBindingObserver {
  late final PaymobPaymentCubit _cubit;
  late final String? _ownerId;
  bool _ownsCubit = false;
  bool _ownerChanged = false;
  StreamSubscription<AuthState>? _authSubscription;
  String? _resolvedOrderId;

  Timer? _pollTimer;
  DateTime? _pollDeadline;
  bool _isChecking = false;
  bool _timedOut = false;
  bool _navigatedToConfirmation = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _resolvedOrderId = _resolveOrderId();
    _ownerId = Supabase.instance.client.auth.currentUser?.id;
    if (widget.cubit == null && widget.ownerIsActive == null) {
      _authSubscription = Supabase.instance.client.auth.onAuthStateChange
          .listen((event) {
            if (event.session?.user.id == _ownerId) return;
            _ownerChanged = true;
            _stopPolling();
            if (mounted) setState(() {});
          });
    }
    if (widget.cubit != null) {
      _cubit = widget.cubit!;
    } else {
      _ownsCubit = true;
      _cubit = PaymobPaymentCubit(
        repository: widget.repository,
        ownerId: _ownerId,
        scopedOrderId: _resolvedOrderId ?? '',
        ownerActive: () => _ownerStillActive,
      );
    }

    WidgetsBinding.instance.addPostFrameCallback((_) => _initStatusCheck());
  }

  @override
  void dispose() {
    _stopPolling();
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_authSubscription?.cancel());
    if (_ownsCubit) unawaited(_cubit.close());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        (_cubit.state.phase == PaymobPaymentPhase.awaiting ||
            _cubit.state.phase == PaymobPaymentPhase.idle)) {
      _checkNow();
    }
  }

  String? _resolveOrderId() {
    final direct = widget.orderId?.trim();
    if (direct != null && direct.isNotEmpty) {
      return direct;
    }
    return PaymentResultHelper.extractOrderId(PaymentResultHelper.currentUri);
  }

  bool get _isOrderReferenceValid =>
      _resolvedOrderId != null &&
      PaymentResultHelper.isValidOrderReference(_resolvedOrderId);

  bool get _isUserSignedIn => Supabase.instance.client.auth.currentUser != null;

  bool get _ownerStillActive {
    if (_ownerChanged) return false;
    final check = widget.ownerIsActive;
    if (check != null) return check();
    return _ownerId == null
        ? widget.cubit != null
        : Supabase.instance.client.auth.currentUser?.id == _ownerId;
  }

  void _initStatusCheck() {
    if (!_isOrderReferenceValid) return;
    _checkNow();
  }

  void _beginPolling() {
    _pollTimer?.cancel();
    _pollDeadline = DateTime.now().add(const Duration(minutes: 5));
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) => _checkNow());
  }

  void _stopPolling() {
    _pollTimer?.cancel();
    _pollTimer = null;
  }

  Future<void> _checkNow() async {
    final orderId = _resolvedOrderId;
    if (orderId == null ||
        !PaymentResultHelper.isValidOrderReference(orderId)) {
      return;
    }
    if (!_ownerStillActive) return;
    if (_isChecking || _navigatedToConfirmation) return;

    _isChecking = true;
    try {
      await _cubit.refresh(orderId);
    } finally {
      _isChecking = false;
    }
    if (!mounted || !_ownerStillActive) return;

    final phase = _cubit.state.phase;
    final snapshot = _cubit.state.snapshot;

    if (phase == PaymobPaymentPhase.confirmed || snapshot?.isPaid == true) {
      _stopPolling();
      _openConfirmation(snapshot);
      return;
    }

    if (phase == PaymobPaymentPhase.failed ||
        snapshot?.isTerminalUnpaid == true ||
        snapshot?.isFailed == true) {
      _stopPolling();
      return;
    }

    if (phase == PaymobPaymentPhase.needsReview ||
        snapshot?.isQuarantined == true ||
        snapshot?.needsReview == true) {
      // In review/quarantine, poll in case the webhook arrives and resolves the state
      if (_pollTimer == null) _beginPolling();
      return;
    }

    // Awaiting / Pending
    final deadline = _pollDeadline;
    if (deadline != null && DateTime.now().isAfter(deadline)) {
      _stopPolling();
      if (!_timedOut) setState(() => _timedOut = true);
    } else if (_pollTimer == null) {
      _beginPolling();
    }
  }

  void _openConfirmation(PaymentSnapshot? snapshot) {
    if (!mounted || _navigatedToConfirmation || !_ownerStillActive) return;
    _navigatedToConfirmation = true;
    _stopPolling();

    final orderId = snapshot?.orderId ?? _resolvedOrderId ?? '';
    final orderCode = snapshot?.orderCode ?? '';

    CheckoutCubit.instance.restoreConfirmedOrder(
      orderId: orderId,
      orderCode: orderCode,
      ownerId: _ownerId,
    );

    unawaited(OrdersCubit.instance.load(force: true));

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_ownerStillActive) return;
      Navigator.of(
        context,
      ).pushNamedAndRemoveUntil(AppRoutes.confirm, (_) => false);
    });
  }

  void _navOrderHistory() {
    if (!_ownerStillActive) return;
    _stopPolling();
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.orderHistory, (_) => false);
  }

  void _navHome() {
    if (!_ownerStillActive) return;
    _stopPolling();
    Navigator.of(
      context,
    ).pushNamedAndRemoveUntil(AppRoutes.mainNav, (_) => false);
  }

  void _navLogin() {
    if (!_ownerStillActive) return;
    _stopPolling();
    Navigator.of(context).pushNamed(AppRoutes.login);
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
    if (!_isOrderReferenceValid) {
      return _buildInvalidOrderScaffold();
    }

    return BlocConsumer<PaymobPaymentCubit, PaymobPaymentState>(
      bloc: _cubit,
      listenWhen: (previous, current) => previous.phase != current.phase,
      listener: (context, state) {
        if (!_ownerStillActive) return;
        if (state.isConfirmed || state.snapshot?.isPaid == true) {
          _openConfirmation(state.snapshot);
        } else if (state.isFailed) {
          _stopPolling();
        }
      },
      builder: (context, state) {
        return Scaffold(
          backgroundColor: AppColors.background,
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: 20.w,
                    vertical: 10.h,
                  ),
                  child: Column(
                    children: [
                      CustomAppBar.orchid(
                        title: 'Payment Status',
                        onBackPressed: _navHome,
                      ),
                      SizedBox(height: 20.h),
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              SizedBox(height: 12.h),
                              if (!_isUserSignedIn &&
                                  (state.isError ||
                                      state.message?.contains('access') ==
                                          true))
                                _buildSignInRequiredCard()
                              else
                                StatusCard(
                                  state: state,
                                  orderCode: state.snapshot?.orderCode ?? '',
                                  starting: false,
                                  timedOut: _timedOut,
                                ),
                              SizedBox(height: 26.h),
                              ..._buildActions(state),
                              SizedBox(height: 20.h),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildInvalidOrderScaffold() {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: 20.w, vertical: 10.h),
              child: Column(
                children: [
                  CustomAppBar.orchid(
                    title: 'Payment Status',
                    onBackPressed: _navHome,
                  ),
                  SizedBox(height: 20.h),
                  Expanded(
                    child: SingleChildScrollView(
                      child: Column(
                        children: [
                          SizedBox(height: 12.h),
                          Container(
                            width: double.infinity,
                            padding: EdgeInsets.symmetric(
                              horizontal: 22.w,
                              vertical: 28.h,
                            ),
                            decoration: BoxDecoration(
                              color: AppColors.white,
                              borderRadius: BorderRadius.circular(20.r),
                              border: Border.all(
                                color: AppColors.incrementButton,
                                width: 1.w,
                              ),
                            ),
                            child: Column(
                              children: [
                                Container(
                                  width: 64.r,
                                  height: 64.r,
                                  decoration: const BoxDecoration(
                                    color: AppColors.textFieldPink,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    Ionicons.alert_circle_outline,
                                    size: 32.r,
                                    color: AppColors.black,
                                  ),
                                ),
                                SizedBox(height: 18.h),
                                CustomText(
                                  text: 'Order Not Found',
                                  fontFamily: AppFonts.goudyOldStyle,
                                  fontSize: 22.sp,
                                  fontWeight: FontWeight.bold,
                                  textColor: AppColors.black,
                                  textAlign: TextAlign.center,
                                ),
                                SizedBox(height: 10.h),
                                CustomText(
                                  text:
                                      'No valid order reference was provided in the return link. '
                                      'Please check your order history to confirm your payment status.',
                                  textColor: AppColors.textSecondary,
                                  fontSize: 14.sp,
                                  textAlign: TextAlign.center,
                                ),
                              ],
                            ),
                          ),
                          SizedBox(height: 26.h),
                          CustomButton(
                            label: 'GO TO MY ORDERS',
                            fontFamily: AppFonts.goudyOldStyle,
                            fontSize: 18.sp,
                            fontWeight: FontWeight.bold,
                            textColor: AppColors.black,
                            backgroundColor: AppColors.textFieldPink,
                            height: 52.h,
                            borderRadius: BorderRadius.circular(16.r),
                            boxShadow: const [],
                            onPressed: _navOrderHistory,
                          ),
                          SizedBox(height: 12.h),
                          CustomButton(
                            label: 'BACK TO HOME',
                            fontFamily: AppFonts.goudyOldStyle,
                            fontSize: 16.sp,
                            fontWeight: FontWeight.bold,
                            textColor: AppColors.black,
                            backgroundColor: AppColors.white,
                            height: 48.h,
                            borderRadius: BorderRadius.circular(14.r),
                            boxShadow: const [],
                            onPressed: _navHome,
                          ),
                          SizedBox(height: 20.h),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSignInRequiredCard() {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.symmetric(horizontal: 22.w, vertical: 28.h),
      decoration: BoxDecoration(
        color: AppColors.white,
        borderRadius: BorderRadius.circular(20.r),
        border: Border.all(color: AppColors.incrementButton, width: 1.w),
      ),
      child: Column(
        children: [
          Container(
            width: 64.r,
            height: 64.r,
            decoration: const BoxDecoration(
              color: AppColors.textFieldPink,
              shape: BoxShape.circle,
            ),
            child: Icon(
              Ionicons.lock_closed_outline,
              size: 32.r,
              color: AppColors.black,
            ),
          ),
          SizedBox(height: 18.h),
          CustomText(
            text: 'Sign In Required',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 22.sp,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 10.h),
          CustomText(
            text:
                'Please sign in to view your order payment confirmation. '
                'Your payment result will be available once you sign in.',
            textColor: AppColors.textSecondary,
            fontSize: 14.sp,
            textAlign: TextAlign.center,
          ),
          SizedBox(height: 20.h),
          CustomButton(
            label: 'SIGN IN',
            fontFamily: AppFonts.goudyOldStyle,
            fontSize: 18.sp,
            fontWeight: FontWeight.bold,
            textColor: AppColors.black,
            backgroundColor: AppColors.textFieldPink,
            height: 52.h,
            borderRadius: BorderRadius.circular(16.r),
            boxShadow: const [],
            onPressed: _navLogin,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildActions(PaymobPaymentState state) {
    if (state.phase == PaymobPaymentPhase.creating) {
      return const [];
    }

    if (!_isUserSignedIn &&
        (state.isError || state.message?.contains('access') == true)) {
      return [
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _navHome,
        ),
      ];
    }

    final quarantined = state.snapshot?.isQuarantined == true;
    final reviewing =
        state.snapshot?.needsReview == true ||
        state.phase == PaymobPaymentPhase.needsReview;
    final failed =
        state.phase == PaymobPaymentPhase.failed ||
        state.snapshot?.isFailed == true;
    final terminal = state.snapshot?.isTerminalUnpaid == true;

    if (quarantined || reviewing) {
      return [
        CustomButton(
          label: 'CHECK AGAIN',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: _checkNow,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'VIEW IN ORDER HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _navOrderHistory,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _navHome,
        ),
      ];
    }

    if (failed || terminal) {
      return [
        CustomButton(
          label: 'VIEW IN ORDER HISTORY',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: _navOrderHistory,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _navHome,
        ),
      ];
    }

    if (state.phase == PaymobPaymentPhase.error) {
      return [
        CustomButton(
          label: 'RETRY NOW',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 18.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.textFieldPink,
          height: 52.h,
          borderRadius: BorderRadius.circular(16.r),
          boxShadow: const [],
          onPressed: _checkNow,
        ),
        SizedBox(height: 12.h),
        CustomButton(
          label: 'BACK TO HOME',
          fontFamily: AppFonts.goudyOldStyle,
          fontSize: 16.sp,
          fontWeight: FontWeight.bold,
          textColor: AppColors.black,
          backgroundColor: AppColors.white,
          height: 48.h,
          borderRadius: BorderRadius.circular(14.r),
          boxShadow: const [],
          onPressed: _navHome,
        ),
      ];
    }

    // Default awaiting actions
    return [
      CustomButton(
        label: 'CHECK NOW',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 18.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.textFieldPink,
        height: 52.h,
        borderRadius: BorderRadius.circular(16.r),
        boxShadow: const [],
        onPressed: _checkNow,
      ),
      SizedBox(height: 12.h),
      CustomButton(
        label: 'BACK TO HOME',
        fontFamily: AppFonts.goudyOldStyle,
        fontSize: 16.sp,
        fontWeight: FontWeight.bold,
        textColor: AppColors.black,
        backgroundColor: AppColors.white,
        height: 48.h,
        borderRadius: BorderRadius.circular(14.r),
        boxShadow: const [],
        onPressed: _navHome,
      ),
    ];
  }
}
