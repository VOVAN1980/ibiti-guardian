import 'package:ibiti_guardian/models/app_intent.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

/// Converts an [AppIntent] into a natural-language prompt
/// that [GuardianAssistantService] can parse directly.
///
/// Rules:
/// - If all fields available → full structured sentence
/// - If partial → partial sentence, AI fills the gaps
/// - The sentence is always Russian or English ([LocalizationService.tExact]):
///   it is sent to the assistant, whose local parser reads only those two
class IntentPromptMapper {
  IntentPromptMapper._();

  /// Maps [intent] to a human-readable sentence in [lang] ('en' | 'ru').
  static String toPrompt(AppIntent intent, {String lang = 'en'}) {
    String say(String key, String english,
            [Map<String, Object> args = const {}]) =>
        LocalizationService.instance
            .tExact(lang, key, {...args, 'default': english});

    switch (intent.type) {
      // ── SWAP ────────────────────────────────────────────────────────────────
      case AppIntentType.swap:
        final src = intent.sourceToken;
        final dst = intent.targetToken;
        final amt = intent.amountText;

        if (src != null && dst != null && amt != null) {
          return say('spkPromptSwapFull', 'Swap {amount} {source} to {target}',
              {'amount': amt, 'source': src, 'target': dst});
        }
        if (src != null && dst != null) {
          return say('spkPromptSwapPair', 'Swap {source} to {target}',
              {'source': src, 'target': dst});
        }
        if (src != null && amt != null) {
          return say('spkPromptSwapAmount',
              'Swap {amount} {source} to another token',
              {'amount': amt, 'source': src});
        }
        if (src != null) {
          return say(
              'spkPromptSwapSource', 'I want to swap {source}', {'source': src});
        }
        return say('spkPromptSwap', 'I want to swap tokens');

      // ── SEND ────────────────────────────────────────────────────────────────
      case AppIntentType.send:
        final src = intent.sourceToken;
        final to = intent.toAddress;
        final amt = intent.amountText;

        if (src != null && amt != null && to != null) {
          return say('spkPromptSendFull', 'Send {amount} {source} to {to}',
              {'amount': amt, 'source': src, 'to': to});
        }
        if (src != null && amt != null) {
          return say('spkPromptSendAmount', 'I want to send {amount} {source}',
              {'amount': amt, 'source': src});
        }
        if (src != null) {
          return say(
              'spkPromptSendSource', 'I want to send {source}', {'source': src});
        }
        return say('spkPromptSend', 'I want to send tokens');

      // ── RECEIVE ─────────────────────────────────────────────────────────────
      case AppIntentType.receive:
        return say('spkPromptReceive', 'Show my receive address');

      // ── SCAN ────────────────────────────────────────────────────────────────
      case AppIntentType.scan:
        return say('spkPromptScan', 'Scan my wallet for risks');

      // ── SHOW BALANCE ────────────────────────────────────────────────────────
      case AppIntentType.showBalance:
        return say('spkPromptBalance', 'Show my balance');

      // ── SHOW ADDRESS ────────────────────────────────────────────────────────
      case AppIntentType.showAddress:
        return say('spkPromptAddress', 'What is my wallet address');

      // ── REVOKE ──────────────────────────────────────────────────────────────
      case AppIntentType.revoke:
        return say('spkPromptRevoke', 'Revoke unnecessary token approvals');

      // ── UNKNOWN / BUY ────────────────────────────────────────────────────────
      case AppIntentType.buy:
        final dst = intent.targetToken;
        final amt = intent.amountText;
        final network = intent.network;
        if (dst != null && amt != null && network != null) {
          return say(
              'spkPromptBuyFull',
              'I want to buy {amount} {token} on {network}. Build an entry plan with risk and next steps.',
              {'amount': amt, 'token': dst, 'network': network});
        }
        if (dst != null && network != null) {
          return say(
              'spkPromptBuyNetwork',
              'I want to buy {token} on {network}. Build a careful market plan.',
              {'token': dst, 'network': network});
        }
        if (dst != null) {
          return say(
              'spkPromptBuyToken',
              'I want to buy {token}. Build an entry plan with risk and next steps.',
              {'token': dst});
        }
        return say('spkPromptBuy',
            'I want to buy a coin. Build a careful market plan.');
      case AppIntentType.sell:
        final dst = intent.targetToken;
        final amt = intent.amountText;
        final network = intent.network;
        if (dst != null && amt != null && network != null) {
          return say(
              'spkPromptSellFull',
              'I want to sell {amount} {token} on {network}. Build an exit plan with risk and next steps.',
              {'amount': amt, 'token': dst, 'network': network});
        }
        if (dst != null && network != null) {
          return say(
              'spkPromptSellNetwork',
              'I want to sell {token} on {network}. Build a careful exit plan.',
              {'token': dst, 'network': network});
        }
        if (dst != null) {
          return say(
              'spkPromptSellToken',
              'I want to sell {token}. Build an exit plan with risk and next steps.',
              {'token': dst});
        }
        return say(
            'spkPromptSell', 'I want to sell a coin. Build a careful exit plan.');
      case AppIntentType.analyzeMarket:
        final dst = intent.targetToken;
        final network = intent.network;
        if (dst != null && network != null) {
          return say(
              'spkPromptAnalyzeNetwork',
              'Analyze the market for {token} on {network}, compare routes, liquidity, risk, and the best entry and exit conditions.',
              {'token': dst, 'network': network});
        }
        if (dst != null) {
          return say(
              'spkPromptAnalyzeToken',
              'Analyze the market for {token}, compare routes, liquidity, risk, and the best entry and exit conditions.',
              {'token': dst});
        }
        return say('spkPromptAnalyze',
            'Analyze the market, compare routes, liquidity, risk, and the best entry and exit conditions.');
      case AppIntentType.unknown:
        return '';
    }
  }
}
