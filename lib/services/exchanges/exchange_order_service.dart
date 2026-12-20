import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:ibiti_guardian/services/exchanges/exchange_account_store.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_order_history_store.dart';
import 'package:ibiti_guardian/services/exchanges/okx_exchange_service.dart';
import 'package:ibiti_guardian/services/market/market_memory_service.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/policy/delegation_controller.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

class ExchangeOrderResult {
  final bool isSuccess;
  final String? orderId;
  final double executedQty;
  final double executedPrice;
  final String? errorMessage;

  /// Why Guardian itself refused the order, so the assistant does not have
  /// to recognise the (translated) [errorMessage]: one of
  /// [ExchangeOrderError]. null for success or an exchange's own error.
  final String? errorCode;

  /// The exchange minimum order value in USD, for
  /// [ExchangeOrderError.minOrder].
  final double? minOrderUsd;

  /// The entry in [ExchangeOrderHistoryStore] (set by
  /// [ExchangeOrderService.placeMarketOrder] once the exchange answered).
  final String? historyId;

  ExchangeOrderResult({
    required this.isSuccess,
    this.orderId,
    this.executedQty = 0.0,
    this.executedPrice = 0.0,
    this.errorMessage,
    this.errorCode,
    this.minOrderUsd,
    this.historyId,
  });

  ExchangeOrderResult withHistoryId(String? id) => ExchangeOrderResult(
        isSuccess: isSuccess,
        orderId: orderId,
        executedQty: executedQty,
        executedPrice: executedPrice,
        errorMessage: errorMessage,
        errorCode: errorCode,
        minOrderUsd: minOrderUsd,
        historyId: id,
      );
}

/// Codes for [ExchangeOrderResult.errorCode].
abstract final class ExchangeOrderError {
  static const policyBlocked = 'policy_blocked';
  static const dailyLimit = 'daily_limit';
  static const pairMissing = 'pair_missing';
  static const insufficient = 'insufficient';
  static const minOrder = 'min_order';
}

/// "API keys not configured", in the app language.
String _noApiKeysText() => LocalizationService.instance
    .t('mktOrderNoApiKeys', {'default': 'API keys not configured'});

/// "Network or parse error: ...", in the app language.
String _networkErrorText(Object e) => LocalizationService.instance.t(
    'mktOrderNetworkError',
    {'error': e, 'default': 'Network or parse error: {error}'});

/// "Execution error: ...", in the app language.
String _execErrorText(Object e) => LocalizationService.instance.t(
    'mktOrderExecError', {'error': e, 'default': 'Execution error: {error}'});

abstract class ExchangeExecutionAdapter {
  Future<ExchangeOrderResult> executeMarketOrder({
    required String symbol,
    required bool isBuy,
    required double amount,
    required double price,
  });

  Future<Map<String, dynamic>?> getSymbolRules(String symbol);
  Future<double> fetchAssetBalance(String asset);
}

class ExchangeOrderService {
  ExchangeOrderService._();
  static final ExchangeOrderService instance = ExchangeOrderService._();

  static const _log = GuardianLogger('ExchangeOrderService');

  final Map<String, ExchangeExecutionAdapter> _adapters = {
    'mexc': MexcSpotExecutionAdapter(),
    'okx': OkxSpotExecutionAdapter(),
    'binance': BinanceSpotExecutionAdapter(),
    'gateio': GateioSpotExecutionAdapter(),
  };

  ExchangeExecutionAdapter? adapterFor(String exchangeId) =>
      _adapters[exchangeId.toLowerCase()];

  void setAdapterForTest(String exchangeId, ExchangeExecutionAdapter adapter) {
    _adapters[exchangeId.toLowerCase()] = adapter;
  }

  void resetAdaptersForTest() {
    _adapters['mexc'] = MexcSpotExecutionAdapter();
    _adapters['okx'] = OkxSpotExecutionAdapter();
    _adapters['binance'] = BinanceSpotExecutionAdapter();
    _adapters['gateio'] = GateioSpotExecutionAdapter();
  }

  /// The order source of the trade window (the user's own order, also when
  /// the AI prepared the window in «Ручной» and the user confirmed it).
  static const String userSource = 'ui';

  /// Orders the AI places itself (voice / market chat / general chat /
  /// automation) — everything except the trade window.
  static bool isAiSource(String source) => source != userSource;

  /// The gate summary of an AI exchange order. The assistant builds the
  /// confirmation card from it, and [placeMarketOrder] checks that the
  /// confirmation it is given was issued for exactly this order
  /// ([AiGateDecision.matches]): same exchange, coin, side and (at most) the
  /// confirmed value.
  static AiActionSummary aiOrderSummary({
    required String exchangeId,
    required String symbol,
    required bool isBuy,
    required double valueUsd,
    String title = '',
    String amountLabel = '',
    String? feeLabel,
    String source = 'unknown',
  }) {
    return AiActionSummary(
      kind: AiActionKind.cexOrder,
      title: title,
      amountLabel: amountLabel,
      valueUsd: valueUsd,
      isBuy: isBuy,
      feeLabel: feeLabel,
      venue: exchangeId.trim().toLowerCase(),
      assetSymbol: _baseAsset(symbol),
      source: source,
    );
  }

