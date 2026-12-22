import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:monekin/core/database/services/user-setting/private_mode_service.dart';
import 'package:monekin/core/presentation/helpers/import_amount.dart';
import 'package:monekin/core/services/notifications/text_import.dart';
import 'package:monekin/i18n/generated/translations.g.dart';

/// The host is inside AppLockGate, above the content navigator. Only the
/// notification itself accepts pointer events.
class PurchaseBannerHost extends StatefulWidget {
  const PurchaseBannerHost({required this.onAdd, super.key});

  final Future<void> Function(BuildContext, ParsedPurchase) onAdd;

  @override
  State<PurchaseBannerHost> createState() => PurchaseBannerHostState();
}

class PurchaseBannerHostState extends State<PurchaseBannerHost> {
  ParsedPurchase? _purchase;
  int _revision = 0;

  void show(ParsedPurchase purchase) {
    setState(() {
      _purchase = purchase;
      _revision++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final purchase = _purchase;
    if (purchase == null) return const SizedBox.shrink();

    final revision = _revision;
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: _PurchaseBanner(
              key: ValueKey(revision),
              purchase: purchase,
              onClose: (add) {
                if (revision != _revision || _purchase == null) return;
                setState(() => _purchase = null);
                if (add) unawaited(widget.onAdd(context, purchase));
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _PurchaseBanner extends StatefulWidget {
  const _PurchaseBanner({
    required super.key,
    required this.purchase,
    required this.onClose,
  });

  final ParsedPurchase purchase;
  final ValueChanged<bool> onClose;

  @override
  State<_PurchaseBanner> createState() => _PurchaseBannerState();
}

class _PurchaseBannerState extends State<_PurchaseBanner>
    with SingleTickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 240),
    reverseDuration: const Duration(milliseconds: 160),
  );
  late final Timer _timeout;
  late final AppLifecycleListener _lifecycle;
  late final StreamSubscription<bool> _privacy;
  final _hideDetails = PrivateModeService.instance.isPrivate;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _timeout = Timer(const Duration(seconds: 10), _dismiss);
    _lifecycle = AppLifecycleListener(onInactive: _hide);
    _privacy = PrivateModeService.instance.privateModeStream.listen((
      isPrivate,
    ) {
      if (isPrivate && !_hideDetails) _hide();
    });
    _animation.forward();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) && !_closing) {
      _animation.value = 1;
    }
  }

  @override
  void dispose() {
    _timeout.cancel();
    _lifecycle.dispose();
    unawaited(_privacy.cancel());
    _animation.dispose();
    super.dispose();
  }

  void _hide() => _finish(false);
  void _add() => _finish(true);

  void _finish(bool add) {
    if (!mounted || _closing) return;
    _closing = true;
    _timeout.cancel();
    widget.onClose(add);
  }

  Future<void> _dismiss() async {
    if (_closing || _animation.status == AnimationStatus.reverse) return;
    if (!MediaQuery.disableAnimationsOf(context)) {
      await _animation.reverse();
    }
    _hide();
  }

  @override
  Widget build(BuildContext context) {
    final motion = _animation.drive(CurveTween(curve: Curves.easeOutCubic));

    return SlideTransition(
      position: Tween(
        begin: const Offset(0, -1),
        end: Offset.zero,
      ).animate(motion),
      child: FadeTransition(
        opacity: motion,
        child: Dismissible(
          key: const ValueKey('purchase-notification'),
          direction: DismissDirection.up,
          resizeDuration: null,
          movementDuration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160),
          onDismissed: (_) => _hide(),
          child: _buildCard(context),
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context) {
    final t = Translations.of(context);
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Material(
        elevation: 5,
        color: colors.surfaceContainerHigh,
        shadowColor: colors.shadow.withValues(alpha: .32),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(color: colors.outlineVariant),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
          child: Row(
            children: [
              Expanded(child: _details(context)),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _add,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                ),
                child: Text(t.ui_actions.add),
              ),
              IconButton(
                tooltip: t.ui_actions.close,
                icon: const Icon(Icons.close_rounded, size: 20),
                onPressed: _dismiss,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _details(BuildContext context) {
    final t = Translations.of(context);
    final theme = Theme.of(context);
    if (_hideDetails) {
      return Semantics(
        liveRegion: true,
        child: Text(
          t.ferux_text.private_preview,
          style: theme.textTheme.titleSmall,
        ),
      );
    }

    final purchase = widget.purchase;
    final amount = formatImportAmount(
      Localizations.localeOf(context),
      purchase.amountMinor,
      purchase.currency,
    );
    final description =
        purchase.merchant ??
        (purchase.debit ? t.ferux_diagnostics.debit : t.ferux_text.purchase);

    return Semantics(
      liveRegion: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: 2,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              amount,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Row(
            children: [
              Flexible(
                child: Text(
                  description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              if (purchase.cardLastFour case final ending?)
                Text(' · $ending', style: theme.textTheme.bodyMedium),
            ],
          ),
        ],
      ),
    );
  }
}
