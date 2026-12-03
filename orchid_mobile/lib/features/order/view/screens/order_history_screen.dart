import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../../core/app_keys.dart';
import '../../../../core/constants/app_colors.dart';
import '../../../../core/router/app_routes.dart';
import '../../../../shared/widgets/custom_app_bar.dart';
import '../../../../shared/widgets/custom_text.dart';
import '../../../../shared/widgets/fade_slide_in.dart';
import '../../../../shared/widgets/flower_category_tabs.dart';
import '../../../../shared/widgets/slider_direction.dart';
import '../../../payment/data/paymob_payment_repository.dart';
import '../../../payment/models/existing_order_payment_args.dart';
import '../../../payment/view/screens/payment_pending_screen.dart';
import '../../cubit/orders_cubit.dart';
import '../../cubit/orders_state.dart';
import '../../models/customer_order.dart';
import '../widgets/order_history_dialogs.dart';
import '../widgets/order_history_list.dart';

/// Live history of the signed-in customer's orders.
class OrderHistoryScreen extends StatefulWidget {
  final VoidCallback? onBackPressed;

  /// Injected in tests; production uses the real Supabase-backed repository.
  final PaymobPaymentRepository? paymentRepository;

  const OrderHistoryScreen({
    super.key,
    this.onBackPressed,
    this.paymentRepository,
  });

  @override
  State<OrderHistoryScreen> createState() => _OrderHistoryScreenState();
}