  /// Why the AI may not place this order on its own, or null if it may.
  String? _aiMandateBlock({
    required AiControlSettings settings,
    required String exchangeId,
    required String symbol,
    required bool isBuy,
    required double valueUsdt,
  }) {
    final mandate = settings.mandate;
    final t = LocalizationService.instance;
    if (!settings.allowedActions.contains(AiAction.swap)) {
      return t.t('mktAiBlockNoTrading', {
        'default':
            'Blocked by AI Policy: trading is not allowed for the AI in AI Control.'
      });
    }
    if (!mandate.allowsVenue(exchangeId)) {
      return t.t('mktAiBlockVenue', {
        'exchange': exchangeId,
        'default':
            'Blocked by AI Policy: {exchange} is outside the AI mandate venues.'
      });
    }
    final base = _baseAsset(symbol);
    if (!mandate.allowsAsset(base)) {
      return t.t('mktAiBlockAsset', {
        'asset': base,
        'default':
            'Blocked by AI Policy: {asset} is outside the AI mandate assets.'
      });
    }
    if (isBuy && valueUsdt > mandate.maxPositionUsd) {
      return t.t('mktAiBlockPositionCap', {
        'value': valueUsdt.toStringAsFixed(2),
        'cap': mandate.maxPositionUsd.toStringAsFixed(2),
        'default':
            'Blocked by AI Policy: order value (\${value}) exceeds the AI position cap of \${cap}.'
      });
    }
    // «AI Мандат» daily loss: past it, no new AI buys today.
    final loss = AiActionGate.dailyLossRefusal(
        appliesToBuy: isBuy, cap: mandate.maxDailyLossUsd);
    if (loss != null) return loss;
    return null;
  }

  static String _baseAsset(String symbol) {
    final s = symbol.toUpperCase().replaceAll(RegExp(r'[-/_]'), '');
    for (final quote in const ['USDT', 'USDC', 'EUR']) {
      if (s.length > quote.length && s.endsWith(quote)) {
        return s.substring(0, s.length - quote.length);
      }
    }
    return s;
  }

  /// Places a spot market order on a connected CEX.
  ///
  /// [source] 'ui' is the user's own order from the trade window: it works
  /// in every AI mode, also in «Советник» (the PIN is asked in the window).
  /// Any other source is the AI's own order: it needs [aiGate], a live
  /// decision from [AiActionGate.confirm] issued for this very order, and
  /// stays within the AI permissions, «AI Мандат» and the daily limit.
  ///
  /// Every order the exchange answered is saved to
  /// [ExchangeOrderHistoryStore]; the result carries its `historyId`.
  Future<ExchangeOrderResult> placeMarketOrder({
    required String exchangeId,
    required String symbol,
    required bool isBuy,
    required double amount,
    required double price,
    String source = userSource,
    AiGateDecision? aiGate,
  }) async {
    final id = exchangeId.toLowerCase();
    final adapter = _adapters[id];

    final mode = AiControlService.instance.settings.mode;
    final modeStr = mode == AiMode.manual
        ? 'manual'
        : mode == AiMode.guarded
            ? 'guarded'
            : 'fullAutonomy';

    // Orders the AI places itself (voice / chat / automation — the trade
    // window passes 'ui') are bound by the AI rules below.
    final isAiOrder = isAiSource(source);
    final txValueUsdt = isBuy ? amount : amount * price;

    Future<ExchangeOrderResult> blocked(String msg,
        {String code = ExchangeOrderError.policyBlocked}) async {
      await MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source,
        aiMode: modeStr,
        result: 'blocked',
        amount: amount,
        priceThen: price,
        reason: msg,
        rawInput: 'CEX spot order on $exchangeId',
      );
      return ExchangeOrderResult(
          isSuccess: false, errorMessage: msg, errorCode: code);
    }

    if (isAiOrder) {
      // «Советник»: the AI only advises. The user's own orders still work.
      if (mode == AiMode.manual) {
        return blocked('Blocked: the AI only advises in «Advisor» mode.');
      }
      // Defense in depth: no AI order without the gate's confirmation for
      // exactly this order (the card + PIN, or the no-PIN rules).
      final summary = aiOrderSummary(
        exchangeId: id,
        symbol: symbol,
        isBuy: isBuy,
        valueUsd: txValueUsdt,
        source: source,
      );
      final gate = aiGate;
      if (gate == null || !gate.mayExecute || !gate.matches(summary)) {
        return blocked(
            'Blocked: AI order without a matching confirmation (AI action gate).');
      }
    }

    if (adapter == null) {
      final msg = 'Unsupported or unimplemented exchange: $exchangeId';
      _log.e(msg);
      return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
    }

