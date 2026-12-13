import 'package:ibiti_guardian/models/tx_status.dart';
import 'package:ibiti_guardian/services/assistant/language_detector.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

/// Generates clean, human-readable TTS phrases for every execution event.
///
/// **Contract:**
/// - These phrases are the ONLY source of speech content.
/// - They are NEVER derived from display messages or technical strings.
/// - No markdown, no hex addresses, no "route", "tx", "calldata" jargon.
/// - Language is fixed per call — never mixed.
///
/// Usage:
/// ```dart
/// final voice = VoiceScriptMapper.forLang(lang);
/// response.speechText = voice.swapSent();
/// ```
class VoiceScriptMapper {
  /// The user's language code ('ru', 'en', ...): every phrase is in the
  /// reply language for it (see [LocalizationService.tIn]).
  final String _lang;

  const VoiceScriptMapper._(this._lang);

  /// Pick a variant from a pool based on current time (cheap pseudo-random).
  /// Each variant: its text key and the English text.
  String _pick(List<(String, String)> pool) {
    final v = pool[DateTime.now().millisecond % pool.length];
    return _say(v.$1, v.$2);
  }

  String _say(String key, String english,
          [Map<String, Object> args = const {}]) =>
      LocalizationService.instance
          .tIn(_lang, key, {...args, 'default': english});

  /// Select mapper for the detected user language code (null → English).
  factory VoiceScriptMapper.forLang(String? languageCode) =>
      VoiceScriptMapper._(languageCode ?? 'en');

  // ── Send ──────────────────────────────────────────────────────────────────

  String sendSent() => _pick(const [
        ('spkSendSent1', 'Transfer sent. Awaiting confirmation.'),
        ('spkSendSent2', 'Sent. Network is processing.'),
        ('spkSendSent3', 'Transfer on its way.'),
      ]);

  String sendConfirmed() => _pick(const [
        ('spkSendConfirmed1', 'Transfer confirmed.'),
        ('spkSendConfirmed2', 'Done, transfer complete.'),
        ('spkSendConfirmed3', 'Transfer delivered.'),
      ]);

  String sendFailed() => _pick(const [
        ('spkSendFailed1', 'Transfer failed.'),
        ('spkSendFailed2', 'Unfortunately, the transfer didn\'t go through.'),
        ('spkSendFailed3', 'Transfer could not be completed.'),
      ]);

  // ── Approve ───────────────────────────────────────────────────────────────

  String approveSent() => _say('spkApproveSent', 'Approval sent.');

  String revokeSent() => _say('spkRevokeSent', 'Approval revoked.');

  // ── Swap ──────────────────────────────────────────────────────────────────

  String swapSent() => _pick(const [
        ('spkSwapSent1', 'Swap initiated. Awaiting confirmation.'),
        ('spkSwapSent2', 'Swap sent, network processing.'),
        ('spkSwapSent3', 'Swap in progress.'),
      ]);

  String swapConfirmed({String? receivedAmount, String? tokenSymbol}) {
    if (receivedAmount != null && tokenSymbol != null) {
      return _say('spkSwapConfirmedReceived',
          'Swap complete. You received {amount} {symbol}.', {
        'amount': receivedAmount,
        'symbol': tokenSymbol,
      });
    }
    return _say('spkSwapConfirmed', 'Swap complete.');
  }

  String swapFailed() => _pick(const [
        ('spkSwapFailed1', 'Swap failed.'),
        ('spkSwapFailed2', 'Unfortunately, the swap didn\'t complete.'),
        ('spkSwapFailed3', 'Swap could not be executed.'),
      ]);

  String swapNoRoute() =>
      _say('spkSwapNoRoute', 'No route found. Try a different amount.');

  // ── Policy blocks ─────────────────────────────────────────────────────────

  String policyBlocked() => _say('spkPolicyBlocked', 'Operation blocked.');

  String policyLimitExceeded() =>
      _say('spkPolicyLimitExceeded', 'Operation blocked. Limit exceeded.');

  String policySlippageTooHigh() => _say(
      'spkPolicySlippageTooHigh', 'Operation blocked. Slippage too high.');

  String policyAddressBlocked() => _say(
      'spkPolicyAddressBlocked', 'Operation blocked. Address is restricted.');

  // ── Tx lifecycle (for TxStatusPoller callbacks) ───────────────────────────

  String txSubmitted() => _pick(const [
        ('spkTxSubmitted1', 'Transaction sent.'),
        ('spkTxSubmitted2', 'Submitted to network.'),
        ('spkTxSubmitted3', 'Transaction dispatched.'),
      ]);

  String txConfirmed({String? assetLabel}) {
    return assetLabel != null
        ? _say('spkTxConfirmedReceived', 'Done. You received {asset}.',
            {'asset': assetLabel})
        : _say('spkTxConfirmed', 'Transaction confirmed.');
  }

  String txFailed() => _say('spkTxFailed', 'Transaction failed.');

  String txTimeout() =>
      _say('spkTxTimeout', 'Confirmation timeout. Check the explorer.');

  // ── Informational ─────────────────────────────────────────────────────────

  String balanceFetched(String totalUsd) => _say(
      'spkBalanceFetched', 'Your portfolio: {usd} dollars.', {'usd': totalUsd});

  String noBalance() => _say('spkNoBalance', 'No assets found.');

  String scanClean() =>
      _say('spkScanClean', 'No threats found. Assets are protected.');

  String scanThreats(int count) =>
      _say('spkScanThreats', 'Threats found: {count}.', {'count': count});

  String rejected() => _say('spkOperationCancelled', 'Operation cancelled.');

  // ── TxRegistry integration ────────────────────────────────────────────────

  /// Generate a voice phrase directly from a [TxStatusEvent].
  ///
  /// This is the canonical bridge between [TxRegistry] and the TTS engine.
  /// Call this instead of [txConfirmed]/[txFailed] to automatically include
  /// operation context (e.g. "Swap USDT → ETH completed.").
  String fromTxEvent(TxStatusEvent event, {String? assetLabel}) {
    final op = event.operationLabel;
    switch (event.status) {
      case TxStatus.submitted:
        return op != null
            ? _say('spkTxOpWaiting', '{operation}. Waiting for confirmation.',
                {'operation': op})
            : txSubmitted();
      case TxStatus.pending:
        return _say('spkTxWaiting', 'Waiting for confirmation.');
      case TxStatus.confirmed:
        if (op != null && assetLabel != null) {
          return _say('spkTxOpCompletedReceived',
              '{operation} completed. You received {asset}.', {
            'operation': op,
            'asset': assetLabel,
          });
        }
        if (op != null) {
          return _say('spkTxOpCompleted', '{operation} completed.',
              {'operation': op});
        }
        return txConfirmed(assetLabel: assetLabel);
      case TxStatus.failed:
        if (op != null) {
          return _say(
              'spkTxOpFailed', '{operation} failed.', {'operation': op});
        }
        return txFailed();
      case TxStatus.timeout:
        return txTimeout();
    }
  }
}

/// Detects language from raw input. Delegates to [LanguageDetector.detect].
/// Kept as a top-level function for backward compatibility with callers.
String detectLangFromText(String? rawInput) {
  if (rawInput == null || rawInput.isEmpty) return 'en';
  return LanguageDetector.detect(rawInput);
}

// ── TxStatusEvent import helper ──────────────────────────────────────────────
// (TxStatusEvent is in models/tx_status.dart — import it in callers)
