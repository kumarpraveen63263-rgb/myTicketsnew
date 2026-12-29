import '../../../core/localization/app_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/constants/app_constants.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_dimensions.dart';
import '../../../core/theme/app_typography.dart';
import '../../../core/utils/currency_utils.dart';
import '../../../core/utils/date_utils.dart';
import '../../../core/utils/extensions.dart';
import '../../../data/models/offer_model.dart';
import '../../../data/models/ticket_model.dart';
import '../../../providers/booking_provider.dart';
import '../../../providers/offer_provider.dart';
import '../../widgets/common/app_button.dart';
import '../../widgets/common/app_text_field.dart';
import '../../widgets/common/cached_image_widget.dart';

class CheckoutScreen extends ConsumerStatefulWidget {
  const CheckoutScreen({super.key});

  @override
  ConsumerState<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends ConsumerState<CheckoutScreen> {
  final TextEditingController _couponController = TextEditingController();
  OfferModel? _offer;
  bool _applying = false;
  bool _isPaying = false;
  bool _policyExpanded = false;

  @override
  void dispose() {
    _couponController.dispose();
    super.dispose();
  }

  Future<void> _applyCoupon(BookingDraft draft) async {
    if (_applying || _isPaying) return;
    setState(() {
      _applying = true;
      _offer = null;
    });
    final offers = ref.read(offerRepositoryProvider);
    final bookings = ref.read(bookingRepositoryProvider);
    final offer = await offers.validateCode(_couponController.text);
    final history = await bookings.getAll();
    if (!mounted) return;
    final valid =
        offer != null && offers.discountFor(offer, draft, history) != null;
    setState(() {
      _applying = false;
      _offer = valid ? offer : null;
    });
    context.showSnack(
      valid ? 'Coupon applied' : 'Invalid, expired or ineligible coupon',
      isError: !valid,
    );
  }

  Future<void> _pay(BookingDraft draft, double total) async {
    if (_isPaying || _applying) return;
    setState(() => _isPaying = true);
    final repo = ref.read(bookingRepositoryProvider);
    try {
      final created = await repo.payDemo(
        draft,
        coupon: _offer?.code,
        expectedTotal: total,
      );
      if (!mounted || ref.read(bookingRepositoryProvider) != repo) return;
      ref.read(lastBookingProvider.notifier).state = created;
      ref.invalidate(allBookingsProvider);
      ref.read(bookingDraftProvider.notifier).clear();
      context.go('/booking/confirmation');
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isPaying = false;
        _offer = null;
      });
      context.showSnack(
        error is StateError
            ? error.message
            : 'Could not save your ticket. Try again.',
        isError: true,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final draft = ref.watch(bookingDraftProvider);
    final appliedCode = _offer?.code;
    final paymentMethod = ref.watch(selectedPaymentMethodProvider);

    if (draft == null) {
      return Scaffold(
        backgroundColor: AppColors.background,
        appBar: AppBar(title: Text(context.tr('Checkout'))),
        body: const Center(child: Text('Your cart is empty')),
      );
    }

    if (!AppConstants.demoMode) {
      return Scaffold(
        appBar: AppBar(title: const Text('Checkout')),
        body: const Center(
          child: Text(
            'Production checkout requires a verified payment backend.',
          ),
        ),
      );
    }
    final discount = _offer == null
        ? 0.0
        : ref
                  .watch(offerRepositoryProvider)
                  .discountFor(
                    _offer!,
                    draft,
                    ref.watch(allBookingsProvider).valueOrNull ?? [],
                  ) ??
              0.0;
    final price = BookingPrice(
      draft.type,
      draft.quantity,
      draft.subtotal,
      discount: discount,
    );
    final total = price.total;

    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        leading: IconButton(
          onPressed: () => context.pop(),
          icon: const Icon(Icons.arrow_back_rounded),
        ),
        title: Text(context.tr('Checkout')),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppDimensions.paddingMedium),
        children: [
          _demoNoticeBanner(),
          const SizedBox(height: AppDimensions.paddingMedium),
          _orderSummary(draft),
          const SizedBox(height: AppDimensions.paddingLarge),
          _priceBreakdown(draft, price.fee, price.gst, price.discount, total),
          const SizedBox(height: AppDimensions.paddingLarge),
          _couponSection(draft, appliedCode),
          const SizedBox(height: AppDimensions.paddingLarge),
          _paymentMethods(paymentMethod),
          const SizedBox(height: AppDimensions.paddingLarge),
          _cancellationPolicy(),
          const SizedBox(height: AppDimensions.bottomPadding),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(AppDimensions.paddingMedium),
          child: AppButton(
            label: 'Demo pay ${CurrencyUtils.formatWithDecimals(total)}',
            isLoading: _isPaying || _applying,
            size: AppButtonSize.large,
            onPressed: () => _pay(draft, total),
          ),
        ),
      ),
    );
  }

  Widget _demoNoticeBanner() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppDimensions.radiusSmall),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.shield_outlined,
            size: 18,
            color: AppColors.accentMovie,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Demo checkout • No money will be charged. Tickets are saved on this device.',
              style: AppTypography.caption.copyWith(
                color: AppColors.textSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _orderSummary(BookingDraft draft) {
    return Container(
      padding: const EdgeInsets.all(AppDimensions.paddingMedium),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppDimensions.radiusMedium),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CachedImageWidget(
            imageUrl: draft.imageUrl,
            width: 60,
            height: 80,
            fit: BoxFit.cover,
            borderRadius: AppDimensions.radiusSmall,
            category: switch (draft.type) {
              BookingType.movie => ImageCategory.movie,
              BookingType.event => ImageCategory.event,
              BookingType.metro => ImageCategory.metro,
            },
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(draft.title, style: AppTypography.titleLarge),
                const SizedBox(height: 4),
                Text(draft.venue, style: AppTypography.bodySmall),
                if (draft.category != null)
                  Text(
                    '${draft.category} × ${draft.quantity}',
                    style: AppTypography.bodySmall,
                  ),
                const SizedBox(height: 2),
                Text(
                  '${AppDateUtils.formatFullDate(draft.date)} · ${draft.time}',
                  style: AppTypography.bodySmall,
                ),
                if (draft.seats.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Seats: ${draft.seats.join(', ')}',
                    style: AppTypography.caption,
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _priceBreakdown(
    BookingDraft draft,
    double fee,
    double gst,
    double discount,
    double total,
  ) {
    return Container(
      padding: const EdgeInsets.all(AppDimensions.paddingMedium),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(AppDimensions.radiusMedium),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        children: [
          _priceRow('Ticket price × ${draft.quantity}', draft.subtotal),
          _priceRow('Convenience fee', fee),
          _priceRow('GST (18%)', gst),
          if (discount > 0)
            _priceRow('Promo discount', -discount, color: AppColors.success),
          const Divider(height: 20),
          _priceRow('Total Payable', total, bold: true),
        ],
      ),
    );
  }

  Widget _priceRow(
    String label,
    double amount, {
    bool bold = false,
    Color? color,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: bold ? AppTypography.titleMedium : AppTypography.bodyMedium,
          ),
          Text(
            '${amount < 0 ? '-' : ''}${CurrencyUtils.formatWithDecimals(amount.abs())}',
            style: (bold ? AppTypography.titleLarge : AppTypography.bodyMedium)
                .copyWith(
                  color:
                      color ??
                      (bold ? AppColors.accentMovie : AppColors.textPrimary),
                ),
          ),
        ],
      ),
    );
  }

  Widget _couponSection(BookingDraft draft, String? appliedCode) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.tr('Apply Coupon'), style: AppTypography.titleLarge),
        const SizedBox(height: AppDimensions.paddingSmall),
        Row(
          children: [
            Expanded(
              child: AppTextField(
                controller: _couponController,
                hintText: context.tr('Enter promo code'),
                prefixIcon: Icons.local_offer_outlined,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox(
              width: 90,
              child: AppButton(
                label: context.tr('Apply'),
                size: AppButtonSize.medium,
                onPressed: () => _applyCoupon(draft),
              ),
            ),
          ],
        ),
        if (appliedCode != null) ...[
          const SizedBox(height: 8),
          Text(
            'Applied: $appliedCode',
            style: AppTypography.bodySmall.copyWith(color: AppColors.success),
          ),
        ],
        const SizedBox(height: AppDimensions.paddingSmall),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children:
              (switch (draft.type) {
                    BookingType.movie => ['FIRST100', 'WEEKEND15'],
                    BookingType.event => ['EVENT20'],
                    BookingType.metro => ['METRO5'],
                  })
                  .map(
                    (c) => GestureDetector(
                      onTap: () {
                        _couponController.text = c;
                        _applyCoupon(draft);
                      },
                      child: Chip(
                        label: Text(c),
                        backgroundColor: AppColors.surfaceElevated,
                        side: const BorderSide(color: AppColors.border),
                      ),
                    ),
                  )
                  .toList(),
        ),
      ],
    );
  }

  Widget _paymentMethods(String selected) {
    final methods = [
      ('UPI', Icons.qr_code_rounded, 'Google Pay, PhonePe, Paytm'),
      ('Card', Icons.credit_card_rounded, 'Credit / Debit Card'),
      ('Net Banking', Icons.account_balance_rounded, 'All major banks'),
      ('Wallet', Icons.account_balance_wallet_rounded, 'MyTickets Wallet'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Simulated payment method', style: AppTypography.titleLarge),
        const SizedBox(height: AppDimensions.paddingSmall),
        RadioGroup<String>(
          groupValue: selected,
          onChanged: (v) =>
              ref.read(selectedPaymentMethodProvider.notifier).state = v!,
          child: Column(
            children: methods
                .map(
                  (m) => RadioListTile<String>(
                    value: m.$1,
                    activeColor: AppColors.accentMovie,
                    contentPadding: EdgeInsets.zero,
                    title: Row(
                      children: [
                        Icon(m.$2, size: 20, color: AppColors.textPrimary),
                        const SizedBox(width: 10),
                        Text(m.$1, style: AppTypography.titleMedium),
                      ],
                    ),
                    subtitle: Padding(
                      padding: const EdgeInsets.only(left: 30),
                      child: Text(m.$3, style: AppTypography.caption),
                    ),
                  ),
                )
                .toList(),
          ),
        ),
      ],
    );
  }

  Widget _cancellationPolicy() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          onTap: () => setState(() => _policyExpanded = !_policyExpanded),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                context.tr('Cancellation Policy'),
                style: AppTypography.titleLarge,
              ),
              Icon(
                _policyExpanded
                    ? Icons.expand_less_rounded
                    : Icons.expand_more_rounded,
                color: AppColors.textSecondary,
              ),
            ],
          ),
        ),
        if (_policyExpanded)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              'Cancel an upcoming demo ticket in My Tickets. The refund is simulated and no money moves.',
              style: AppTypography.bodySmall.copyWith(height: 1.5),
            ),
          ),
      ],
    );
  }
}