    try {
      // 1. Check if connected
      final isConnected = await ExchangeAccountStore.instance.isConnected(id);
      if (!isConnected) {
        final msg = LocalizationService.instance.t('mktOrderNotConnected', {
          'exchange': exchangeId,
          'default': 'Exchange {exchange} is not connected.',
        });
        return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
      }

      // 1B. Check if active in Policy
      final settings = AiControlService.instance.settings;
      final displayName = id == 'gateio'
          ? 'Gate.io'
          : (id == 'mexc' ? 'MEXC' : (id == 'binance' ? 'Binance' : 'OKX'));
      if (!settings.activeSources.contains(id)) {
        final msg = LocalizationService.instance.t('mktOrderSourceOff', {
          'name': displayName,
          'default': '{name} Spot is switched off in Policy. '
              'Switch {name} Spot on as a trading source.',
        });
        return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
      }

      String quoteAsset = 'USDT';

      // 1BB. Check if OKX pair is available in the region
      if (id == 'okx') {
        final base = symbol
            .replaceAll('USDT', '')
            .replaceAll('USDC', '')
            .replaceAll('EUR', '')
            .replaceAll('-', '')
            .replaceAll('/', '')
            .toUpperCase();
        final region =
            await ExchangeAccountStore.instance.getOkxRegion() ?? 'global';
        final bestPair =
            await OkxExchangeService.instance.findBestPair(base, region);
        if (bestPair == null) {
          final msg = LocalizationService.instance.t('mktOrderPairRegion', {
            'name': displayName,
            'symbol': symbol,
            'default': '{name} Spot: the {symbol} pair is not available for '
                'trading in your region.',
          });
          return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
        }
        quoteAsset = bestPair.split('-')[1];
      }

      // 1C. Check if balance is at least minTradeBalance in quote asset (only for BUY)
      if (isBuy) {
        final balance = await adapter.fetchAssetBalance(quoteAsset);
        final minTradeBal = settings.minTradeBalance;
        if (balance < minTradeBal) {
          // The assistant tells this failure by «Insufficient» /
          // «баланс меньше» (GuardianAssistantService._cexFailureResponse).
          final msg = LocalizationService.instance.t('mktOrderMinBalance', {
            'name': displayName,
            'min': minTradeBal.toStringAsFixed(0),
            'asset': quoteAsset,
            'default': 'Insufficient balance: {name} Spot has less than '
                '{min} {asset}. Trading unavailable.',
          });
          return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
        }
      }

      // 2. Normalize Symbol (e.g., VIM/USDT -> VIMUSDT)
      final normSymbol = normalizeSpotSymbol(symbol, quote: quoteAsset);

      // 3. Policy Limit Gate Check (Kill Switch, Daily Limit, Per-Tx Limit).
      // AI permissions (mode, kill switch, expiry) bind the AI's own orders
      // only: the user's own window order works in every mode.
      if (isAiOrder && !settings.isActive) {
        return blocked(LocalizationService.instance.t('mktAiBlockDisabled', {
          'default':
              'Blocked by AI Policy: AI trading is off (Kill Switch on or permissions expired).'
        }));
      }

      final delegation = DelegationController.instance;

      // The AI's own orders are bound by the AI mandate, which the
      // assistant presents as active.
      if (isAiOrder) {
        final mandateBlock = _aiMandateBlock(
          settings: settings,
          exchangeId: id,
          symbol: symbol,
          isBuy: isBuy,
          valueUsdt: txValueUsdt,
        );
        if (mandateBlock != null) return blocked(mandateBlock);
      }

      // Daily budget: buys always; the AI's own sells too (selling the whole
      // balance used to be unlimited).
      if (isBuy || isAiOrder) {
        if (!delegation.canSpend(txValueUsdt)) {
          return blocked(
              LocalizationService.instance.t('mktBlockDailyBudget', {
                'value': txValueUsdt.toStringAsFixed(2),
                'usage': delegation.usageSummary(),
                'default':
                    'Blocked: order value (\${value}) exceeds the remaining daily budget. {usage}'
              }),
              code: ExchangeOrderError.dailyLimit);
        }
      }

      // 4. Check Symbol Rules & Existence
      final rules = await adapter.getSymbolRules(normSymbol);
      if (rules == null) {
        final msg = LocalizationService.instance.t('mktPairMissing', {
          'symbol': normSymbol,
          'exchange': exchangeId,
          'default':
              'Pair {symbol} does not exist on the {exchange} Spot market.'
        });
        await MarketMemoryService.instance.record(
          action: isBuy ? 'buy' : 'sell',
          symbol: symbol,
          source: source,
          aiMode: modeStr,
          result: 'failed',
          amount: amount,
          priceThen: price,
          reason: msg,
          rawInput: 'CEX spot order on $exchangeId',
        );
        return ExchangeOrderResult(
            isSuccess: false,
            errorMessage: msg,
            errorCode: ExchangeOrderError.pairMissing);
      }

      final double minQty = rules['minQty'] ?? 0.0;
      final double minNotional = rules['minNotional'] ?? 0.0;
      final String baseAsset = rules['baseAsset'] ?? '';
      quoteAsset = rules['quoteAsset'] ?? 'USDT';

      // 5. Pre-trade Validation (Balance & Limits)
      if (isBuy) {
        // Amount is USDT value we want to spend
        final balance = await adapter.fetchAssetBalance(quoteAsset);
        if (balance < amount) {
          final msg = LocalizationService.instance.t('mktInsufficientBalance', {
            'asset': quoteAsset,
            'balance': balance,
            'amount': amount,
            'default':
                'Insufficient {asset} balance. Available: {balance}, required: {amount}'
          });
          await MarketMemoryService.instance.record(
            action: 'buy',
            symbol: symbol,
            source: source,
            aiMode: modeStr,
            result: 'failed',
            amount: amount,
            priceThen: price,
            reason: msg,
            rawInput: 'CEX spot order on $exchangeId',
          );
          return ExchangeOrderResult(
              isSuccess: false,
              errorMessage: msg,
              errorCode: ExchangeOrderError.insufficient);
        }

        if (amount < minNotional) {
          final msg = LocalizationService.instance.t('mktBelowMinOrder', {
            'value': amount.toStringAsFixed(2),
            'min': minNotional.toStringAsFixed(2),
            'default':
                'Order value (\${value}) is below the exchange minimum (\${min}).'
          });
          await MarketMemoryService.instance.record(
            action: 'buy',
            symbol: symbol,
            source: source,
            aiMode: modeStr,
            result: 'blocked',
            amount: amount,
            priceThen: price,
            reason: msg,
            rawInput: 'CEX spot order on $exchangeId',
          );
          return ExchangeOrderResult(
              isSuccess: false,
              errorMessage: msg,
              errorCode: ExchangeOrderError.minOrder,
              minOrderUsd: minNotional);
        }
      } else {
        // Amount is token quantity we want to sell
        final balance = await adapter.fetchAssetBalance(baseAsset);
        if (balance < amount) {
          final msg = LocalizationService.instance.t('mktInsufficientBalance', {
            'asset': baseAsset,
            'balance': balance,
            'amount': amount,
            'default':
                'Insufficient {asset} balance. Available: {balance}, required: {amount}'
          });
          await MarketMemoryService.instance.record(
            action: 'sell',
            symbol: symbol,
            source: source,
            aiMode: modeStr,
            result: 'failed',
            amount: amount,
            priceThen: price,
            reason: msg,
            rawInput: 'CEX spot order on $exchangeId',
          );
          return ExchangeOrderResult(
              isSuccess: false,
              errorMessage: msg,
              errorCode: ExchangeOrderError.insufficient);
        }

        if (amount < minQty) {
          final msg = LocalizationService.instance.t('mktBelowMinQty', {
            'qty': amount,
            'min': minQty,
            'default':
                'Order quantity ({qty}) is below the exchange minimum ({min}).'
          });
          await MarketMemoryService.instance.record(
            action: 'sell',
            symbol: symbol,
            source: source,
            aiMode: modeStr,
            result: 'blocked',
            amount: amount,
            priceThen: price,
            reason: msg,
            rawInput: 'CEX spot order on $exchangeId',
          );
          return ExchangeOrderResult(
              isSuccess: false,
              errorMessage: msg,
              errorCode: ExchangeOrderError.minOrder,
              minOrderUsd: minNotional > 0 ? minNotional : null);
        }

        final notionalValue = amount * price;
        if (notionalValue < minNotional) {
          final msg = LocalizationService.instance.t('mktBelowMinOrder', {
            'value': notionalValue.toStringAsFixed(2),
            'min': minNotional.toStringAsFixed(2),
            'default':
                'Order value (\${value}) is below the exchange minimum (\${min}).'
          });
          await MarketMemoryService.instance.record(
            action: 'sell',
            symbol: symbol,
            source: source,
            aiMode: modeStr,
            result: 'blocked',
            amount: amount,
            priceThen: price,
            reason: msg,
            rawInput: 'CEX spot order on $exchangeId',
          );
          return ExchangeOrderResult(
              isSuccess: false,
              errorMessage: msg,
              errorCode: ExchangeOrderError.minOrder,
              minOrderUsd: minNotional);
        }
      }

      // 5b. An AI order granted without the PIN: the PIN setting may have been
      // turned on, or the wallet locked, during the calls above (D6). Then
      // it is not placed without the user's confirmation.
      final noPinGrant = aiGate;
      if (noPinGrant != null && noPinGrant.withoutPin) {
        final pinNow = AiControlService.instance.settings.pinRequiredForAi;
        final locked = !IBITIVaultService.instance.isUnlocked;
        if (pinNow || locked) {
          final msg = LocalizationService.instance
              .t(pinNow ? 'aiExecStopPinTurnedOn' : 'aiExecStopVaultLocked', {
            'default': pinNow
                ? 'PIN confirmation was turned on, so the AI did not place the order.'
                : 'The wallet is locked, so the AI did not place the order.',
          });
          return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
        }
      }

      // 6. Execute Market Order
      final result = await adapter.executeMarketOrder(
        symbol: normSymbol,
        isBuy: isBuy,
        amount: amount,
        price: price,
      );

      // If successful, commit usage to the daily budget (buys, and AI sells).
      if (result.isSuccess && (isBuy || isAiOrder)) {
        delegation.commitUsage(txValueUsdt);
      }

      // 7. Record result in Market Memory
      await MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source,
        aiMode: modeStr,
        result: result.isSuccess ? 'confirmed' : 'failed',
        amount: amount,
        priceThen: price,
        reason: result.isSuccess ? null : result.errorMessage,
        rawInput: 'CEX spot order on $exchangeId',
      );