class _OrderHistoryScreenState extends State<OrderHistoryScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  int _selectedTabIndex = 0;
  bool _resumingPayment = false;
  late final String? _ownerId;
  bool get _ownerStillActive => _ownerId == null
      ? widget.paymentRepository != null
      : Supabase.instance.client.auth.currentUser?.id == _ownerId;

  late final AnimationController _controller;
  static const int _itemCount = 4;
  static const double _slideDistance = 14;
  static const SlideDirection _direction = SlideDirection.leftToRight;

  static const _tabs = <String>['All', 'Preparing', 'Completed', 'Canceled'];

  @override
  void initState() {
    super.initState();
    _ownerId = Supabase.instance.client.auth.currentUser?.id;
    WidgetsBinding.instance.addObserver(this);
    // Always refresh on open so a freshly placed order shows up without a hot
    // reload.
    OrdersCubit.instance.load(force: true);
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2000),
    )..forward();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A payment settles in the provider's browser or in the background, so a
    // history list left open must be re-read when the app comes back.
    // `OrdersCubit.load` ignores the call while a fetch is already running, so
    // rapid resumes cannot stack requests.
    if (state == AppLifecycleState.resumed) {
      OrdersCubit.instance.load(force: true);
    }
  }

  Animation<double> _animFor(int index) {
    final start = (index / _itemCount) * 0.55;
    final end = (start + 0.45).clamp(0.0, 1.0);
    return CurvedAnimation(
      parent: _controller,
      curve: Interval(start, end, curve: Curves.easeOutCubic),
    );
  }

  /// Asks for confirmation, then cancels the order (status CANCELED) if active,
  /// or removes it from history if completed.
  Future<void> _confirmCancelOrder(CustomerOrder order) async {
    final isCompleted = order.status.toUpperCase() == 'COMPLETED';
    final confirmed = await showCancelOrderDialog(
      context,
      isCompleted: isCompleted,
    );

    if (confirmed != true || !mounted) return;
    try {
      if (isCompleted) {
        await OrdersCubit.instance.deleteOrder(order);
      } else {
        await OrdersCubit.instance.cancelOrder(order);
      }
    } catch (_) {
      if (!mounted) return;
      final messenger = scaffoldMessengerKey.currentState;
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: CustomText(
            text: isCompleted
                ? 'Could not remove this order'
                : 'Could not cancel this order',
            textColor: AppColors.white,
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  void _openDetails(CustomerOrder order) {
    if (!_ownerStillActive) return;
    Navigator.pushNamed(context, AppRoutes.orderDetails, arguments: order);
  }

  /// Reopens payment for an unpaid (or safely failed) order.
  ///
  /// The authoritative backend state is read first:
  /// - An order whose previous attempts are all terminal and unpaid opens
  ///   payment-method selection, so the customer can retry or switch method.
  /// - Anything active, unresolved, quarantined, disputed or already paid goes
  ///   to the status screen, which never starts another chargeable session.
  Future<void> _resumePayment(CustomerOrder order) async {
    if (_resumingPayment || !_ownerStillActive) return;
    _resumingPayment = true;
    final messenger = scaffoldMessengerKey.currentState;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    try {
      final snapshot =
          await (widget.paymentRepository ?? const PaymobPaymentRepository())
              .fetchStatus(order.id);
      if (!mounted || !_ownerStillActive) return;
      Navigator.of(context).pop(); // dismiss loading dialog

      final resolvedCode = snapshot.orderCode?.trim().isNotEmpty == true
          ? snapshot.orderCode!.trim()
          : order.orderCode;

      if (snapshot.canSwitchPaymentMethod) {
        Navigator.pushNamed(
          context,
          AppRoutes.payment,
          arguments: ExistingOrderPaymentArgs(
            orderId: order.id,
            orderCode: resolvedCode,
            ownerId: _ownerId,
            initialMethod: order.paymentMethod,
            // Prefer the freshly read order total over the history row, which
            // can be stale after an admin repricing. Display only: the charge
            // always comes from the backend's own total.
            totalAmount: snapshot.orderTotal ?? order.total,
          ),
        );
        return;
      }

      Navigator.pushNamed(
        context,
        AppRoutes.paymentPending,
        arguments: PaymentPendingArgs(
          orderId: order.id,
          orderCode: resolvedCode,
          paymentMethod: order.paymentMethod,
          autoStart: false,
          ownerId: _ownerId,
        ),
      );
    } catch (error) {
      if (mounted && _ownerStillActive) Navigator.of(context).pop();
      if (!_ownerStillActive) return;
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: CustomText(
            text: error.toString(),
            textColor: AppColors.white,
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      _resumingPayment = false;
    }
  }

  Future<void> _confirmCancelAll() async {
    final confirmed = await showCancelAllOrdersDialog(context);

    if (confirmed == true && mounted) {
      try {
        await OrdersCubit.instance.cancelAll();
      } catch (_) {
        if (!mounted) return;
        final messenger = scaffoldMessengerKey.currentState;
        messenger?.hideCurrentSnackBar();
        messenger?.showSnackBar(
          const SnackBar(
            content: CustomText(
              text: 'Could not cancel your orders',
              textColor: AppColors.white,
            ),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: Column(
          children: [
            FadeSlideIn(
              animation: _animFor(0),
              direction: _direction,
              distance: _slideDistance,
              child: BlocBuilder<OrdersCubit, OrdersState>(
                bloc: OrdersCubit.instance,
                builder: (context, state) {
                  final hasOrders = OrdersCubit.instance.orders.isNotEmpty;
                  return CustomAppBar.orchid(
                    title: 'orders history',
                    onBackPressed: widget.onBackPressed,
                    actions: !hasOrders
                        ? null
                        : [
                            AppBarAction(
                              icon: Ionicons.trash,
                              color: AppColors.redText,
                              onPressed: _confirmCancelAll,
                            ),
                          ],
                  );
                },
              ),
            ),
            SizedBox(height: 10.h),
            FadeSlideIn(
              animation: _animFor(1),
              direction: _direction,
              distance: _slideDistance,
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: 16.w),
                child: FlowerCategoryTabs(
                  categories: _tabs,
                  selectedIndex: _selectedTabIndex,
                  onCategorySelected: (index) {
                    setState(() => _selectedTabIndex = index);
                  },
                ),
              ),
            ),
            SizedBox(height: 20.h),
            Expanded(
              child: FadeSlideIn(
                animation: _animFor(2),
                direction: _direction,
                distance: _slideDistance,
                child: OrderHistoryList(
                  selectedTabIndex: _selectedTabIndex,
                  onOpenDetails: _openDetails,
                  onRemove: _confirmCancelOrder,
                  onResumePayment: _resumePayment,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
