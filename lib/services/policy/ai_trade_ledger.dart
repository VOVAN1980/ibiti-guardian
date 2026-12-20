import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/adapters/vault_portfolio_listener.dart';
import 'package:ibiti_guardian/services/market/market_data_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One trade the AI carried out: [usd] of [symbol] bought or sold at
/// [price] (USD per coin at that moment).
@immutable
class AiTrade {
  final String symbol;
  final bool isBuy;
  final double usd;
  final double price;
  final DateTime at;

  const AiTrade({
    required this.symbol,
    required this.isBuy,
    required this.usd,
    required this.price,
    required this.at,
  });

  double get quantity => usd / price;

  Map<String, dynamic> toJson() => {
        's': symbol,
        'b': isBuy,
        'u': usd,
        'p': price,
        't': at.toIso8601String(),
      };

  static AiTrade? fromJson(Object? json) {
    if (json is! Map) return null;
    final symbol = json['s'];
    final usd = json['u'];
    final price = json['p'];
    final at = DateTime.tryParse('${json['t']}');
    if (symbol is! String || usd is! num || price is! num || at == null) {
      return null;
    }
    if (!usd.isFinite || usd <= 0 || !price.isFinite || price <= 0) {
      return null;
    }
    return AiTrade(
      symbol: symbol,
      isBuy: json['b'] == true,
      usd: usd.toDouble(),
      price: price.toDouble(),
      at: at,
    );
  }
}

/// What the AI bought and sold today, for the «AI Мандат» daily loss limit
/// ([AutonomyMandate.maxDailyLossUsd]). The limit used to be stored and
/// never checked (2026-12-18).
///
/// Today's loss = what the AI's trades of today lost, per coin:
///  * sold what it bought today: (sell price − buy price) × that quantity;
///  * still holds what it bought today: (price now − buy price) × the rest.
/// A sale of a coin it did not buy today has no known cost and counts
/// nothing. Stablecoins are $1. A coin without a price now counts its open
/// part at cost (no profit, no loss). Only losses count: a winning coin
/// offsets a losing one, and the total is never below zero.
///
/// The day is the UTC day, like the daily trading limit
/// (DelegationController).
class AiTradeLedger {
  AiTradeLedger._() {
    _restore();
  }
  static final instance = AiTradeLedger._();

  static const _prefsKey = 'ai_trade_ledger_v1';

  static const stableSymbols = {
    'USDT',
    'USDC',
    'DAI',
    'FDUSD',
    'BUSD',
    'TUSD',
    'USDE',
    'USD1',
    'USDD',
    'PYUSD',
  };

  /// Tests: prices and the clock.
  @visibleForTesting
  double? Function(String symbol)? priceOverride;
  @visibleForTesting
  DateTime Function() clock = DateTime.now;

  final List<AiTrade> _trades = [];
  bool _restored = false;

  List<AiTrade> get todayTrades {
    final today = _dayKey(clock());
    return List.unmodifiable(
        _trades.where((t) => _dayKey(t.at) == today).toList());
  }

  /// Records a trade the AI carried out. Stablecoins and trades without a
  /// price are not recorded (they cannot gain or lose against the dollar,
  /// or cannot be valued).
  void record({
    required String? symbol,
    required bool isBuy,
    required double? usd,
  }) {
    final s = symbol?.trim().toUpperCase() ?? '';
    if (s.isEmpty || stableSymbols.contains(s)) return;
    if (usd == null || !usd.isFinite || usd <= 0) return;
    final price = priceOf(s);
    if (price == null || !price.isFinite || price <= 0) return;
    _dropOldDays();
    _trades.add(AiTrade(
      symbol: s,
      isBuy: isBuy,
      usd: usd,
      price: price,
      at: clock(),
    ));
    _persist();
  }

  /// The AI's loss today in USD (0 when it is even or ahead).
  double lossTodayUsd() {
    final bySymbol = <String, List<AiTrade>>{};
    for (final t in todayTrades) {
      bySymbol.putIfAbsent(t.symbol, () => []).add(t);
    }
    var pnl = 0.0;
    bySymbol.forEach((symbol, trades) {
      var boughtQty = 0.0, boughtUsd = 0.0, soldQty = 0.0, soldUsd = 0.0;
      for (final t in trades) {
        if (t.isBuy) {
          boughtQty += t.quantity;
          boughtUsd += t.usd;
        } else {
          soldQty += t.quantity;
          soldUsd += t.usd;
        }
      }
      if (boughtQty <= 0) return; // sold only: cost unknown
      final avgBuy = boughtUsd / boughtQty;
      final matched = soldQty < boughtQty ? soldQty : boughtQty;
      if (matched > 0) {
        final avgSell = soldUsd / soldQty;
        pnl += matched * (avgSell - avgBuy);
      }
      final open = boughtQty - matched;
      if (open > 0) {
        final now = priceOf(symbol);
        if (now != null && now.isFinite && now > 0) {
          pnl += open * (now - avgBuy);
        }
      }
    });
    return pnl < 0 ? -pnl : 0;
  }

  /// USD per coin now: the exchange price first (the coins the AI trades
  /// there), then the wallet's own price; stablecoins are $1.
  double? priceOf(String symbol) {
    final s = symbol.trim().toUpperCase();
    final hook = priceOverride;
    if (hook != null) return hook(s);
    if (stableSymbols.contains(s)) return 1;
    for (final a in MarketDataService.instance.cachedMarkets) {
      if (a.symbol.toUpperCase() == s && a.price.isFinite && a.price > 0) {
        return a.price;
      }
    }
    double? best;
    for (final a in VaultPortfolioListener.instance.summary?.allAssets ??
        const <WalletAsset>[]) {
      if (a.symbol.trim().toUpperCase() != s) continue;
      if (!a.priceAvailable || !a.priceUsd.isFinite || a.priceUsd <= 0) {
        continue;
      }
      if (best == null || a.priceUsd > best) best = a.priceUsd;
    }
    return best;
  }

  void _dropOldDays() {
    final today = _dayKey(clock());
    _trades.removeWhere((t) => _dayKey(t.at) != today);
  }

  static String _dayKey(DateTime time) {
    final utc = time.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${utc.year}-${two(utc.month)}-${two(utc.day)}';
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || _restored) return;
      final list = jsonDecode(raw);
      if (list is! List) return;
      final restored = list.map(AiTrade.fromJson).whereType<AiTrade>();
      // Trades recorded before the restore finished stay as well.
      _trades.insertAll(0, restored);
      _dropOldDays();
    } catch (e) {
      debugPrint('[AiTradeLedger] restore failed: $e');
    } finally {
      _restored = true;
    }
  }

  void _persist() {
    final data = jsonEncode(_trades.map((t) => t.toJson()).toList());
    SharedPreferences.getInstance()
        .then((p) => p.setString(_prefsKey, data))
        .catchError((Object e) {
      debugPrint('[AiTradeLedger] save failed: $e');
      return false;
    });
  }

  @visibleForTesting
  void resetForTest() {
    _trades.clear();
    _restored = true;
    priceOverride = null;
    clock = DateTime.now;
  }
}