      // 8. The order goes into the common transaction history («Биржа»).
      final historyId = await _recordHistory(
        exchangeId: id,
        baseAsset: baseAsset.isNotEmpty ? baseAsset : _baseAsset(symbol),
        quoteAsset: quoteAsset,
        isBuy: isBuy,
        amount: amount,
        price: price,
        byAi: isAiOrder,
        result: result,
      );

      return result.withHistoryId(historyId);
    } catch (e) {
      final msg = _execErrorText(e);
      _log.e(msg);
      return ExchangeOrderResult(isSuccess: false, errorMessage: msg);
    }
  }

  Future<String?> _recordHistory({
    required String exchangeId,
    required String baseAsset,
    required String quoteAsset,
    required bool isBuy,
    required double amount,
    required double price,
    required bool byAi,
    required ExchangeOrderResult result,
  }) async {
    try {
      final entry = await ExchangeOrderHistoryStore.instance.record(
        exchange: exchangeId,
        symbol: baseAsset,
        quote: quoteAsset,
        isBuy: isBuy,
        amount: amount,
        price: result.isSuccess && result.executedPrice > 0
            ? result.executedPrice
            : price,
        executedQty: result.isSuccess ? result.executedQty : 0,
        status: !result.isSuccess
            ? ExchangeOrderRecord.statusFailed
            : (result.executedQty > 0
                ? ExchangeOrderRecord.statusFilled
                : ExchangeOrderRecord.statusPlaced),
        byAi: byAi,
        orderId: result.orderId,
        error: result.isSuccess ? null : result.errorMessage,
      );
      return entry.id;
    } catch (e) {
      _log.w('Order history write failed: $e');
      return null;
    }
  }
}

class MexcSpotExecutionAdapter implements ExchangeExecutionAdapter {
  static const _baseUrl = 'https://api.mexc.com';

  Future<Map<String, String>> _getAuthHeaders(String apiKey) async {
    return {
      'X-MEXC-APIKEY': apiKey,
      'Content-Type': 'application/json',
    };
  }

  String _hmacSha256(String secret, String input) {
    final keyBytes = utf8.encode(secret);
    final inputBytes = utf8.encode(input);
    final hmac = Hmac(sha256, keyBytes);
    return hmac.convert(inputBytes).toString();
  }

