import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:in_app_purchase/in_app_purchase.dart';

import '../repositories/repositories.dart';

/// Store billing for MetAfter Pro (DESIGN_SPEC §11.3).
///
/// Product ids must exist in Play Console / App Store Connect:
///   * `metafter_pro_monthly`  — Pro, monthly subscription
///   * `metafter_pro_yearly`   — Pro, annual subscription
///   * `metafter_starter_monthly` / `metafter_starter_yearly` — Starter tier
///
/// Until the store-side products are configured, [available] stays false and
/// the pricing screen explains that purchases aren't live yet. Verification
/// is local-only for now (no server receipt validation) — acceptable while
/// Pro gates convenience features, revisit before real money matters.
class PurchaseService {
  PurchaseService._();

  static final PurchaseService instance = PurchaseService._();

  static const Set<String> _productIds = {
    'metafter_pro_monthly',
    'metafter_pro_yearly',
    'metafter_starter_monthly',
    'metafter_starter_yearly',
  };

  final InAppPurchase _iap = InAppPurchase.instance;
  SettingsRepository? _settings;
  StreamSubscription<List<PurchaseDetails>>? _sub;

  /// Store reachable AND at least one product configured.
  final ValueNotifier<bool> available = ValueNotifier(false);
  Map<String, ProductDetails> _products = {};

  /// Fires with a user-displayable message on purchase errors.
  void Function(String message)? onError;

  Future<void> init(SettingsRepository settings) async {
    _settings = settings;
    _sub ??= _iap.purchaseStream.listen(_onPurchases, onError: (Object e) {
      debugPrint('PurchaseService: stream error: $e');
    });
    try {
      if (!await _iap.isAvailable()) {
        available.value = false;
        return;
      }
      final resp = await _iap.queryProductDetails(_productIds);
      _products = {for (final p in resp.productDetails) p.id: p};
      available.value = _products.isNotEmpty;
      if (resp.notFoundIDs.isNotEmpty) {
        debugPrint('PurchaseService: products not configured in the store '
            'yet: ${resp.notFoundIDs}');
      }
    } catch (e) {
      debugPrint('PurchaseService: init failed: $e');
      available.value = false;
    }
  }

  /// Launches the platform purchase sheet. Returns false when the product is
  /// not configured / store unavailable (caller explains).
  Future<bool> buy(String productId) async {
    final product = _products[productId];
    if (product == null) return false;
    try {
      return await _iap.buyNonConsumable(
        purchaseParam: PurchaseParam(productDetails: product),
      );
    } catch (e) {
      debugPrint('PurchaseService: buy failed: $e');
      onError?.call('Could not start the purchase. Please try again.');
      return false;
    }
  }

  Future<void> restore() async {
    try {
      await _iap.restorePurchases();
    } catch (e) {
      debugPrint('PurchaseService: restore failed: $e');
      onError?.call('Could not restore purchases.');
    }
  }

  Future<void> _onPurchases(List<PurchaseDetails> purchases) async {
    for (final p in purchases) {
      switch (p.status) {
        case PurchaseStatus.purchased:
        case PurchaseStatus.restored:
          // Any of the tiers unlocks Pro gating for now (limits are the same
          // switch); tier-specific limits can key off the product id later.
          await _settings?.setIsPro(true);
          if (p.pendingCompletePurchase) {
            await _iap.completePurchase(p);
          }
        case PurchaseStatus.error:
          onError?.call(
              p.error?.message ?? 'The purchase failed. Please try again.');
          if (p.pendingCompletePurchase) {
            await _iap.completePurchase(p);
          }
        case PurchaseStatus.canceled:
          if (p.pendingCompletePurchase) {
            await _iap.completePurchase(p);
          }
        case PurchaseStatus.pending:
          break; // sheet still open / awaiting approval
      }
    }
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    _sub = null;
  }
}