  @override
  Future<ExchangeOrderResult> executeMarketOrder({
    required String symbol,
    required bool isBuy,
    required double amount,
    required double price,
  }) async {
    try {
      final creds = await ExchangeAccountStore.instance.getCredentials('mexc');
      if (creds == null) {
        return ExchangeOrderResult(
            isSuccess: false, errorMessage: _noApiKeysText());
      }

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;

      final timestamp = DateTime.now().millisecondsSinceEpoch;

      // Fetch symbol rules to get stepSize
      final normSymbol = normalizeSpotSymbol(symbol);
      final rules = await getSymbolRules(normSymbol);
      final double stepSize = rules?['stepSize'] ?? 0.0;

      final Map<String, String> params = {
        'symbol': normSymbol,
        'side': isBuy ? 'BUY' : 'SELL',
        'type': 'MARKET',
        'timestamp': timestamp.toString(),
      };

      if (isBuy) {
        // For market buy, we spend USDT (quoteOrderQty)
        params['quoteOrderQty'] = amount.toStringAsFixed(2);
      } else {
        // For market sell, we sell token quantity
        params['quantity'] = _formatQuantity(amount, stepSize);
      }

      // Generate query string and signature
      final queryString = Uri(queryParameters: params).query;
      final signature = _hmacSha256(secret, queryString);
      final url = '$_baseUrl/api/v3/order?$queryString&signature=$signature';

      final response = await http.post(
        Uri.parse(url),
        headers: await _getAuthHeaders(apiKey),
      );

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        final orderId = data['orderId']?.toString();
        final execQty =
            double.tryParse(data['executedQty']?.toString() ?? '') ?? 0.0;
        final cumQuote =
            double.tryParse(data['cummulativeQuoteQty']?.toString() ?? '') ??
                0.0;
        final execPrice = execQty > 0 ? cumQuote / execQty : price;

        return ExchangeOrderResult(
          isSuccess: true,
          orderId: orderId,
          executedQty: execQty,
          executedPrice: execPrice,
        );
      } else {
        final code = data['code'];
        final errorMsg =
            data['msg']?.toString() ?? 'API error: ${response.statusCode}';

        final errLower = errorMsg.toLowerCase();
        if (errLower.contains('pair not allowed') ||
            errLower.contains('permission') ||
            errLower.contains('api-key') ||
            errLower.contains('ip') ||
            code == -2015) {
          final customMsg =
              LocalizationService.instance.t('mktOrderMexcPairNotAllowed', {
            'symbol': normSymbol,
            'default': 'This trading pair is not allowed in your MEXC API '
                'settings. Open MEXC → API Key → Trading Pairs → add {symbol}.',
          });
          return ExchangeOrderResult(isSuccess: false, errorMessage: customMsg);
        }

        return ExchangeOrderResult(isSuccess: false, errorMessage: errorMsg);
      }
    } catch (e) {
      return ExchangeOrderResult(
          isSuccess: false, errorMessage: _networkErrorText(e));
    }
  }

  @override
  Future<double> fetchAssetBalance(String asset) async {
    try {
      final creds = await ExchangeAccountStore.instance.getCredentials('mexc');
      if (creds == null) return 0.0;

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;

      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final queryString = 'timestamp=$timestamp';
      final signature = _hmacSha256(secret, queryString);

      final url =
          '$_baseUrl/api/v3/account?timestamp=$timestamp&signature=$signature';
      final response = await http.get(
        Uri.parse(url),
        headers: await _getAuthHeaders(apiKey),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final balances = data['balances'] as List?;
        if (balances != null) {
          final target = asset.toUpperCase();
          for (final bal in balances) {
            if (bal['asset'] == target) {
              return double.tryParse(bal['free'].toString()) ?? 0.0;
            }
          }
        }
      }
    } catch (_) {}
    return 0.0;
  }

  @override
  Future<Map<String, dynamic>?> getSymbolRules(String symbol) async {
    try {
      final normSymbol = normalizeSpotSymbol(symbol);
      final url = '$_baseUrl/api/v3/exchangeInfo?symbol=$normSymbol';
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) return null;

      final data = jsonDecode(response.body);
      final symbols = data['symbols'] as List?;
      if (symbols == null || symbols.isEmpty) return null;

      final symbolInfo = symbols[0];
      final status = symbolInfo['status']?.toString().toUpperCase();
      if (status != 'TRADING' && status != 'ENABLED') {
        // MEXC status could be TRADING
      }

      double minQty = 0.0;
      double stepSize = 0.0;
      double minNotional = 5.0; // Default fallback for CEX Spot

      final filters = symbolInfo['filters'] as List?;
      if (filters != null) {
        for (final f in filters) {
          final type = f['filterType']?.toString().toUpperCase();
          if (type == 'LOT_SIZE') {
            minQty = double.tryParse(f['minQty']?.toString() ?? '') ?? 0.0;
            stepSize = double.tryParse(f['stepSize']?.toString() ?? '') ?? 0.0;
          } else if (type == 'MIN_NOTIONAL') {
            minNotional =
                double.tryParse(f['minNotional']?.toString() ?? '') ?? 5.0;
          }
        }
      }

      return {
        'symbol': symbolInfo['symbol'],
        'baseAsset': symbolInfo['baseAsset'],
        'quoteAsset': symbolInfo['quoteAsset'],
        'minQty': minQty,
        'stepSize': stepSize,
        'minNotional': minNotional,
      };
    } catch (_) {
      return null;
    }
  }

  String _formatQuantity(double value, double stepSize) {
    if (stepSize <= 0) return value.toString();
    final double factor = 1 / stepSize;
    final rounded = (value * factor).floorToDouble() / factor;

    final stepStr = stepSize.toString();
    int decimals = 0;
    if (stepStr.contains('.')) {
      decimals = stepStr.split('.')[1].length;
    }
    return rounded.toStringAsFixed(decimals);
  }
}

String normalizeSpotSymbol(String symbol, {String quote = 'USDT'}) {
  final clean = symbol.replaceAll('/', '').toUpperCase();
  if (clean.endsWith(quote)) {
    return clean;
  }
  return '$clean$quote';
}

class OkxSpotExecutionAdapter implements ExchangeExecutionAdapter {
  Future<String> _getBaseUrl() async {
    final region = await ExchangeAccountStore.instance.getOkxRegion();
    return region == 'eea' ? 'https://eea.okx.com' : 'https://www.okx.com';
  }

  String _hmacSha256Base64(String secret, String input) {
    final keyBytes = utf8.encode(secret);
    final inputBytes = utf8.encode(input);
    final hmac = Hmac(sha256, keyBytes);
    return base64.encode(hmac.convert(inputBytes).bytes);
  }

  @override
  Future<ExchangeOrderResult> executeMarketOrder({
    required String symbol,
    required bool isBuy,
    required double amount,
    required double price,
  }) async {
    try {
      final creds = await ExchangeAccountStore.instance.getCredentials('okx');
      if (creds == null) {
        return ExchangeOrderResult(
            isSuccess: false, errorMessage: _noApiKeysText());
      }

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;
      final passphrase = creds['passphrase'] ?? '';

      final normSymbol = await _toOkxSymbol(symbol); // e.g. BTC-USDT
      final baseUrl = await _getBaseUrl();

      final bodyMap = {
        'instId': normSymbol,
        'tdMode': 'cash',
        'side': isBuy ? 'buy' : 'sell',
        'ordType': 'market',
        'sz': isBuy ? amount.toStringAsFixed(2) : amount.toString(),
      };

      final bodyStr = jsonEncode(bodyMap);

      final timestamp = getOkxIsoTimestamp();
      const method = 'POST';
      const requestPath = '/api/v5/trade/order';

      final prehash = '$timestamp$method$requestPath$bodyStr';
      final signature = _hmacSha256Base64(secret, prehash);

      final response = await http.post(
        Uri.parse('$baseUrl$requestPath'),
        headers: {
          'OK-ACCESS-KEY': apiKey,
          'OK-ACCESS-SIGN': signature,
          'OK-ACCESS-TIMESTAMP': timestamp,
          'OK-ACCESS-PASSPHRASE': passphrase,
          'Content-Type': 'application/json',
          'accept': 'application/json',
        },
        body: bodyStr,
      );

      final data = jsonDecode(response.body);
      if (response.statusCode == 200) {
        final code = data['code']?.toString();
        if (code == '0') {
          final orderList = data['data'] as List?;
          if (orderList != null && orderList.isNotEmpty) {
            final ordId = orderList[0]['ordId']?.toString();
            return ExchangeOrderResult(
              isSuccess: true,
              orderId: ordId,
              executedQty: isBuy ? amount / price : amount,
              executedPrice: price,
            );
          }
        }
        final msg = data['msg']?.toString() ?? 'Error code $code';
        return ExchangeOrderResult(
            isSuccess: false,
            errorMessage: LocalizationService.instance.t('mktOrderOkxError',
                {'error': msg, 'default': 'OKX error: {error}'}));
      } else {
        final err = data['msg']?.toString() ?? 'HTTP ${response.statusCode}';
        return ExchangeOrderResult(isSuccess: false, errorMessage: err);
      }
    } catch (e) {
      return ExchangeOrderResult(
          isSuccess: false, errorMessage: _execErrorText(e));
    }
  }

  @override
  Future<double> fetchAssetBalance(String asset) async {
    try {
      final creds = await ExchangeAccountStore.instance.getCredentials('okx');
      if (creds == null) return 0.0;

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;
      final passphrase = creds['passphrase'] ?? '';

      final baseUrl = await _getBaseUrl();
      final targetAsset = asset.toUpperCase();

      final requestPath = '/api/v5/account/balance?ccy=$targetAsset';
      final timestamp = getOkxIsoTimestamp();
      const method = 'GET';
      const body = '';

      final prehash = '$timestamp$method$requestPath$body';
      final signature = _hmacSha256Base64(secret, prehash);

      final response = await http.get(
        Uri.parse('$baseUrl$requestPath'),
        headers: {
          'OK-ACCESS-KEY': apiKey,
          'OK-ACCESS-SIGN': signature,
          'OK-ACCESS-TIMESTAMP': timestamp,
          'OK-ACCESS-PASSPHRASE': passphrase,
          'accept': 'application/json',
        },
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['code'] == '0') {
          final dataList = data['data'] as List?;
          if (dataList != null && dataList.isNotEmpty) {
            final details = dataList[0]['details'] as List?;
            if (details != null) {
              for (final detail in details) {
                if (detail['ccy'] == targetAsset) {
                  return double.tryParse(
                          detail['availBal']?.toString() ?? '') ??
                      0.0;
                }
              }
            }
          }
        }
      }
    } catch (_) {}
    return 0.0;
  }

  @override
  Future<Map<String, dynamic>?> getSymbolRules(String symbol) async {
    try {
      final normSymbol = await _toOkxSymbol(symbol);
      final baseUrl = await _getBaseUrl();

      final url =
          '$baseUrl/api/v5/public/instruments?instType=SPOT&instId=$normSymbol';
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) return null;

      final data = jsonDecode(response.body);
      if (data['code'] != '0') return null;

      final dataList = data['data'] as List?;
      if (dataList == null || dataList.isEmpty) return null;

      final info = dataList[0];
      final minSz = double.tryParse(info['minSz']?.toString() ?? '') ?? 0.0;
      final lotSz = double.tryParse(info['lotSz']?.toString() ?? '') ?? 0.0;

      return {
        'symbol': info['instId'],
        'baseAsset': info['baseCcy'],
        'quoteAsset': info['quoteCcy'],
        'minQty': minSz,
        'stepSize': lotSz,
        'minNotional': 1.0,
      };
    } catch (_) {
      return null;
    }
  }

  Future<String> _toOkxSymbol(String symbol) async {
    final clean = symbol.replaceAll('/', '').replaceAll('-', '').toUpperCase();
    String base = clean;
    if (clean.endsWith('USDT')) {
      base = clean.substring(0, clean.length - 4);
    } else if (clean.endsWith('USDC')) {
      base = clean.substring(0, clean.length - 4);
    }

    final region =
        await ExchangeAccountStore.instance.getOkxRegion() ?? 'global';
    final bestPair =
        await OkxExchangeService.instance.findBestPair(base, region);
    if (bestPair == null) {
      throw Exception(
          LocalizationService.instance.t('mktOrderOkxPairNotAvailable', {
        'default': 'Exact OKX pair is not available for this account/region.',
      }));
    }
    return bestPair;
  }
}

class BinanceSpotExecutionAdapter implements ExchangeExecutionAdapter {
  static const _baseUrl = 'https://api.binance.com';

  Future<Map<String, String>> _getAuthHeaders(String apiKey) async {
    return {
      'X-MBX-APIKEY': apiKey,
      'Content-Type': 'application/json',
    };
  }

  String _hmacSha256(String secret, String input) {
    final keyBytes = utf8.encode(secret);
    final inputBytes = utf8.encode(input);
    final hmac = Hmac(sha256, keyBytes);
    return hmac.convert(inputBytes).toString();
  }

  @override
  Future<ExchangeOrderResult> executeMarketOrder({
    required String symbol,
    required bool isBuy,
    required double amount,
    required double price,
  }) async {
    try {
      final creds =
          await ExchangeAccountStore.instance.getCredentials('binance');
      if (creds == null) {
        return ExchangeOrderResult(
            isSuccess: false, errorMessage: _noApiKeysText());
      }

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;

      final timestamp = DateTime.now().millisecondsSinceEpoch;

      // Fetch symbol rules to get stepSize
      final normSymbol = _toBinanceSymbol(symbol);
      final rules = await getSymbolRules(normSymbol);
      final double stepSize = rules?['stepSize'] ?? 0.0;

      final Map<String, String> params = {
        'symbol': normSymbol,
        'side': isBuy ? 'BUY' : 'SELL',
        'type': 'MARKET',
        'recvWindow': '60000',
        'timestamp': timestamp.toString(),
      };

      if (isBuy) {
        // Binance MARKET BUY uses quoteOrderQty
        params['quoteOrderQty'] = amount.toStringAsFixed(2);
      } else {
        // Binance MARKET SELL uses quantity
        params['quantity'] = _formatQuantity(amount, stepSize);
      }

      // Generate query string and signature
      final queryString = Uri(queryParameters: params).query;
      final signature = _hmacSha256(secret, queryString);
      final url = '$_baseUrl/api/v3/order?$queryString&signature=$signature';

      final response = await http.post(
        Uri.parse(url),
        headers: await _getAuthHeaders(apiKey),
      );

      final data = jsonDecode(response.body);

      if (response.statusCode == 200) {
        final orderId = data['orderId']?.toString();
        final execQty =
            double.tryParse(data['executedQty']?.toString() ?? '') ?? 0.0;
        final cumQuote =
            double.tryParse(data['cummulativeQuoteQty']?.toString() ?? '') ??
                0.0;
        final execPrice = execQty > 0 ? cumQuote / execQty : price;

        return ExchangeOrderResult(
          isSuccess: true,
          orderId: orderId,
          executedQty: execQty,
          executedPrice: execPrice,
        );
      } else {
        final errorMsg =
            data['msg']?.toString() ?? 'API error: ${response.statusCode}';
        return ExchangeOrderResult(isSuccess: false, errorMessage: errorMsg);
      }
    } catch (e) {
      return ExchangeOrderResult(
          isSuccess: false, errorMessage: _networkErrorText(e));
    }
  }

  @override
  Future<double> fetchAssetBalance(String asset) async {
    try {
      final creds =
          await ExchangeAccountStore.instance.getCredentials('binance');
      if (creds == null) return 0.0;

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;

      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final queryString = 'recvWindow=60000&timestamp=$timestamp';
      final signature = _hmacSha256(secret, queryString);

      final url =
          '$_baseUrl/api/v3/account?recvWindow=60000&timestamp=$timestamp&signature=$signature';
      final response = await http.get(
        Uri.parse(url),
        headers: await _getAuthHeaders(apiKey),
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        final balances = data['balances'] as List?;
        if (balances != null) {
          final target = asset.toUpperCase();
          for (final bal in balances) {
            if (bal['asset'] == target) {
              return double.tryParse(bal['free'].toString()) ?? 0.0;
            }
          }
        }
      }
    } catch (_) {}
    return 0.0;
  }

  @override
  Future<Map<String, dynamic>?> getSymbolRules(String symbol) async {
    try {
      final normSymbol = _toBinanceSymbol(symbol);
      final url = '$_baseUrl/api/v3/exchangeInfo?symbol=$normSymbol';
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) return null;

      final data = jsonDecode(response.body);
      final symbols = data['symbols'] as List?;
      if (symbols == null || symbols.isEmpty) return null;

      final symbolInfo = symbols[0];

      double minQty = 0.0;
      double stepSize = 0.0;
      double minNotional = 5.0; // Default fallback for CEX Spot

      final filters = symbolInfo['filters'] as List?;
      if (filters != null) {
        for (final f in filters) {
          final type = f['filterType']?.toString().toUpperCase();
          if (type == 'LOT_SIZE') {
            minQty = double.tryParse(f['minQty']?.toString() ?? '') ?? 0.0;
            stepSize = double.tryParse(f['stepSize']?.toString() ?? '') ?? 0.0;
          } else if (type == 'MIN_NOTIONAL' || type == 'NOTIONAL') {
            minNotional =
                double.tryParse(f['minNotional']?.toString() ?? '') ?? 5.0;
          }
        }
      }

      return {
        'symbol': symbolInfo['symbol'],
        'baseAsset': symbolInfo['baseAsset'],
        'quoteAsset': symbolInfo['quoteAsset'],
        'minQty': minQty,
        'stepSize': stepSize,
        'minNotional': minNotional,
      };
    } catch (_) {
      return null;
    }
  }

  String _toBinanceSymbol(String symbol) {
    return symbol
        .replaceAll('/', '')
        .replaceAll('-', '')
        .replaceAll('_', '')
        .toUpperCase();
  }

  String _formatQuantity(double value, double stepSize) {
    if (stepSize <= 0) return value.toString();
    final double factor = 1 / stepSize;
    final rounded = (value * factor).floorToDouble() / factor;

    final stepStr = stepSize.toString();
    int decimals = 0;
    if (stepStr.contains('.')) {
      decimals = stepStr.split('.')[1].length;
    }
    return rounded.toStringAsFixed(decimals);
  }
}

class GateioSpotExecutionAdapter implements ExchangeExecutionAdapter {
  static const _baseUrl = 'https://api.gateio.ws';

  String _sha512Hex(String input) {
    return sha512.convert(utf8.encode(input)).toString();
  }

  String _hmacSha512(String secret, String input) {
    final keyBytes = utf8.encode(secret);
    final inputBytes = utf8.encode(input);
    final hmac = Hmac(sha512, keyBytes);
    return hmac.convert(inputBytes).toString();
  }

  Map<String, String> _getGateioHeaders({
    required String apiKey,
    required String secret,
    required String method,
    required String requestPath,
    required String queryString,
    required String body,
    required String timestamp,
  }) {
    final bodyHash = _sha512Hex(body);
    final signatureString =
        '$method\n$requestPath\n$queryString\n$bodyHash\n$timestamp';
    final sign = _hmacSha512(secret, signatureString);

    return {
      'KEY': apiKey,
      'SIGN': sign,
      'Timestamp': timestamp,
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
  }

  @override
  Future<ExchangeOrderResult> executeMarketOrder({
    required String symbol,
    required bool isBuy,
    required double amount,
    required double price,
  }) async {
    try {
      final creds =
          await ExchangeAccountStore.instance.getCredentials('gateio');
      if (creds == null) {
        return ExchangeOrderResult(
            isSuccess: false, errorMessage: _noApiKeysText());
      }

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;

      final normSymbol = _toGateioSymbol(symbol);
      final rules = await getSymbolRules(normSymbol);
      final double stepSize = rules?['stepSize'] ?? 0.0;

      final timestamp =
          (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      const method = 'POST';
      const requestPath = '/api/v4/spot/orders';
      const queryString = '';

      final Map<String, dynamic> bodyMap = {
        'currency_pair': normSymbol,
        'type': 'market',
        'side': isBuy ? 'buy' : 'sell',
        'time_in_force': 'ioc',
      };

      if (isBuy) {
        // Gate.io BUY amount is quote amount directly
        bodyMap['amount'] = amount.toStringAsFixed(2);
      } else {
        // Gate.io SELL amount is base quantity
        bodyMap['amount'] = _formatQuantity(amount, stepSize);
      }

      final bodyStr = jsonEncode(bodyMap);
      final headers = _getGateioHeaders(
        apiKey: apiKey,
        secret: secret,
        method: method,
        requestPath: requestPath,
        queryString: queryString,
        body: bodyStr,
        timestamp: timestamp,
      );

      final response = await http.post(
        Uri.parse('$_baseUrl$requestPath'),
        headers: headers,
        body: bodyStr,
      );

      final data = jsonDecode(response.body);

      if (response.statusCode == 200 || response.statusCode == 201) {
        final orderId = data['id']?.toString();
        final execQty =
            double.tryParse(data['filled_total']?.toString() ?? '') ?? 0.0;
        final execPrice =
            double.tryParse(data['avg_deal_price']?.toString() ?? '') ?? price;

        return ExchangeOrderResult(
          isSuccess: true,
          orderId: orderId,
          executedQty: execQty,
          executedPrice: execPrice,
        );
      } else {
        final errorMsg =
            data['message']?.toString() ?? 'API error: ${response.statusCode}';
        return ExchangeOrderResult(isSuccess: false, errorMessage: errorMsg);
      }
    } catch (e) {
      return ExchangeOrderResult(
          isSuccess: false, errorMessage: _networkErrorText(e));
    }
  }

  @override
  Future<double> fetchAssetBalance(String asset) async {
    try {
      final creds =
          await ExchangeAccountStore.instance.getCredentials('gateio');
      if (creds == null) return 0.0;

      final apiKey = creds['apiKey']!;
      final secret = creds['apiSecret']!;

      final timestamp =
          (DateTime.now().millisecondsSinceEpoch ~/ 1000).toString();
      const method = 'GET';
      const requestPath = '/api/v4/spot/accounts';
      const queryString = '';
      const body = '';

      final headers = _getGateioHeaders(
        apiKey: apiKey,
        secret: secret,
        method: method,
        requestPath: requestPath,
        queryString: queryString,
        body: body,
        timestamp: timestamp,
      );

      final response = await http.get(
        Uri.parse('$_baseUrl$requestPath'),
        headers: headers,
      );

      if (response.statusCode == 200) {
        final List data = jsonDecode(response.body);
        final target = asset.toUpperCase();
        for (final item in data) {
          if (item['currency']?.toString().toUpperCase() == target) {
            return double.tryParse(item['available']?.toString() ?? '') ?? 0.0;
          }
        }
      }
    } catch (_) {}
    return 0.0;
  }

  @override
  Future<Map<String, dynamic>?> getSymbolRules(String symbol) async {
    try {
      final normSymbol = _toGateioSymbol(symbol);
      final url = '$_baseUrl/api/v4/spot/currency_pairs/$normSymbol';
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) return null;

      final data = jsonDecode(response.body);
      final int precision =
          int.tryParse(data['amount_precision']?.toString() ?? '') ?? 4;
      final double stepSize = 1 / pow(10, precision);
      final double minQuoteAmount =
          double.tryParse(data['min_quote_amount']?.toString() ?? '') ?? 1.0;

      return {
        'symbol': data['id'],
        'baseAsset': data['base'],
        'quoteAsset': data['quote'],
        'minQty': 0.0,
        'stepSize': stepSize,
        'minNotional': minQuoteAmount,
      };
    } catch (_) {
      return null;
    }
  }

  String _toGateioSymbol(String symbol) {
    final clean = symbol
        .replaceAll('/', '')
        .replaceAll('-', '')
        .replaceAll('_', '')
        .toUpperCase();
    for (final quote in ['USDT', 'USDC', 'BTC', 'ETH', 'EUR']) {
      if (clean.endsWith(quote)) {
        final base = clean.substring(0, clean.length - quote.length);
        return '${base}_$quote';
      }
    }
    if (symbol.contains('_')) return symbol.toUpperCase();
    if (clean.length > 4) {
      final base = clean.substring(0, clean.length - 4);
      final quote = clean.substring(clean.length - 4);
      return '${base}_$quote';
    }
    return '${clean}_USDT';
  }

  String _formatQuantity(double value, double stepSize) {
    if (stepSize <= 0) return value.toString();
    final double factor = 1 / stepSize;
    final rounded = (value * factor).floorToDouble() / factor;

    final stepStr = stepSize.toString();
    int decimals = 0;
    if (stepStr.contains('.')) {
      decimals = stepStr.split('.')[1].length;
    }
    return rounded.toStringAsFixed(decimals);
  }
}
