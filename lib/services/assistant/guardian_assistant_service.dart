import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart'
    show ScaffoldMessenger, SnackBar, SnackBarBehavior, Text;
import 'package:ibiti_guardian/models/assistant_response.dart';
import 'package:ibiti_guardian/services/assistant/screen_context_service.dart';
import 'package:ibiti_guardian/models/trading_plan.dart';
import 'package:ibiti_guardian/models/intent_data.dart';
import 'package:ibiti_guardian/services/intents/intent_parser.dart';
import 'package:ibiti_guardian/services/intents/intent_router.dart';
import 'package:ibiti_guardian/services/execution/guardian_execution_controller.dart';
import 'package:ibiti_guardian/services/assistant/openai_chat_service.dart';
import 'package:ibiti_guardian/services/assistant/assistant_session_context.dart';
import 'package:ibiti_guardian/services/assistant/language_detector.dart';
import 'package:ibiti_guardian/models/assistant_directive.dart';
import 'package:ibiti_guardian/services/assistant/ui_command_bus.dart';
import 'package:ibiti_guardian/services/assistant/llm_intent_guard.dart';
import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/services/assistant/voice_greeting_service.dart';
import 'package:ibiti_guardian/services/adapters/vault_portfolio_listener.dart';
import 'package:ibiti_guardian/services/market/market_data_service.dart';
import 'package:ibiti_guardian/services/market/market_scout_service.dart';
import 'package:ibiti_guardian/services/market/trading_plan_builder.dart';
import 'package:ibiti_guardian/services/market/wallet_exposure_service.dart';
import 'package:ibiti_guardian/services/market/automation_engine.dart';
import 'package:ibiti_guardian/services/market/watchlist_service.dart';
import 'package:ibiti_guardian/models/automation_trigger.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/assistant/ui_command_resolver.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_registry.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_interface.dart';
import 'package:ibiti_guardian/services/settings/settings_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';
import 'package:ibiti_guardian/services/assistant/answer_words.dart';
import 'package:ibiti_guardian/services/assistant/contact_matcher.dart';
import 'package:ibiti_guardian/services/assistant/command_understanding.dart';
import 'package:ibiti_guardian/services/policy/ai_trade_ledger.dart';
import 'package:ibiti_guardian/services/assistant/holdings.dart';
import 'package:ibiti_guardian/services/assistant/holdings_source.dart';
import 'package:ibiti_guardian/services/assistant/user_memory_service.dart';
import 'package:ibiti_guardian/models/user_memory.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/models/transaction_request.dart';
import 'package:ibiti_guardian/utils/token_symbol_normalizer.dart';
import 'package:ibiti_guardian/services/assistant/swap_voice_orchestrator.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/market/market_live_engine.dart';
import 'package:ibiti_guardian/services/market/market_memory_service.dart';
import 'package:ibiti_guardian/services/market/market_intent_normalizer.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_order_service.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_account_store.dart';
import 'package:ibiti_guardian/services/exchanges/okx_exchange_service.dart';
import 'package:ibiti_guardian/services/market/market_multi_action_parser.dart';
import 'package:ibiti_guardian/services/wallet/market_price_alert_service.dart';
import 'package:ibiti_guardian/services/policy/delegation_controller.dart';
import 'package:ibiti_guardian/services/policy/policy_profile_store.dart';
import 'package:ibiti_guardian/services/policy/trusted_address_directory.dart';
import 'package:ibiti_guardian/services/policy/tx_usd_valuer.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/models/policy_profile.dart';
import 'package:ibiti_guardian/services/assistant/market_voice_brain.dart';
import 'package:ibiti_guardian/services/voice/ai_voice.dart';
import 'package:ibiti_guardian/services/execution/ai_onchain_executor.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/market/automation_intent_builder.dart';
import 'package:ibiti_guardian/services/market/token_registry_service.dart';
import 'package:ibiti_guardian/services/security/ai_action_gate.dart';
import 'package:ibiti_guardian/services/swap/zerox_swap_provider.dart';
import 'package:ibiti_guardian/utils/address_key.dart';
import 'package:ibiti_guardian/utils/insufficient_funds.dart';
import 'package:ibiti_guardian/utils/guardian_logger.dart';

enum AssistantInputSource { voice, marketChat, generalChat, automated }

enum AssistantToneMode { companion, analyst, operator }

/// A reply text in the language the user spoke or typed ([lang]), see
/// [LocalizationService.tIn]; [en] is the English fallback.
String _tr(String lang, String key, String en, [Map<String, Object?>? args]) =>
    LocalizationService.instance.tIn(lang, key, {...?args, 'default': en});

/// Picks the text key for the voice chosen in Settings: the assistant speaks
/// of itself in the voice's grammatical gender («я открыл» / «я открыла»),
/// so such texts have a male key [m] and a female key [f].
String _vk(String m, String f) => AiVoice.isFemale ? f : m;

/// The single entry point for UI → Assistant interaction.
///
/// Re-architected for Phase 9: Fully decoupled Voice-OS architecture.
///
class GuardianAssistantService {
  GuardianAssistantService._();
  static final instance = GuardianAssistantService._();

  final _controller = GuardianExecutionController.instance;
  final _openai = OpenAIChatService.instance;

  static const _log = GuardianLogger('Assistant');

  /// Resets all session-scoped state.
  ///
  /// Call this on logout or account switch to prevent stale chat history,
  /// cached context, or cross-session data leaks.
  void reset() {
    _openai.clearHistory();
  }

  bool _isModeStatusQuestion(String input) {
    final lower = input.toLowerCase();
    return lower.contains('какой режим') ||
        lower.contains('текущий режим') ||
        lower.contains('what mode') ||
        lower.contains('current mode') ||
        (lower.contains('что ты можешь') && lower.contains('режим'));
  }

  @visibleForTesting
  bool isLimitsStatusQuestionForTest(String input) =>
      _isLimitsStatusQuestion(input);

  bool _isLimitsStatusQuestion(String input) {
    final lower = input.toLowerCase();
    // "Отзови все разрешения" revokes token approvals; it is not a question
    // about what the AI is allowed to do.
    if (lower.contains('отзов') ||
        lower.contains('отозв') ||
        lower.contains('revoke') ||
        lower.contains('паник') ||
        lower.contains('panic')) {
      return false;
    }
    if (lower.contains('отправ') ||
        lower.contains('переведи') ||
        lower.contains('купи') ||
        lower.contains('продай') ||
        lower.contains('обменяй') ||
        lower.contains('свап') ||
        lower.contains('send') ||
        lower.contains('buy') ||
        lower.contains('sell') ||
        lower.contains('swap')) {
      return false;
    }
    // A bare "разрешение" is a token approval ("Что такое разрешение?"), not
    // a question about the AI's limits: only "лимит" or a question about
    // what the AI itself may do gets the limits answer.
    return lower.contains('лимит') ||
        lower.contains('limits') ||
        lower.contains('what are your limits') ||
        lower.contains('allowed actions') ||
        _aiAllowedQuestion.hasMatch(lower);
  }

  // "что тебе можно / разрешено", "какие действия тебе разрешены",
  // "разрешённые действия", "какие сети разрешены" (the AI mandate),
  // "what are you allowed to do".
  static final _aiAllowedQuestion = RegExp(
    'что\\s+(тебе|ии)\\s+(можно|разреш|позвол)|'
    '(^|[^а-яё])(тебе|ии)\\s+(разреш|позвол)|'
    '(^|[^а-яё])(разреш[её]н\\S*|позволен\\S*)\\s+(ли\\s+)?(тебе|ии)([^а-яё]|\$)|'
    'разреш[её]нн\\S*\\s+(действи|актив|монет|токен|сет|площадк|бирж)|'
    '(^|[^а-яё])(действи|актив|монет|токен|сет[иья]|площадк|бирж)\\S*\\s+'
    '(тебе\\s+|ии\\s+)?разреш[её]н([ыао]|\\s|\$|[,.?!])|'
    r'(^|[^a-z])ai\s+(is\s+)?allowed|what\s+(are\s+)?you\s+allowed|'
    r'your\s+permissions',
  );

  // Words about changing the list ("добавь", "удали", "сделай доверенным").
  // They only add the note that the owner changes it, with the PIN — the
  // list itself is always shown, so a question never gets a bare refusal.
  static final _trustChangeWords = RegExp(
    '(^|[^а-яёіїєґ])(добав|внес|внест|занес|занест|убер|убра|удал|исключ|'
    'очист|измен|постав|сделай|сделать|запрет|доверь|доверить|разреши|'
    'додай|додати|видали|видалити|прибер|прибрати)|'
    r'(^|[^a-z])(add|remove|delete|clear|put|make|allow)([^a-z]|$)|'
    r'whitelist\s+(0x|this|that|it\b|him\b|her\b)|trust\s+(0x|this|that)',
  );

  /// Trusted addresses (the AI whitelist): answers what is on it, opens the
  /// screen when asked to, and never changes it. Only the owner adds or
  /// removes entries, with the PIN.
  AssistantResponse? _trustedAddressesFastPath(
    String input,
    String lang, {
    required bool conversationOnly,
  }) {
    final lower = input.toLowerCase();
    if (!UICommandResolver.mentionsTrustedList(
      lower,
      contactLabels: AddressBookService.instance.entries.map((e) => e.label),
    )) {
      return null;
    }
    // A limits question keeps the full limits answer.
    if (lower.contains('лимит') || lower.contains('limit')) return null;
    // "хочу отправить 20 USDT на доверенный адрес MEXC" is a transfer.
    if (IntentParser.parse(input).isExecutionIntent) return null;
    final items = TrustedAddressDirectory.current();
    final names = items.map((i) => i.displayName).join(', ');
    final spokenNames = items
        .map((i) =>
            i.label ?? _tr(lang, 'asstUnnamedAddress', 'unnamed address'))
        .join(', ');
    String text;
    String speech;
    if (items.isEmpty) {
      text = _tr(
          lang,
          _vk('asstTrustedNone', 'asstTrustedNoneF'),
          'No trusted addresses yet. These are the addresses I may send to '
          'myself; your own transfers are not limited. To add one: '
          'Address book → ⋯ → Trust for AI.');
      speech = text;
    } else {
      text = _tr(
          lang,
          _vk('asstTrustedList', 'asstTrustedListF'),
          'Trusted addresses ({count}): {names}. I may send only to these; '
          'your own transfers are not limited.',
          {'count': items.length, 'names': names});
      speech = _tr(
          lang,
          'asstTrustedListSpeech',
          'Trusted addresses: {count}. {names}.',
          {'count': items.length, 'names': spokenNames});
    }

    if (_trustChangeWords.hasMatch(lower)) {
      final note = _tr(
          lang,
          _vk('asstTrustedChangeNote', 'asstTrustedChangeNoteF'),
          'Only you add or remove trusted addresses, with your PIN: Address '
          'book → ⋯ → Trust for AI, or Command Center → Trusted '
          "addresses. I don't change this list myself.");
      text = '$note $text';
      speech = '$note $speech';
    }

    var commands = const <UICommand>[];
    if (!conversationOnly && UICommandResolver.asksToOpenWindow(lower)) {
      commands = UICommandResolver.resolveAndDispatch(
        intent: null,
        commands: const [
          UICommand(type: UICommandType.openModal, target: 'trusted_addresses'),
        ],
      );
    }
    if (commands.isNotEmpty) {
      final opening =
          _tr(lang, 'asstOpeningTrusted', 'Opening trusted addresses.');
      return AssistantResponse.info('$opening $text',
          speechText: '$opening $speech', commands: commands);
    }
    return AssistantResponse.info(text, speechText: speech);
  }

  /// What the AI does in the current mode, with the state of «Подтверждать
  /// действия ИИ ПИН-кодом» in «Автономный» (checked in code: exchange
  /// orders and on-chain operations go through AiActionGate — card + PIN,
  /// or with the setting OFF only within the daily limit, «AI Мандат», EPK
  /// and to trusted addresses; a new address gets the card; an on-chain
  /// operation without a known USD value is never run by the AI — the
  /// controller's aiPreflight refuses it and the user confirms it in the
  /// wallet window; selling a balance share keeps the window).
  AssistantResponse _modeContractResponse(String languageCode) {
    final settings = AiControlService.instance.settings;
    final pinOn = settings.aiPinConfirm;
    switch (settings.mode) {
      case AiMode.manual:
        return AssistantResponse.info(_tr(
          languageCode,
          _vk('asstModeAdvisorInfo', 'asstModeAdvisorInfoF'),
          'The "Advisor" mode is active. I only advise and explain: '
          'balances, assets, market, history, limits and risks. I open, '
          'prepare and carry out nothing myself: no transfers or swaps, no '
          'exchange orders, no alerts, stop-losses or watchlist changes. '
          'Your own actions work as usual. Choose "Manual" for me to '
          'prepare operations or "Autonomous" for me to carry them out (in '
          'AI Center, with your PIN).',
        ));
      case AiMode.guarded:
        return AssistantResponse.info(_tr(
          languageCode,
          'asstModeManualInfo',
          'The "Manual" mode is active. I prepare operations: I open and '
              'fill the send, swap and exchange order windows and build previews '
              'and routes. You confirm them with the button and your PIN; '
              'nothing runs without you.',
        ));
      case AiMode.fullAutonomy:
        final common = _tr(
            languageCode,
            _vk('asstModeAutoCommon', 'asstModeAutoCommonF'),
            'Selling all or a share of a coin balance still '
            'opens a window for you to confirm. An operation with an unknown '
            'price I do not carry out myself: you confirm it in the wallet '
            'window. The daily limit, the "AI '
            'Mandate", policy and EPK always apply and I cannot exceed them: '
            'to allow more, raise the threshold in Policy (PIN needed). I '
            'never trade on my own without your request.');
        if (pinOn) {
          return AssistantResponse.info(_tr(
            languageCode,
            _vk('asstModeAutoPinOn', 'asstModeAutoPinOnF'),
            'The "Autonomous" mode is active, AI action PIN confirmation is '
            'ON. The operations you ask for by voice or in chat I fill in '
            'and carry out myself: exchange orders (MEXC, Binance, Gate.io, '
            'OKX), transfers, swaps and "Delegate to AI" trades. Before each '
            'one I show a card (what, how much, where, fee); you confirm it '
            'with the button or by saying "yes" and enter your PIN. '
            'Afterwards an "AI did" notification arrives. {common}',
            {'common': common},
          ));
        }
        return AssistantResponse.info(_tr(
          languageCode,
          _vk('asstModeAutoPinOff', 'asstModeAutoPinOffF'),
          'The "Autonomous" mode is active, AI action PIN confirmation is '
          'OFF. The operations you ask for by voice or in chat I carry out '
          'myself without a card or PIN, but only within the daily limit, '
          'the "AI Mandate" and EPK, and only to trusted addresses; an "AI '
          'did" notification follows each one. A transfer to a new address '
          'still gets a card and the PIN. {common}',
          {'common': common},
        ));
    }
  }

  AssistantResponse _limitsStatusResponse(String languageCode) {
    final s = AiControlService.instance.settings;
    final policy = PolicyProfileStore.instance.current;
    final lang = languageCode;
    String usd(double v) => '\$${v.toStringAsFixed(0)}';
    final actions = s.allowedActions
        .map((action) => _aiActionLabel(action, lang))
        .join(', ');
    final assets = _allowedListLabel(s.mandate.allowedAssets,
        _tr(lang, 'asstAllowedAnyAssets', 'any assets'));
    final networks = _allowedListLabel(s.mandate.allowedNetworks,
        _tr(lang, 'asstAllowedAnyNetworks', 'any networks'));
    final venues = _allowedListLabel(s.mandate.allowedVenues,
        _tr(lang, 'asstAllowedAnyVenues', 'any connected venues'));
    return AssistantResponse.info([
      _tr(lang, 'asstLimCurrentMode', 'Current AI mode: {mode}.',
          {'mode': _aiModeLabel(s.mode, lang)}),
      _tr(lang, 'asstLimSecurityProfile', 'Security profile: {profile}.',
          {'profile': _policyModeLabel(policy.mode, lang)}),
      _tr(lang, 'asstLimPerTransfer', 'Per-transfer limit: {amount}.',
          {'amount': usd(policy.sendLimitUsd)}),
      _tr(lang, 'asstLimPerSwap', 'Per-swap limit: {amount}.',
          {'amount': usd(policy.swapLimitUsd)}),
      _tr(lang, 'asstLimApprove', 'Token approval limit: {amount}.',
          {'amount': usd(policy.approveLimitUsd)}),
      _tr(lang, 'asstLimDailyTrading', 'Daily trading limit: {amount}.',
          {'amount': usd(s.dailyLimit)}),
      _tr(lang, 'asstLimMinBalance', 'Minimum trading balance: {amount}.',
          {'amount': usd(s.minTradeBalance)}),
      _tr(lang, 'asstLimMaxPosition', 'Maximum position size: {amount}.',
          {'amount': usd(s.mandate.maxPositionUsd)}),
      _tr(
          lang,
          'asstLimDailyLoss',
          'AI daily loss limit: {amount} (today: {loss}).',
          {
            'amount': usd(s.mandate.maxDailyLossUsd),
            'loss': usd(AiTradeLedger.instance.lossTodayUsd()),
          }),
      _tr(lang, 'asstLimMaxGas', 'Maximum network fee: {amount}.',
          {'amount': usd(s.mandate.maxGasUsd)}),
      _tr(lang, 'asstLimMaxSlippage', 'Maximum slippage: {bps} basis points.',
          {'bps': s.mandate.maxSlippageBps.toStringAsFixed(0)}),
      _tr(lang, 'asstLimAllowedActions', 'Allowed actions: {list}.',
          {'list': actions}),
      _tr(lang, 'asstLimAllowedAssets', 'Allowed assets: {list}.',
          {'list': assets}),
      _tr(lang, 'asstLimAllowedNetworks', 'Allowed networks: {list}.',
          {'list': networks}),
      _tr(lang, 'asstLimAllowedVenues', 'Allowed venues: {list}.',
          {'list': venues}),
      policy.allowUnknownContracts
          ? _tr(lang, 'asstLimUnknownAllowed', 'Unknown contracts: allowed.')
          : _tr(lang, 'asstLimUnknownBlocked', 'Unknown contracts: blocked.'),
      if (s.mode == AiMode.fullAutonomy)
        s.aiPinConfirm
            ? _tr(lang, 'asstLimPinOn', 'AI action PIN confirmation: ON.')
            : _tr(lang, 'asstLimPinOff', 'AI action PIN confirmation: OFF.'),
      _tr(
          lang,
          'asstLimCannotExceed',
          'I cannot exceed these limits; only you change them, in Policy, '
              'with your PIN.'),
    ].join(' '));
  }

  String _allowedListLabel(List<String> values, String all) {
    if (values.isEmpty) return all;
    return values.join(', ');
  }

  /// «Советник» / «Ручной» / «Автономный»; EN Advisor / Manual /
  /// Autonomous (the code names stay manual / guarded / fullAutonomy).
  static String _aiModeLabel(AiMode mode, String lang) {
    return switch (mode) {
      AiMode.manual => _tr(lang, 'asstModeLabelAdvisor', 'Advisor'),
      AiMode.guarded => _tr(lang, 'asstModeLabelManual', 'Manual'),
      AiMode.fullAutonomy => _tr(lang, 'asstModeLabelAutonomous', 'Autonomous'),
    };
  }

  String _policyModeLabel(PolicyMode mode, String lang) {
    return switch (mode) {
      PolicyMode.safe => _tr(lang, 'asstPolicyModeSafe', 'Safe'),
      PolicyMode.defi => _tr(lang, 'asstPolicyModeDefi', 'DeFi'),
      PolicyMode.advanced => _tr(lang, 'asstPolicyModeAdvanced', 'Advanced'),
    };
  }

  String _aiActionLabel(AiAction action, String lang) {
    return switch (action) {
      AiAction.revoke => _tr(lang, 'asstActionRevoke', 'revoke permissions'),
      AiAction.send => _tr(lang, 'asstActionSend', 'send transfers'),
      AiAction.swap => _tr(lang, 'asstActionSwap', 'swap assets'),
      AiAction.approve => _tr(lang, 'asstActionApprove', 'approve tokens'),
      AiAction.policyUpdate =>
        _tr(lang, 'asstActionPolicyUpdate', 'update policy'),
      AiAction.contactPayments =>
        _tr(lang, 'asstActionContactPayments', 'pay contacts'),
      AiAction.scheduledActions =>
        _tr(lang, 'asstActionScheduled', 'scheduled actions'),
      AiAction.openWindows =>
        _tr(lang, 'asstActionOpenWindows', 'open screens and windows'),
      AiAction.closeWindows =>
        _tr(lang, 'asstActionCloseWindows', 'close screens and windows'),
    };
  }

  // «Советник» (AiMode.manual): the AI only advises — zero UI navigation,
  // nothing prepared or run. The user acts themselves.
  AssistantResponse _manualExecutionBlockedResponse(String languageCode) {
    return AssistantResponse(
      message: _tr(
          languageCode,
          _vk('asstAdvisorBlocked', 'asstAdvisorBlockedF'),
          'The "Advisor" mode is active: I only advise. I can explain what '
          'this action needs, and you can do it yourself. Choose "Manual" '
          'for me to prepare operations or "Autonomous" for me to carry '
          'them out.'),
      speechText: _tr(languageCode, 'asstAdvisorBlockedSpeech',
          'Advisor mode: I only advise. Choose Manual or Autonomous for actions.'),
      type: ResponseType.info,
    );
  }

  /// «Советник»: the AI sets and changes no alerts, stop-losses,
  /// take-profits or watchlist entries — the user does that in the coin card.
  AssistantResponse _advisorMarketRefusal(String languageCode) {
    final msg = _tr(
        languageCode,
        'asstAdvisorMarketRefusal',
        'The "Advisor" mode is active: I only advise and do not set or '
            'change alerts, stop-losses, take-profits or the watchlist. Do it '
            'yourself in the coin card, or choose "Manual".');
    return AssistantResponse.info(msg, speechText: msg);
  }

  AssistantResponse _untrustedExecutionBlockedResponse(String languageCode) {
    return AssistantResponse(
      message: _tr(
          languageCode,
          _vk('asstUntrustedBlocked', 'asstUntrustedBlockedF'),
          'I read external data (a web page, search, history or market data) '
          'for this answer, so I will not create a send or swap from it. '
          'If you need the operation, ask for it in a separate message.'),
      speechText: _tr(languageCode, 'asstUntrustedBlockedSpeech',
          'I will not create an operation from this answer. Ask separately.'),
      type: ResponseType.info,
    );
  }

  AssistantResponse _unsupportedSwapTokenResponse(
      String languageCode, String symbol) {
    final chain = IBITIVaultService.instance.chainKey.toUpperCase();
    return AssistantResponse(
      message: _tr(
          languageCode,
          'asstSwapTokenUnknown',
          'I do not know the {symbol} token address on {chain}, so I will not '
              'prepare the swap. Pick the token in the swap window.',
          {'symbol': symbol, 'chain': chain}),
      speechText: _tr(
          languageCode,
          'asstSwapTokenUnknownSpeech',
          'I do not know the {symbol} token on this network.',
          {'symbol': symbol}),
      type: ResponseType.info,
    );
  }

  /// UI commands authored by the model: none after untrusted content, and a
  /// send-address prefill only when the address is one the user gave.
  List<UICommand> _guardLlmUiCommands(
    List<UICommand> commands, {
    required String userText,
    required bool untrustedContext,
    required Iterable<String> knownAddresses,
  }) {
    if (untrustedContext) return const <UICommand>[];
    return commands
        .where((c) {
          if (c.type != UICommandType.fillField || c.target != 'send_address') {
            return true;
          }
          return LlmIntentGuard.isVerifiedRecipient(
            c.payload?['value']?.toString(),
            userText: userText,
            knownAddresses: knownAddresses,
          );
        })
        .map(_withoutResultPayload)
        .toList();
  }

  /// Order results (isSuccess, orderId, executed qty/price) are set only by
  /// the app after a real order; from the model they would show a fake
  /// "order filled" screen.
  static const _resultPayloadKeys = {
    'isSuccess',
    'orderId',
    'executedQty',
    'executedPrice',
    // Only the user's own macros may mark a window as the user's.
    'byUserMacro',
  };

  @visibleForTesting
  List<UICommand> guardLlmUiCommandsForTest(
    List<UICommand> commands, {
    required String userText,
  }) =>
      _guardLlmUiCommands(
        commands,
        userText: userText,
        untrustedContext: false,
        knownAddresses: const [],
      );

  UICommand _withoutResultPayload(UICommand c) {
    final payload = c.payload;
    if (payload == null || !payload.keys.any(_resultPayloadKeys.contains)) {
      return c;
    }
    return UICommand(
      type: c.type,
      target: c.target,
      payload: Map<String, dynamic>.from(payload)
        ..removeWhere((k, _) => _resultPayloadKeys.contains(k)),
    );
  }

  /// Full descriptive message for UI/chat display.
  ///
  /// The window commands that go with it are dropped when the "Open windows
  /// & screens" permission is off (always off in Manual), so the message
  /// then says so instead of claiming the window was opened.
  String _surfaceOpenMessage(
    String languageCode, {
    required String surface,
    bool? mayOpen,
  }) {
    final canOpen = mayOpen ??
        AiControlService.instance.settings.allowedActions
            .contains(AiAction.openWindows);
    if (!canOpen) {
      return _tr(
          languageCode,
          _vk('asstSurfaceCannotOpen', 'asstSurfaceCannotOpenF'),
          'I cannot open the {surface} myself: "Open windows & screens" '
          'is off in AI Center (always off in the Advisor mode). '
          'Please open it yourself.',
          {'surface': surface});
    }
    return _tr(languageCode, _vk('asstSurfaceOpened', 'asstSurfaceOpenedF'),
        'Opened {surface}.', {'surface': surface});
  }

  /// Parser intents whose only effect is opening a screen; their controller
  /// answer is just "Opening …".
  static const _navigationOnlyIntents = {
    IntentType.receiveAsset,
    IntentType.showHistory,
    IntentType.openAddressBook,
    IntentType.openWalletSettings,
    IntentType.openMarket,
    IntentType.openSecurityCenter,
  };

  /// Answer for a "go to screen" request (market, history, address book...)
  /// when the AI may not open windows: nothing opens, and it says so.
  AssistantResponse _windowsBlockedResponse(String languageCode) {
    final msg = _tr(
        languageCode,
        _vk('asstWindowsBlocked', 'asstWindowsBlockedF'),
        'I cannot open windows right now: "Open windows & screens" is off '
        'in AI Center (always off in the Advisor mode). Please open the '
        'screen yourself.');
    return AssistantResponse.info(msg, speechText: msg);
  }

  List<UICommand> _commandsAllowedForMode(
    IntentData? intent,
    List<UICommand> commands,
  ) {
    if (intent == null || !intent.isExecutionIntent) return commands;
    if (AiControlService.instance.settings.mode == AiMode.manual) {
      return const [];
    }
    return commands;
  }

  /// Filters navigate/openModal/dismiss commands based on openWindows/closeWindows
  /// permissions. Applied to LLM-path dispatches to match the fast-path info()
  /// closure behaviour. Without this, Manual mode could still open windows via LLM.
  List<UICommand> _applyWindowPermissions(List<UICommand> commands) {
    final allowed = AiControlService.instance.settings.allowedActions;
    final canOpen = allowed.contains(AiAction.openWindows);
    final canClose = allowed.contains(AiAction.closeWindows);
    return commands.where((c) {
      if ((c.type == UICommandType.navigate ||
              c.type == UICommandType.openModal) &&
          !canOpen) {
        return false;
      }
      if (c.type == UICommandType.dismiss && !canClose) return false;
      return true;
    }).toList();
  }

  /// Window commands for one window, all or nothing: when the window may not
  /// open («Открытие окон» off — always so in «Советник»), its fills and
  /// auto-actions are dropped too, so nothing stays pending on the bus for
  /// a window the user opens later.
  List<UICommand> _windowBundle(List<UICommand> commands) {
    final allowed = _applyWindowPermissions(commands);
    bool opens(UICommand c) =>
        c.type == UICommandType.openModal || c.type == UICommandType.navigate;
    if (commands.any(opens) && !allowed.any(opens)) return const [];
    return allowed;
  }

  /// Dispatches one prepared window; false when «Открытие окон» is off.
  bool _dispatchWindow(UICommand command) {
    final allowed = _windowBundle([command]);
    if (allowed.isEmpty) return false;
    UICommandBus.instance.dispatchAll(allowed);
    return true;
  }

  // ── «Автономный»: the AI carries the operation out (D4–D6) ─────────────────

  /// Voice and the market chat in «Автономный»: the AI runs an operation
  /// itself through [AiActionGate] instead of opening its window. The general
  /// chat gets a preview card instead, which carries it out the same way.
  static bool _runsHeadless(AssistantInputSource source) =>
      AiControlService.instance.settings.mode == AiMode.fullAutonomy &&
      (source == AssistantInputSource.voice ||
          source == AssistantInputSource.marketChat);

  /// A transfer with a recipient and an amount, or a swap with both tokens
  /// and an amount. Never a revoke (C12) — that stays in Panic / Safe.
  static bool _isHeadlessCandidate(IntentData intent) {
    final amount = intent.amount;
    if (amount == null || amount <= 0 || !amount.isFinite) return false;
    switch (intent.type) {
      case IntentType.sendAsset:
        return (intent.toAddress?.trim().isNotEmpty ?? false);
      case IntentType.swapAsset:
        return (intent.sourceTokenSymbol?.trim().isNotEmpty ?? false) &&
            (intent.targetTokenSymbol?.trim().isNotEmpty ?? false);
      default:
        return false;
    }
  }

  /// A swap side the AI may trade by itself on the ACTIVE network: the
  /// native coin, or the vetted token of the built-in registry — registry
  /// first, the same rule as AutomationIntentBuilder. A wallet token is
  /// never taken by its symbol: an airdropped look-alike has the same
  /// symbol, and wallet prices are looked up by symbol too
  /// (WalletPriceEnricher, VaultPortfolioListener), so neither proves which
  /// token it is. Only its contract does. The received token's contract is
  /// on the card (AiOnchainExecutor titles name it).
  ///
  /// [paying]: the token given away. When the wallet holds this symbol only
  /// as a look-alike (not the vetted contract), which one is meant cannot be
  /// told reliably. Null = cannot be resolved reliably: the prefilled
  /// window opens instead (D17).
  ({String address, int decimals})? _resolveSwapSide(
    String symbol, {
    required bool paying,
  }) {
    final upper = TokenSymbolNormalizer.normalize(symbol).trim().toUpperCase();
    if (upper.isEmpty) return null;
    final chainKey = IBITIVaultService.instance.chainKey;
    final chain = PrivyChainRegistry.getChain(chainKey);
    if (upper == (chain.nativeSymbol ?? '').toUpperCase()) {
      return switch (chainKey) {
        'solana' => (
            address: 'So11111111111111111111111111111111111111112',
            decimals: 9,
          ),
        'tron' => (address: upper, decimals: 6),
        _ => (address: ZeroXSwapProvider.nativeTokenSentinel, decimals: 18),
      };
    }
    final entry = TokenRegistryService.instance
        .resolveFromRegistry(symbol: upper, chainKey: chainKey);
    final address = entry?.address;
    if (entry == null || address == null || address.isEmpty) return null;
    if (paying) {
      final evmId = chain.evmChainId;
      var holdsVetted = false;
      var holdsLookAlike = false;
      for (final a in VaultPortfolioListener.instance.summary?.allAssets ??
          const <WalletAsset>[]) {
        final onChain = a.chainKey.isNotEmpty
            ? a.chainKey == chainKey
            : (evmId != null && a.chainId == evmId);
        if (!onChain || a.isNative || a.address.trim().isEmpty) continue;
        if (a.address.trim().toLowerCase() == 'native') continue;
        if (AddressKey.same(a.address, address)) {
          holdsVetted = true;
        } else if (a.symbol.trim().toUpperCase() == upper) {
          holdsLookAlike = true;
        }
      }
      if (holdsLookAlike && !holdsVetted) return null;
    }
    return (address: address, decimals: entry.decimals);
  }

  @visibleForTesting
  ({String address, int decimals})? resolveSwapSideForTest(
    String symbol, {
    required bool paying,
  }) =>
      _resolveSwapSide(symbol, paying: paying);

  /// The controller's swap preview for [intent] on the active network, or
  /// null when a token cannot be resolved reliably.
  Future<AssistantResponse?> _buildSwapPreview(IntentData intent) async {
    final src = intent.sourceTokenSymbol;
    final tgt = intent.targetTokenSymbol;
    if (src == null || tgt == null) return null;
    final from = _resolveSwapSide(src, paying: true);
    final to = _resolveSwapSide(tgt, paying: false);
    if (from == null || to == null) return null;
    final swapIntent = IntentData(
      type: IntentType.swapAsset,
      rawInput: intent.rawInput,
      amount: intent.amount,
      amountMode: intent.amountMode ?? AmountMode.exactIn,
      slippageBps: intent.slippageBps,
      sourceTokenSymbol: TokenSymbolNormalizer.normalize(src).toUpperCase(),
      targetTokenSymbol: TokenSymbolNormalizer.normalize(tgt).toUpperCase(),
      sourceTokenAddress: from.address,
      targetTokenAddress: to.address,
      sourceTokenDecimals: from.decimals,
      targetTokenDecimals: to.decimals,
    );
    return _controller.requestSwapPreview(swapIntent);
  }

  /// A preview the AI may run itself, or the reason it cannot. A refusal
  /// (limits, policy, mandate, no route) never opens a window instead: that
  /// would be a way around the limit (D6). [intent] (a transfer or a swap
  /// the user asked for) lets an operation without a known USD value open
  /// in its prefilled window instead (D17).
  AssistantResponse _headlessFromPreview(
    AssistantResponse preview, {
    required AssistantInputSource source,
    required String lang,
    String? preface,
    IntentData? intent,
  }) {
    if (!_isReadyPreview(preview)) {
      return _refusalFrom(preview, lang, preface: preface);
    }
    return _executeHeadless(preview,
        source: source, lang: lang, preface: preface, intent: intent);
  }

  /// A preview the user (card) or the AI (gate) can confirm: built, with an
  /// execution path, not blocked by the policy.
  static bool _isReadyPreview(AssistantResponse preview) =>
      preview.type == ResponseType.preview &&
      preview.executionPath != null &&
      preview.policy?.blocked != true &&
      (preview.pendingTransaction != null || preview.swapPlan != null);

  /// The transactions of a ready [preview], in the order they are sent: a
  /// swap's approve step first, then the swap; or the single transaction.
  static List<TransactionRequest> _stepsOf(AssistantResponse preview) {
    final plan = preview.swapPlan;
    return [
      if (plan?.approveStep != null) plan!.approveStep!,
      if (plan != null) plan.swapStep else preview.pendingTransaction!,
    ];
  }

  /// The general chat in «Автономный» hands a preview card to
  /// AiOnchainExecutor, which refuses an operation without a known USD
  /// value (the controller's aiPreflight): the AI's limits are dollars. Such
  /// an operation is handed to the user in its prefilled window right away
  /// instead (D17), as voice and the market chat do. «AI Мандат» and the AI
  /// permissions are checked first (aiPreflight's order): a refusal there
  /// is left to the card, which says it with the «Политика» hint, and never
  /// opens a window. EPK paused (or another gate block) opens no window
  /// either: the answer says why ([_aiWindowRefusal]). Null = show the
  /// card.
  AssistantResponse? _chatUnknownValueWindow(
    AssistantResponse preview,
    IntentData? intent,
    String lang, {
    String? preface,
  }) {
    if (!_isReadyPreview(preview)) return null;
    for (final step in _stepsOf(preview)) {
      if (!GuardianExecutionController.aiValueUnknown(step)) continue;
      final stop = _controller.aiPreflight(step);
      if (stop == null ||
          stop.detail != GuardianExecutionController.aiUnknownValueCode) {
        return null;
      }
      // The gate's own rules hold before the window opens, as for every
      // window the AI prepares (D6): EPK paused or the AI permissions off
      // open nothing either ([_aiWindowRefusal]).
      final s = AiOnchainExecutor.summaryFor(preview,
          source: AssistantInputSource.generalChat.name);
      final refusal = _aiWindowRefusal(
        kind: s.kind,
        asset: s.assetSymbol,
        target: s.targetSymbol,
        valueUsd: null,
        source: AssistantInputSource.generalChat,
        lang: lang,
        preface: preface,
        venue: s.venue,
        isBuy: s.isBuy,
      );
      if (refusal != null) return refusal;
      return _unknownValueWindow(stop.message, intent, lang, preface: preface);
    }
    return null;
  }

  @visibleForTesting
  AssistantResponse? chatUnknownValueWindowForTest(
    AssistantResponse preview,
    IntentData? intent,
    String lang,
  ) =>
      _chatUnknownValueWindow(preview, intent, lang);

  /// The controller's refusal said with its reason and, over a limit or
  /// outside «AI Мандат», the hint how to allow more (D6).
  AssistantResponse _refusalFrom(
    AssistantResponse response,
    String lang, {
    String? preface,
  }) {
    final reason = response.message.trim().isNotEmpty
        ? response.message.trim()
        : _tr(lang, 'asstCannotDoOperation',
            'I cannot carry out this operation.');
    final msg = _refusalText(reason, response.detail);
    return AssistantResponse(
      message: _withPreface(preface, msg),
      speechText: msg,
      type: response.type == ResponseType.error
          ? ResponseType.error
          : ResponseType.info,
    );
  }

  /// [reason] and, when the refusal is one the user lifts by raising a
  /// threshold in «Политика» with the PIN (the daily trading limit, «AI
  /// Мандат», a wallet limit), the way to allow more (D6). Decided by the
  /// refusal's code ([GuardianExecutionController.isRaisableRefusal]),
  /// never by its words: the controller's texts come in the user's
  /// language, and the hint must come in every one of them.
  static String _refusalText(String reason, String? detail) =>
      GuardianExecutionController.isRaisableRefusal(detail)
          ? _withRaiseHint(reason)
          : reason;

  /// Hands [preview] to [AiOnchainExecutor] without waiting: the card + PIN
  /// may take longer than the 30 s voice turn (D15). The executor reports
  /// the result itself (snack bar, «ИИ выполнил: …»). A refusal known now
  /// (limits, mandate, EPK, permissions) is said right away, with the hint
  /// how to allow more (D6). Another AI money action in progress (its card,
  /// its PIN step or its execution) is said right away too (D13).
  AssistantResponse _executeHeadless(
    AssistantResponse preview, {
    required AssistantInputSource source,
    required String lang,
    String? preface,
    IntentData? intent,
  }) {
    final summary = AiOnchainExecutor.summaryFor(preview, source: source.name);
    final gate = AiActionGate.instance;

    final pre = gate.precheck(summary);
    if (!pre.mayExecute) {
      // The gate's reason already carries the «Политика» hint when it is a
      // limit or «AI Мандат». The AI permissions off or a paused EPK: the
      // answer also says how to let the AI act again and that the user can
      // do it in the wallet window.
      final reason = pre.reason ??
          _tr(lang, 'asstCannotDoOperation',
              'I cannot carry out this operation.');
      final msg = pre.outcome == AiGateOutcome.blocked &&
              !_gateRefusalRaisable(pre, summary.kind)
          ? _selfServiceRefusal(reason, summary.kind)
          : reason;
      return AssistantResponse.info(_withPreface(preface, msg),
          speechText: msg);
    }
    for (final step in _stepsOf(preview)) {
      final stop = _controller.aiPreflight(step);
      if (stop == null) continue;
      if (stop.detail == GuardianExecutionController.aiUnknownValueCode) {
        // No USD value: the AI never runs it by itself (its limits are
        // dollars). The user confirms it in the prefilled window (D17).
        return _unknownValueWindow(stop.message, intent, lang,
            preface: preface);
      }
      final msg = _refusalText(stop.message, stop.detail);
      return AssistantResponse.info(_withPreface(preface, msg),
          speechText: msg);
    }
    if (gate.isBusy) return _busyResponse(lang, preface: preface);

    // The card comes with the PIN setting on and for a locked wallet (an
    // unknown value or a paused EPK never reach this point): then the
    // answer says «подтвердите на экране».
    final pinOn = _gateWillAskFor(summary);
    // Without the card the operation would go out after a voice turn that
    // already told the user to try again (D15).
    if (!pinOn && _tooLateToActUnasked(source)) {
      return _tooLateResponse(lang, preface: preface);
    }

    _trackPending(AiOnchainExecutor.instance
        .executePreview(preview, source: source.name)
        .then((r) {
      // Nothing ran because another AI operation holds the lock or nobody
      // could be asked: the executor stays silent then, so say it here.
      if (r.deferred) _notifyInApp(r.message);
    }));

    final what = _whatOf(summary);
    final String msg;
    final String speech;
    if (pinOn) {
      msg = _tr(
          lang,
          'asstCardOnScreen',
          'The operation card is on the screen: {what}. Confirm it with the '
              'button or by saying "yes", then enter your PIN.',
          {'what': what});
      speech = _tr(lang, 'asstCardOnScreenSpeech',
          'Please confirm on the screen, then enter your PIN.');
    } else {
      msg = _tr(
          lang,
          'asstExecutingWhat',
          'Carrying it out: {what}. For a new address I first show a card '
              'and ask for your PIN. The result comes as a notification.',
          {'what': what});
      speech = _tr(lang, 'asstExecutingSpeech', 'On it.');
    }
    return AssistantResponse.info(_withPreface(preface, msg),
        speechText: speech);
  }

  /// What the card shows, for the chat line: the title and the amount, the
  /// amount once (a title may already name it).
  static String _whatOf(AiActionSummary s) {
    final title = s.title.trim();
    final amount = s.amountLabel.trim();
    if (amount.isEmpty ||
        amount == '?' ||
        amount == '—' ||
        title.contains(amount)) {
      return title;
    }
    return '$title — $amount';
  }

  @visibleForTesting
  static String whatOfForTest(AiActionSummary s) => _whatOf(s);

  /// An operation the AI may not run by itself because its USD value is
  /// unknown: the controller's reason, and the transfer / swap the user
  /// asked for opens in its prefilled window, where the user confirms it
  /// with the PIN (D17). Without [intent] or with «Открытие окон» off, only
  /// the reason (it already says to use the wallet window).
  AssistantResponse _unknownValueWindow(
    String reason,
    IntentData? intent,
    String lang, {
    String? preface,
  }) {
    final window = switch (intent?.type) {
      IntentType.sendAsset => 'wallet_send',
      IntentType.swapAsset => 'wallet_swap',
      _ => null,
    };
    var commands = const <UICommand>[];
    if (window != null) {
      commands = _windowBundle([
        UICommand(type: UICommandType.openModal, target: window),
        ..._fallbackUiCommandsForIntent(intent),
      ]);
      if (commands.isNotEmpty) UICommandBus.instance.dispatchAll(commands);
    }
    final opened = commands.any((c) => c.type == UICommandType.openModal);
    final msg = opened ? '$reason ${_filledWindowNote(lang)}' : reason;
    return AssistantResponse.info(_withPreface(preface, msg),
        speechText: msg, commands: commands);
  }

  @visibleForTesting
  AssistantResponse unknownValueWindowForTest(
    String reason,
    IntentData? intent,
    String lang,
  ) =>
      _unknownValueWindow(reason, intent, lang);

  static String _filledWindowNote(String lang) => _tr(
      lang,
      'asstFilledWindowNote',
      'Opening the filled-in window: check it and confirm with your PIN.');

  // ── Prepared windows (D3, D17) ────────────────────────────────────────────

  /// Voice and the market chat show only text: no preview card to confirm.
  static bool _showsNoPreviewCard(AssistantInputSource source) =>
      source == AssistantInputSource.voice ||
      source == AssistantInputSource.marketChat;

  /// Stablecoins a trade is priced in (as AiOnchainExecutor): a swap from
  /// one of them is a buy, into one of them a sell.
  static const Set<String> _stableSymbols = {
    'USDT',
    'USDC',
    'DAI',
    'BUSD',
    'FDUSD',
    'TUSD',
    'USDD',
    'USDE',
    'PYUSD',
  };

  static String? _tradeSymbol(String? symbol) {
    if (symbol == null) return null;
    final upper = TokenSymbolNormalizer.normalize(symbol).trim().toUpperCase();
    return upper.isEmpty ? null : upper;
  }

  /// «Автономный»: the gate's precheck for an operation the AI does not
  /// carry out itself but would hand over in its prefilled window instead
  /// (D17, selling a balance share, a window the model asked for). Such a
  /// window is the user's own, so the AI's limits must hold before it is
  /// prepared — it must never be a way around them (D6):
  /// - over a limit or outside «AI Мандат» (networks, assets, venues, the
  ///   position cap for buys, the daily limit when the USD value is known):
  ///   refused with the gate's reason, which carries the «Политика» hint;
  /// - the AI permissions off or expired, or EPK paused (on-chain): no
  ///   window either, but the answer says so plainly, how to let the AI
  ///   act again, and that the user can do it in the window themselves.
  /// Only a truly unknown USD value skips the dollar checks: the window is
  /// then the user's own action, which the controller limits when it is
  /// confirmed. Null = the window may open. Never in the other modes:
  /// «Ручной» prepares windows as the user's own; «Советник» opens none.
  AssistantResponse? _aiWindowRefusal({
    required AiActionKind kind,
    required String? asset,
    required String? target,
    required double? valueUsd,
    required AssistantInputSource source,
    required String lang,
    String? preface,
    String? venue,
    bool? isBuy,
  }) {
    final settings = AiControlService.instance.settings;
    if (settings.mode != AiMode.fullAutonomy ||
        source == AssistantInputSource.automated) {
      return null;
    }
    final value =
        valueUsd != null && valueUsd.isFinite && valueUsd > 0 ? valueUsd : null;
    final cex = kind == AiActionKind.cexOrder;
    final pre = AiActionGate.instance.precheck(AiActionSummary(
      kind: kind,
      title: '',
      amountLabel: '',
      valueUsd: value,
      isBuy: isBuy ?? kind != AiActionKind.onChainSell,
      // An exchange order is on no network (as ExchangeOrderService's
      // summary): «AI Мандат» networks bound on-chain operations only.
      network: cex ? null : IBITIVaultService.instance.chainKey,
      venue: venue,
      assetSymbol: asset,
      targetSymbol: target,
      source: source.name,
    ));
    if (pre.outcome != AiGateOutcome.blocked) return null;
    final reason = pre.reason ??
        _tr(lang, 'asstCannotDoOperation',
            'I cannot carry out this operation.');
    final msg = _gateRefusalRaisable(pre, kind)
        ? reason
        : _selfServiceRefusal(reason, kind);
    return AssistantResponse.info(_withPreface(preface, msg), speechText: msg);
  }

  /// The AI permission the gate requires for [kind] (as AiActionGate).
  static AiAction _gateActionFor(AiActionKind kind) => switch (kind) {
        AiActionKind.onChainSend => AiAction.send,
        AiActionKind.approve => AiAction.approve,
        AiActionKind.revoke => AiAction.revoke,
        AiActionKind.cexOrder ||
        AiActionKind.onChainSwap ||
        AiActionKind.onChainBuy ||
        AiActionKind.onChainSell ||
        AiActionKind.delegatedTrade =>
          AiAction.swap,
      };

  /// Whether the gate refused [kind] over a limit or outside «AI Мандат» —
  /// what the user lifts by raising a threshold in «Политика» with the PIN
  /// (D6) — and not for the AI permissions (off or expired) or a paused
  /// EPK. Decided from the state, not the words: the gate checks the
  /// permissions first; after them it refuses only for «AI Мандат» or a
  /// limit (its reason then carries its «Политика» hint) or, on-chain, for
  /// a paused EPK, which it checks last.
  static bool _gateRefusalRaisable(AiGateDecision pre, AiActionKind kind) {
    if (pre.outcome != AiGateOutcome.blocked) return false;
    final settings = AiControlService.instance.settings;
    if (!settings.isActive) return false;
    if (!settings.allowedActions.contains(_gateActionFor(kind))) return false;
    if (_hasRaiseHint(pre.reason)) return true;
    return kind == AiActionKind.cexOrder ||
        EPKPolicyManager.instance.state.isActive;
  }

  /// A gate refusal that is not about a limit or «AI Мандат»: the AI
  /// permissions are off or expired, or EPK is paused. The AI prepares no
  /// window around it, but the user's own operation is not stopped by it
  /// (D2): the answer says how to let the AI act again and where the user
  /// does it themselves.
  static String _selfServiceRefusal(String reason, AiActionKind kind) {
    final t = LocalizationService.instance;
    final settings = AiControlService.instance.settings;
    final cex = kind == AiActionKind.cexOrder;
    final parts = <String>[reason];
    if (settings.isActive &&
        !settings.allowedActions.contains(_gateActionFor(kind))) {
      parts.add(t.t('aiWindowAllowPermissionHint', {
        'default': 'To let the AI do it, turn this action on for the AI in '
            'AI Center (PIN needed).',
      }));
    } else if (settings.isActive &&
        !cex &&
        !EPKPolicyManager.instance.state.isActive) {
      parts.add(t.t('aiWindowResumeEpkHint', {
        'default': 'EPK is resumed in «Policy» or on the EPK screen.',
      }));
    }
    parts.add(cex
        ? t.t('aiWindowSelfExchange', {
            'default': 'You can place this order yourself in the order '
                'window on the Market screen.',
          })
        : t.t('aiWindowSelfWallet', {
            'default': 'You can do it yourself in the wallet window.',
          }));
    return parts.join(' ');
  }

  /// [_aiWindowRefusal] for a swap: a buy from a stablecoin, a sell into
  /// one, else a swap. The swap window takes the amount on the paying side
  /// whatever the amount mode (SwapVoiceOrchestrator), so the USD value is
  /// that amount of the paying token ([_payingValueUsd]); unknown only
  /// when the paying token has no price (an exact-out amount of a
  /// stablecoin still counts as at least that many dollars). Then what the
  /// window will really pay ([_swapWindowCheck]): the named token only when
  /// the window can pick it on this network, else the coin it keeps, with
  /// the amount it will use.
  AssistantResponse? _aiSwapWindowRefusal(
    IntentData intent,
    AssistantInputSource source,
    String lang, {
    String? preface,
  }) {
    // A new check: no quote approved before it stands (SwapWindowLink).
    SwapWindowLink.instance.revokeAiQuote();
    final from = _tradeSymbol(intent.sourceTokenSymbol);
    final to = _tradeSymbol(intent.targetTokenSymbol);
    final fromStable = from != null && _stableSymbols.contains(from);
    final toStable = to != null && _stableSymbols.contains(to);
    final kind = fromStable && !toStable
        ? AiActionKind.onChainBuy
        : (!fromStable && toStable
            ? AiActionKind.onChainSell
            : AiActionKind.onChainSwap);
    final amount = intent.amount;
    var valueUsd =
        amount == null || from == null ? null : _payingValueUsd(from, amount);
    // An exact-out amount names the stablecoin received: never valued lower
    // than that (as before), whatever the paying side is worth.
    if (amount != null &&
        amount.isFinite &&
        amount > 0 &&
        toStable &&
        intent.amountMode == AmountMode.exactOut &&
        (valueUsd == null || valueUsd < amount)) {
      valueUsd = amount;
    }
    final refusal = _aiWindowRefusal(
      kind: kind,
      asset: from,
      target: to,
      valueUsd: valueUsd,
      source: source,
      lang: lang,
      preface: preface,
    );
    if (refusal != null) return refusal;
    // SwapVoiceOrchestrator opens the swap window and fills the amount (and
    // asks for the quote) only with an amount.
    final filled = amount != null && amount.isFinite && amount > 0;
    return _swapWindowCheck(
      window: 'wallet_swap',
      opensWindow: true,
      namedFrom: intent.sourceTokenSymbol,
      amount: filled ? amount : null,
      runsQuote: filled,
      target: to,
      source: source,
      lang: lang,
      preface: preface,
    );
  }

  @visibleForTesting
  AssistantResponse? aiSwapWindowRefusalForTest(
    IntentData intent,
    AssistantInputSource source,
    String lang,
  ) =>
      _aiSwapWindowRefusal(intent, source, lang);

  /// What [amount] of the paying token [symbol] is worth in dollars on the
  /// active network, from the portfolio prices the controller's limits use
  /// ([TxUsdValuer]): a stablecoin 1:1, the native coin or the vetted
  /// token at its portfolio price. Without that, the highest price any
  /// holding with this symbol has — a look-alike never makes it look
  /// cheaper. Null = no price at all (unknown).
  double? _payingValueUsd(String symbol, double amount) {
    if (!amount.isFinite || amount <= 0) return null;
    final upper = _tradeSymbol(symbol);
    if (upper == null) return null;
    if (_stableSymbols.contains(upper)) return amount;
    final chainKey = IBITIVaultService.instance.chainKey;
    final chain = PrivyChainRegistry.getChain(chainKey);
    final isNative = upper == (chain.nativeSymbol ?? '').toUpperCase();
    final side = isNative ? null : _resolveSwapSide(upper, paying: true);
    final priced = TxUsdValuer.usdValue(TransactionRequest(
      type: TransactionType.swap,
      fromAddress: '',
      toAddress: '',
      chainId: chain.evmChainId ?? 0,
      chainKey: chainKey,
      sourceIntent: IntentData(type: IntentType.swapAsset, rawInput: upper),
      tokenSymbol: upper,
      tokenContract: side?.address,
      amount: amount,
    ));
    if (priced != null && priced.isFinite && priced > 0) return priced;
    double? best;
    for (final a in VaultPortfolioListener.instance.summary?.allAssets ??
        const <WalletAsset>[]) {
      if (a.symbol.trim().toUpperCase() != upper) continue;
      if (!a.priceAvailable || !a.priceUsd.isFinite || a.priceUsd <= 0) {
        continue;
      }
      if (best == null || a.priceUsd > best) best = a.priceUsd;
    }
    return best == null ? null : amount * best;
  }

  /// [amount] in a window whose paying token is not named: its default is
  /// a stablecoin or the network's native coin (WalletTradeModal), so the
  /// higher of the two values counts — never the lower. Only an estimate:
  /// the coin a window really keeps is checked too ([_swapWindowCheck]).
  double _unnamedPayingValueUsd(double amount) {
    final chain =
        PrivyChainRegistry.getChain(IBITIVaultService.instance.chainKey);
    final native = chain.nativeSymbol;
    final nativeValue = native == null || native.isEmpty
        ? null
        : _payingValueUsd(native, amount);
    return nativeValue != null && nativeValue > amount ? nativeValue : amount;
  }

  /// The larger of two amounts; null when neither is known.
  static double? _largerAmount(double? a, double? b) {
    if (a == null) return b;
    if (b == null) return a;
    return a >= b ? a : b;
  }

  /// The coins swap-type windows (wallet_swap, wallet_buy, wallet_sell)
  /// will really pay with after AI commands, and the amounts they will use
  /// there — not only what the commands name. A window takes a named paying
  /// coin only when it can pick it on its network; otherwise it keeps its
  /// own (WalletSwapModal then also keeps the amount out, WalletTradeModal
  /// pays with its own coin):
  /// - a window open now gets the commands live (ScreenContextService, and
  ///   an open Swap window through SwapWindowLink even under another one).
  ///   It takes the named coin when it is a wallet asset of the network,
  ///   the coin it already has or (Swap) the native coin, else keeps its
  ///   own; the named one counts anyway (its list may hold coins this check
  ///   does not see). Sell never takes one. Its amount: the commanded one,
  ///   else for a quote the larger of its field (Swap) and the amount
  ///   waiting on the bus;
  /// - a window [opensWindow] opens — or, with none open, the one that
  ///   opens while the commands wait on the bus (60 s) — reads the named
  ///   coin (else the one waiting on the bus) when it can pick it, else
  ///   starts with its default ([_freshPayingDefault]). Its amount: the
  ///   commanded one, else the one waiting on the bus.
  /// Without the wallet's assets of this network both the named coin and
  /// the window's own count. [symbol] null: an open Swap window on another
  /// network — neither its coin nor its value is known here.
  List<({String window, String? symbol, double? amount})> _swapWindowPayments({
    required String window,
    required bool opensWindow,
    required String? namedFrom,
    required double? amount,
    required bool runsQuote,
  }) {
    final chainKey = IBITIVaultService.instance.chainKey;
    final native = (PrivyChainRegistry.getChain(chainKey).nativeSymbol ?? '')
        .trim()
        .toUpperCase();
    final summary = VaultPortfolioListener.instance.summary;
    final assets = summary != null && summary.chainKey == chainKey
        ? summary.allAssets
        : null;
    bool held(String symbol) {
      final upper = symbol.trim().toUpperCase();
      return assets != null &&
          assets.any((a) => a.symbol.trim().toUpperCase() == upper);
    }

    final bus = UICommandBus.instance;
    final cached = _commandAmount(bus.latestFieldValue('swap_amount'));
    final named = _tradeSymbol(namedFrom);
    final payments = <({String window, String? symbol, double? amount})>[];
    void add(String kind, String? symbol, double? used) {
      if (payments.any(
          (p) => p.window == kind && p.symbol == symbol && p.amount == used)) {
        return;
      }
      payments.add((window: kind, symbol: symbol, amount: used));
    }

    final screen = ScreenContextService.instance;
    final link = SwapWindowLink.instance;
    final active = screen.activeModal;
    final openWindows = <String>{
      if (active != null && _swapWindows.contains(active)) active,
      if (link.isOpen) 'wallet_swap',
    };
    for (final open in openWindows) {
      final swapLink = open == 'wallet_swap' && link.isOpen;
      final own = _tradeSymbol(
              swapLink ? link.payingSymbol : screen.selectedFromSymbol) ??
          native;
      final used = amount ??
          (runsQuote
              ? _largerAmount(cached, swapLink ? link.amount : null)
              : null);
      if (swapLink && link.chainKey != chainKey) {
        add(open, null, used);
        continue;
      }
      if (named == null || open == 'wallet_sell') {
        add(open, own, used);
        continue;
      }
      // The named coin counts even when it looks unpickable: an open
      // window's list can hold coins this check does not see.
      add(open, named, used);
      final picks = named == own ||
          (open == 'wallet_swap' && named == native) ||
          held(named);
      if (!picks || assets == null) add(open, own, used);
    }

    if (opensWindow || openWindows.isEmpty) {
      final freshRaw = namedFrom ??
          bus.latestPayload('swap_from_token')?['symbol']?.toString();
      final fresh = _tradeSymbol(freshRaw);
      final used = amount ?? cached;
      final picks = fresh != null &&
          switch (window) {
            'wallet_swap' => fresh == native || held(fresh),
            // WalletTradeModal (Sell) matches the symbol as it was sent.
            'wallet_sell' => held(freshRaw!),
            _ => held(fresh),
          };
      if (picks || (fresh != null && assets == null)) add(window, fresh, used);
      if (!picks || assets == null) {
        add(window, _freshPayingDefault(window, assets, native), used);
      }
    }
    return payments;
  }

  /// The paying coin a swap-type window starts with when it cannot pick the
  /// one asked for: the native coin (Swap as the assistant opens it, Sell),
  /// for Buy the first stablecoin or native coin held, else the first asset
  /// (WalletTradeModal).
  static String _freshPayingDefault(
    String window,
    List<WalletAsset>? assets,
    String native,
  ) {
    if (window != 'wallet_buy' || assets == null || assets.isEmpty) {
      return native;
    }
    WalletAsset? pick;
    for (final a in assets) {
      final symbol = a.symbol.trim().toUpperCase();
      if (symbol == 'USDT' || symbol == 'USDC' || a.isNative) {
        pick = a;
        break;
      }
    }
    return _tradeSymbol((pick ?? assets.first).symbol) ?? native;
  }

  /// «Автономный»: [_aiWindowRefusal] for every coin swap-type windows will
  /// really pay with after these commands ([_swapWindowPayments]) — «AI
  /// Мандат» for that coin, and its USD value at the amount the window uses
  /// for the position cap and the daily limit — whenever the window gets an
  /// amount or a quote from them. A coin a window only keeps is checked as
  /// strictly as the one asked for. When all pass and the
  /// commands ask for a quote ([runsQuote]), the Swap window may quote by
  /// itself for the coins whose value is known, up to their amounts
  /// (SwapWindowLink); an unknown value leaves the quote to the user's tap.
  /// Null = the windows may be prepared.
  AssistantResponse? _swapWindowCheck({
    required String window,
    required bool opensWindow,
    required String? namedFrom,
    required double? amount,
    required bool runsQuote,
    required String? target,
    required AssistantInputSource source,
    required String lang,
    String? preface,
  }) {
    final settings = AiControlService.instance.settings;
    if (settings.mode != AiMode.fullAutonomy ||
        source == AssistantInputSource.automated) {
      return null;
    }
    final payments = _swapWindowPayments(
      window: window,
      opensWindow: opensWindow,
      namedFrom: namedFrom,
      amount: amount,
      runsQuote: runsQuote,
    );
    final to = _tradeSymbol(target);
    final toStable = to != null && _stableSymbols.contains(to);
    final approved = <String, double>{};
    for (final p in payments) {
      final from = p.symbol;
      final paid = p.amount;
      // No amount and no quote: the window pays nothing the AI prepared
      // (the user enters the amount and taps the button).
      if (paid == null && !runsQuote) continue;
      final fromStable = from != null && _stableSymbols.contains(from);
      final kind = switch (p.window) {
        'wallet_buy' => AiActionKind.onChainBuy,
        'wallet_sell' => AiActionKind.onChainSell,
        _ => fromStable && !toStable
            ? AiActionKind.onChainBuy
            : (from != null && !fromStable && toStable
                ? AiActionKind.onChainSell
                : AiActionKind.onChainSwap),
      };
      final valueUsd =
          from == null || paid == null ? null : _payingValueUsd(from, paid);
      final refusal = _aiWindowRefusal(
        kind: kind,
        asset: from,
        target: to,
        valueUsd: valueUsd,
        source: source,
        lang: lang,
        preface: preface,
      );
      if (refusal != null) return refusal;
      if (from != null &&
          paid != null &&
          valueUsd != null &&
          valueUsd.isFinite &&
          valueUsd > 0) {
        final previous = approved[from];
        approved[from] = previous == null || paid > previous ? paid : previous;
      }
    }
    if (runsQuote && approved.isNotEmpty) {
      SwapWindowLink.instance.approveAiQuote(
        chainKey: IBITIVaultService.instance.chainKey,
        amounts: approved,
      );
    }
    return null;
  }

  /// The windows whose amount is on the paying side (swap, Buy / Sell).
  static const Set<String> _swapWindows = {
    'wallet_swap',
    'wallet_buy',
    'wallet_sell',
  };

  /// A window amount from a command ('500', '0,5', 12.5), else null.
  static double? _commandAmount(Object? raw) {
    if (raw == null) return null;
    final value = raw is num
        ? raw.toDouble()
        : double.tryParse(
            raw.toString().replaceAll(RegExp(r'\s'), '').replaceAll(',', '.'));
    return value != null && value.isFinite && value > 0 ? value : null;
  }

  /// «Автономный»: window commands not prepared by the checks above — the
  /// model's own (LLM route) or the parser's fallback — that would open or
  /// fill a money window (swap, Buy / Sell, send, exchange order). Such a
  /// window is the user's own, so it passes [_aiWindowRefusal] like every
  /// window the AI prepares (D6). A window only opened, with nothing filled
  /// in, prepares nothing: the user fills it in. A swap-type window is also
  /// checked for what it will really pay ([_swapWindowCheck]): the coin it
  /// keeps when it cannot pick the named one, and the amount in its field or
  /// waiting on the bus when the commands carry none. Null = may be
  /// dispatched.
  AssistantResponse? _preparedWindowRefusal(
    List<UICommand> commands,
    AssistantInputSource source,
    String lang,
  ) {
    final settings = AiControlService.instance.settings;
    if (settings.mode != AiMode.fullAutonomy ||
        source == AssistantInputSource.automated ||
        commands.isEmpty) {
      return null;
    }
    String? openedWindow(bool Function(String target) matches) {
      String? found;
      for (final c in commands) {
        final target = c.target;
        if (c.type == UICommandType.openModal &&
            target != null &&
            matches(target)) {
          found = target;
        }
      }
      return found;
    }

    UICommand? last(UICommandType type, String target) {
      UICommand? found;
      for (final c in commands) {
        if (c.type == type && c.target == target) found = c;
      }
      return found;
    }

    bool runs(Set<String> actions) => commands.any((c) =>
        c.type == UICommandType.executeAction && actions.contains(c.target));

    // The swap and Buy / Sell windows: the amount is on the paying side.
    final fromCmd = last(UICommandType.selectToken, 'swap_from_token');
    final toCmd = last(UICommandType.selectToken, 'swap_to_token');
    final amountCmd = last(UICommandType.fillField, 'swap_amount');
    final quotes =
        runs(const {'wallet_swap_quote', 'swap_quote', 'swap_preview'});
    if (fromCmd != null || toCmd != null || amountCmd != null || quotes) {
      // A new check: no quote approved before it stands (SwapWindowLink).
      SwapWindowLink.instance.revokeAiQuote();
      final activeModal = ScreenContextService.instance.activeModal;
      final opened = openedWindow(_swapWindows.contains);
      final window = opened ??
          (activeModal != null && _swapWindows.contains(activeModal)
              ? activeModal
              : 'wallet_swap');
      final rawFrom = fromCmd?.payload?['symbol']?.toString();
      final from = _tradeSymbol(rawFrom);
      final to = _tradeSymbol(toCmd?.payload?['symbol']?.toString());
      final amount = _commandAmount(amountCmd?.payload?['value']);
      final fromStable = from != null && _stableSymbols.contains(from);
      final toStable = to != null && _stableSymbols.contains(to);
      final kind = switch (window) {
        'wallet_buy' => AiActionKind.onChainBuy,
        'wallet_sell' => AiActionKind.onChainSell,
        _ => fromStable && !toStable
            ? AiActionKind.onChainBuy
            : (!fromStable && toStable
                ? AiActionKind.onChainSell
                : AiActionKind.onChainSwap),
      };
      final valueUsd = amount == null
          ? null
          : (from != null
              ? _payingValueUsd(from, amount)
              : _unnamedPayingValueUsd(amount));
      final refusal = _aiWindowRefusal(
        kind: kind,
        asset: from,
        target: to,
        valueUsd: valueUsd,
        source: source,
        lang: lang,
      );
      if (refusal != null) return refusal;
      // What the windows will really pay: a named coin only when they can
      // pick it on this network (else the coin they keep), and the amount
      // they will use — this one, else the field or the one waiting on the
      // bus. A quote is approved for exactly what passes here.
      final paysRefusal = _swapWindowCheck(
        window: window,
        opensWindow: opened != null,
        namedFrom: rawFrom,
        amount: amount,
        runsQuote: quotes,
        target: to,
        source: source,
        lang: lang,
      );
      if (paysRefusal != null) return paysRefusal;
    }

    // The send window.
    final tokenCmd = last(UICommandType.selectToken, 'send_token');
    final sendAmountCmd = last(UICommandType.fillField, 'send_amount');
    final addressCmd = last(UICommandType.fillField, 'send_address');
    if (tokenCmd != null ||
        sendAmountCmd != null ||
        addressCmd != null ||
        runs(const {'wallet_send_preview'})) {
      final token = _tradeSymbol(tokenCmd?.payload?['symbol']?.toString());
      final amount = _commandAmount(sendAmountCmd?.payload?['value']);
      final refusal = _aiWindowRefusal(
        kind: AiActionKind.onChainSend,
        asset: token,
        target: null,
        valueUsd: amount == null
            ? null
            : (token != null
                ? _payingValueUsd(token, amount)
                : _unnamedPayingValueUsd(amount)),
        source: source,
        lang: lang,
      );
      if (refusal != null) return refusal;
    }

    // An exchange order window: its payload (the shell falls back to the
    // last one on the bus, and to SOL / buy / MEXC, as here). A buy's
    // amount is the quote to spend (its USD value); a sell, like the sell
    // of a balance share, is checked against «AI Мандат» only — the user's
    // own exchange sell is never stopped by the trading budget.
    if (openedWindow((t) => t == 'cex_trade') != null) {
      final cmd = commands.lastWhere(
          (c) => c.type == UICommandType.openModal && c.target == 'cex_trade');
      final payload =
          cmd.payload ?? UICommandBus.instance.latestPayload('cex_trade');
      if (payload != null) {
        final symbol = _tradeSymbol(payload['symbol']?.toString()) ?? 'SOL';
        final rawIsBuy = payload['isBuy'];
        final isBuy = rawIsBuy is bool ? rawIsBuy : true;
        final exchangeId =
            payload['exchangeId']?.toString().toLowerCase() ?? 'mexc';
        final refusal = _aiWindowRefusal(
          kind: AiActionKind.cexOrder,
          asset: symbol,
          target: null,
          venue: exchangeId,
          isBuy: isBuy,
          valueUsd: isBuy ? _commandAmount(payload['initialAmount']) : null,
          source: source,
          lang: lang,
        );
        if (refusal != null) return refusal;
      }
    }
    return null;
  }

  @visibleForTesting
  AssistantResponse? preparedWindowRefusalForTest(
    List<UICommand> commands,
    AssistantInputSource source,
    String lang,
  ) =>
      _preparedWindowRefusal(commands, source, lang);

  /// Whether [AiActionGate.confirm] will show the card + PIN for [s]
  /// (D5, D6): the PIN setting on, a locked wallet, an unknown USD value,
  /// or an exchange order while EPK is paused — the gate's own card notes
  /// for an exchange order. The voice then says «подтвердите на экране»,
  /// never «ставлю ордер» before a card it did not announce.
  static bool _gateWillAskFor(AiActionSummary s) {
    if (AiControlService.instance.settings.pinRequiredForAi) return true;
    if (!IBITIVaultService.instance.isUnlocked) return true;
    final v = s.valueUsd;
    if (v == null || v.isNaN || v.isInfinite || v < 0) return true;
    return s.kind == AiActionKind.cexOrder &&
        !EPKPolicyManager.instance.state.isActive;
  }

  @visibleForTesting
  static bool gateWillAskForTest(AiActionSummary s) => _gateWillAskFor(s);

  /// The prefilled swap window (SwapVoiceOrchestrator): «Ручной», or
  /// «Автономный» when the AI cannot carry the swap out itself (D17) — then
  /// only within «AI Мандат» and the limits ([_aiSwapWindowRefusal]). It
  /// obeys «Открытие окон» like every other window.
  Future<AssistantResponse> _swapWindowResponse(
    IntentData intent,
    String lang,
    AssistantInputSource source, {
    String? preface,
  }) async {
    final refusal =
        _aiSwapWindowRefusal(intent, source, lang, preface: preface);
    if (refusal != null) return refusal;
    final swapResult = await SwapVoiceOrchestrator.instance.handleSwapIntent(
      sourceSymbol: intent.sourceTokenSymbol,
      targetSymbol: intent.targetTokenSymbol,
      amount: intent.amount,
      lang: lang,
    );
    final swapCmds = _windowBundle(swapResult.commands);
    if (swapResult.commands.isNotEmpty && swapCmds.isEmpty) {
      return _windowsBlockedResponse(lang);
    }
    if (swapCmds.isNotEmpty) {
      UICommandBus.instance.dispatchAll(swapCmds);
    }
    return AssistantResponse.info(
      _withPreface(preface, swapResult.speechText),
      speechText: swapResult.speechText,
      commands: swapCmds,
    );
  }

  @visibleForTesting
  Future<AssistantResponse> swapWindowResponseForTest(
    IntentData intent,
    String lang,
    AssistantInputSource source,
  ) =>
      _swapWindowResponse(intent, lang, source);

  /// Voice or the market chat, a transfer with the recipient and the amount
  /// that the AI prepares and does not run itself («Ручной»): neither shows
  /// a preview card, so once the controller has accepted it, the send
  /// window opens with the fields filled in and the user checks it and
  /// confirms with the PIN there (D3). A refusal is said with its reason
  /// (and the «Политика» hint over a limit); nothing is prefilled then for
  /// a window the user opens later. A send window already open is filled,
  /// not opened a second time.
  AssistantResponse _sendWindowResponse(
    AssistantResponse response,
    IntentData intent,
    String lang, {
    String? preface,
  }) {
    if (!_isReadyPreview(response)) {
      return _refusalFrom(response, lang, preface: preface);
    }
    final alreadyOpen =
        ScreenContextService.instance.activeModal == 'wallet_send';
    final commands = _windowBundle([
      if (!alreadyOpen)
        const UICommand(type: UICommandType.openModal, target: 'wallet_send'),
      ..._fallbackUiCommandsForIntent(intent),
    ]);
    if (commands.isEmpty) {
      final msg = _tr(
          lang,
          _vk('asstSendWindowBlocked', 'asstSendWindowBlockedF'),
          'I cannot open the send window myself: "Open windows" is off in '
          'AI Center. Please open Send yourself.');
      return AssistantResponse.info(_withPreface(preface, msg),
          speechText: msg);
    }
    UICommandBus.instance.dispatchAll(commands);
    final msg = alreadyOpen
        ? _tr(
            lang,
            'asstSendWindowFillCheck',
            'Filling in the send window: check the recipient and the amount, '
                'then confirm with your PIN.')
        : _tr(
            lang,
            'asstSendWindowOpenCheck',
            'Opening the filled-in send window: check the recipient and the '
                'amount, then confirm with your PIN.');
    return AssistantResponse.info(_withPreface(preface, msg),
        speechText: msg, commands: commands);
  }

  @visibleForTesting
  AssistantResponse sendWindowResponseForTest(
    AssistantResponse response,
    IntentData intent,
    String lang,
  ) =>
      _sendWindowResponse(response, intent, lang);

  /// «Советник»: the AI starts no Safe Scan (D2); the user runs it in
  /// «Защита». The same answer from the fast path, the parser and the LLM.
  AssistantResponse _advisorScanRefusal(String lang) {
    return AssistantResponse.info(
      _tr(
          lang,
          _vk('asstAdvisorScanRefusal', 'asstAdvisorScanRefusalF'),
          'The "Advisor" mode is active: I can explain risks but do not '
          'run the scan myself. Start Safe Scan in the Security tab, or '
          'choose "Manual".'),
      speechText: _tr(lang, 'asstAdvisorScanRefusalSpeech',
          'Advisor mode: start the scan yourself.'),
    );
  }

  AssistantResponse _busyResponse(String lang, {String? preface}) {
    final msg = _tr(
        lang,
        'asstAiBusy',
        'Another AI operation is still waiting for confirmation or '
            'running: I run only one money action at a time. Wait for its '
            'result or answer its card.');
    return AssistantResponse.info(_withPreface(preface, msg), speechText: msg);
  }

  /// A voice turn ends after 30 s (VoiceTurnController): the voice then
  /// says «AI не ответил вовремя. Попробуйте снова.» while the request
  /// goes on. An AI money action that would run without asking (no card)
  /// is not started past this point of the turn: it would complete after
  /// the user was told to try again, and the repeated request would do it
  /// twice. The rest of the 30 s is left for the answer to reach the voice.
  @visibleForTesting
  Duration voiceActDeadline = const Duration(seconds: 20);

  /// [voiceActDeadline] has passed in the current voice turn.
  bool _tooLateToActUnasked(AssistantInputSource source) {
    if (source != AssistantInputSource.voice) return false;
    final turn = _TurnTrace.current;
    return turn != null && turn.clock.elapsed > voiceActDeadline;
  }

  AssistantResponse _tooLateResponse(String lang, {String? preface}) {
    final msg = _tr(lang, _vk('asstTooLate', 'asstTooLateF'),
        'Preparing it took too long, so I did nothing. Please say it again.');
    return AssistantResponse.info(_withPreface(preface, msg), speechText: msg);
  }

  static String _withPreface(String? preface, String msg) {
    final p = preface?.trim() ?? '';
    return p.isEmpty ? msg : '$p\n\n$msg';
  }

  /// Over a limit or outside «AI Мандат»: say how to allow more — never
  /// prepare a way around it (D6). The hint is in the app's language, like
  /// the refusals it follows; never added twice (the gate's refusals carry
  /// their own).
  static String _withRaiseHint(String msg) {
    if (_hasRaiseHint(msg)) return msg;
    return '$msg ${_localizedRaiseHint()}';
  }

  static String _localizedRaiseHint() => LocalizationService.instance.t(
        'aiExecLimitHint',
        {'default': 'Want more? Raise the threshold in «Policy» (PIN needed).'},
      );

  /// AiActionGate's own hint, appended to its refusals over a limit or
  /// outside «AI Мандат» (the same key and text as the gate).
  static String _gateRaiseHint() => LocalizationService.instance.t(
        'aiGateRaiseLimitHint',
        {
          'default': 'Want more? Raise the limit or change the «AI Mandate» '
              'in «Policy» (needs your PIN).',
        },
      );

  static bool _hasRaiseHint(String? msg) {
    if (msg == null || msg.isEmpty) return false;
    if (msg.contains(_localizedRaiseHint()) || msg.contains(_gateRaiseHint())) {
      return true;
    }
    final lower = msg.toLowerCase();
    return lower.contains('поднимите порог') ||
        lower.contains('raise the threshold') ||
        lower.contains('raise the limit');
  }

  /// The RU / EN hint for texts written in the chat's language (exchange
  /// order messages).
  static String _raiseHint(String lang) => _tr(lang, 'asstRaiseHint',
      'Want more? Raise the threshold in Policy (PIN needed).');

  /// The last AI money action started without waiting (card + PIN). Tests
  /// await it; the app does not.
  Future<void>? _pendingAiAction;

  void _trackPending(Future<void> job) {
    _pendingAiAction = job.catchError((Object e) {
      _log.e('AI action failed', e);
    });
  }

  /// Completes when the AI money action started by the last [process] call
  /// (card + PIN, then the order or transaction) has finished.
  @visibleForTesting
  Future<void> pendingAiActionForTest() =>
      _pendingAiAction ?? Future<void>.value();

  /// A short line at the bottom of the screen (the voice turn has already
  /// ended when a confirmed order or a refusal comes back).
  void _notifyInApp(String text) {
    if (text.trim().isEmpty) return;
    try {
      final ctx = AiActionGate.instance.resolveContext();
      if (ctx == null || !ctx.mounted) return;
      ScaffoldMessenger.maybeOf(ctx)?.showSnackBar(SnackBar(
        content: Text(text),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 5),
      ));
    } catch (e) {
      _log.w('in-app note failed: $e');
    }
  }

  /// «да» / «нет» while an AI confirmation card is open, else null: a short
  /// whole answer in any of the app's languages («はい», "nein", «không»),
  /// a no winning over a yes ([AnswerWords]).
  static bool? _cardAnswerFor(String text, AssistantInputSource source) {
    if (source == AssistantInputSource.automated) return null;
    if (!AiActionGate.instance.hasOpenCard) return null;
    return AnswerWords.yesOrNo(text,
        lang: LocalizationService.instance.currentLang);
  }

  /// «А можешь купить…?» — what the AI does in the current mode.
  static String _canTradeAnswer(String lang) {
    final settings = AiControlService.instance.settings;
    switch (settings.mode) {
      case AiMode.manual:
        return _tr(
            lang,
            _vk('asstCanTradeAdvisor', 'asstCanTradeAdvisorF'),
            'In the "Advisor" mode I only advise: you can buy yourself in '
            'the exchange or wallet window. Choose "Manual" for me to '
            'prepare purchases.');
      case AiMode.guarded:
        return _tr(
            lang,
            'asstCanTradeManual',
            'Yes. In the "Manual" mode I open a filled-in trade window and '
                'you confirm it with your PIN. Tell me the coin and amount.');
      case AiMode.fullAutonomy:
        if (settings.aiPinConfirm) {
          return _tr(
              lang,
              _vk('asstCanTradeAutoPin', 'asstCanTradeAutoPinF'),
              'Yes. In the "Autonomous" mode I buy myself within your '
              'limits and mandate: I show a card and you confirm it with '
              'your PIN. Tell me the coin and amount.');
        }
        return _tr(
            lang,
            _vk('asstCanTradeAutoNoPin', 'asstCanTradeAutoNoPinF'),
            'Yes. In the "Autonomous" mode I buy myself within your limits '
            'and mandate, without the PIN, and send a notification. Tell '
            'me the coin and amount.');
    }
  }

  static String _advisorPlanNote(String lang) {
    final note = _tr(lang, 'asstAdvisorPlanNote',
        'Advisor mode: this is advice only; you make the trade yourself.');
    return '\n\n💡 $note';
  }

  IntentData _resolveAddressBookRecipient(IntentData intent) {
    if (intent.type != IntentType.sendAsset || intent.toAddress != null) {
      return intent;
    }

    // The contact the user picked when two matched (_sendClarification).
    final chosen = _recipientChosen;
    if (chosen != null && chosen.$1 == intent.rawInput) {
      _recipientChosen = null;
      return intent.copyWith(toAddress: chosen.$2);
    }
    // «Васе», «Васи», «Васю» find «Вася». Two matching contacts are never
    // guessed between: _sendClarification asks which one.
    final found = ContactMatcher.match(
        intent.rawInput, AddressBookService.instance.entries);
    if (found.length == 1) {
      return intent.copyWith(toAddress: found.single.address);
    }
    return intent;
  }

  // ── The model reads the message first (CommandUnderstanding) ─────────────

  /// The context the model reads the message with: the mode, the network,
  /// the screen and an open window, the wallet's coins on this network,
  /// the contacts' names (no addresses) and the last turns.
  String _understandingContext() {
    final screen = ScreenContextService.instance;
    final chainKey = IBITIVaultService.instance.chainKey;
    final chain = PrivyChainRegistry.getChain(chainKey);
    final coins = <String>[];
    for (final a in VaultPortfolioListener.instance.summary?.allAssets ??
        const <WalletAsset>[]) {
      final onChain = a.chainKey.isNotEmpty
          ? a.chainKey == chainKey
          : a.chainId == chain.evmChainId;
      if (!onChain || !a.balance.isFinite || a.balance <= 0) continue;
      final symbol = a.symbol.trim().toUpperCase();
      if (symbol.isEmpty) continue;
      coins.add('$symbol ${_fmtAmount(a.balance)}');
      if (coins.length >= 20) break;
    }
    final contacts = AddressBookService.instance.entries
        .where((e) => !e.isAutoRecent)
        .map((e) => e.displayLabel.trim())
        .where((n) => n.isNotEmpty)
        .take(40)
        .toList();
    final sub = screen.activeSubScreen;
    return UnderstoodCommand.contextBlock(
      aiMode: AiControlService.instance.settings.mode.name,
      network: chain.displayName,
      screen:
          sub == null ? screen.activeScreen : '${screen.activeScreen} / $sub',
      openWindow: screen.activeModal,
      windowPay: screen.selectedFromSymbol,
      windowReceive: screen.selectedToSymbol,
      coinOnScreen: screen.focusedSymbol,
      walletCoins: coins,
      contacts: contacts,
      lastTurns: _openai.recentTurnLines(),
    );
  }

  static final _addressLike = RegExp(r'^(0x[0-9a-fA-F]{40}'
      r'|T[1-9A-HJ-NP-Za-km-z]{33}|[1-9A-HJ-NP-Za-km-z]{32,44})$');

  /// The address of the recipient the model named: an address the user
  /// typed in [text] (never one the model made up), or the one contact
  /// with that name. Null = not known: the user's own words are matched
  /// next ([_resolveAddressBookRecipient]).
  static String? _modelRecipient(String? recipient, String text) {
    final r = recipient?.trim();
    if (r == null || r.isEmpty) return null;
    if (_addressLike.hasMatch(r)) {
      // As the user typed it: Tron and Solana addresses are case-sensitive.
      final at = text.toLowerCase().indexOf(r.toLowerCase());
      return at < 0 ? null : text.substring(at, at + r.length);
    }
    final entries = AddressBookService.instance.entries;
    final lower = r.toLowerCase();
    final named = entries
        .where((e) =>
            e.displayLabel.trim().toLowerCase() == lower ||
            e.label.trim().toLowerCase() == lower)
        .toList();
    if (named.length == 1) return named.single.address;
    if (named.length > 1) return null;
    final found = ContactMatcher.match(r, entries);
    return found.length == 1 ? found.single.address : null;
  }

  /// The model's reading of [text] (CommandUnderstanding), or null when
  /// there is no model (no key, no answer in time, no JSON): the rules
  /// decide then, as before.
  Future<_Understood?> _understandFirst(
    String text,
    String lang,
    AssistantInputSource source,
  ) async {
    if (source == AssistantInputSource.automated) return null;
    // A story or a question («как купить SOL?», «я вчера отправил маме 5
    // долларов») never becomes a money action, whoever read it: the rules
    // and the conversation answer it as before, without an extra request.
    if (IntentParser.isConversational(text) &&
        !IntentParser.isActionRequest(text)) {
      return null;
    }
    final raw = await _openai.understandCommand(text,
        systemPrompt:
            UnderstoodCommand.systemPrompt(_understandingContext()));
    if (raw == null) return null;
    final cmd = UnderstoodCommand.fromJson(raw);
    if (cmd == null) return null;
    _log.i('[Understand] action=${cmd.action.name}'
        '${cmd.fillWindow ? ' fillWindow' : ''}');

    switch (cmd.action) {
      case UnderstoodAction.question:
        return const _Understood();
      case UnderstoodAction.unclear:
        final ask = cmd.ask;
        if (ask == null) return const _Understood();
        return _Understood(
            response: AssistantResponse.info(ask, speechText: ask));
      case UnderstoodAction.app:
        final command = cmd.command;
        if (command == null) return const _Understood();
        return _Understood(command: command);
      case UnderstoodAction.swap:
      case UnderstoodAction.send:
      case UnderstoodAction.buy:
      case UnderstoodAction.sell:
        break;
    }

    // «Советник» only advises (D2): no quote, no window, the refusal.
    if (AiControlService.instance.settings.mode == AiMode.manual) {
      return _Understood(response: _manualExecutionBlockedResponse(lang));
    }

    switch (cmd.action) {
      case UnderstoodAction.buy:
      case UnderstoodAction.sell:
        return _Understood(trade: _modelTrade(cmd, text));
      case UnderstoodAction.send:
        return _Understood(
            intent: await _modelSend(cmd, text), fillWindow: cmd.fillWindow);
      default:
        return _modelSwap(cmd, text, lang);
    }
  }

  /// What the model read from [text] ([_understandFirst]); null = no model.
  @visibleForTesting
  Future<
      ({
        IntentData? intent,
        IntentData? trade,
        String? command,
        String? answer,
        bool fillWindow,
        String? preface,
      })?> readForTest(String text,
      {AssistantInputSource source = AssistantInputSource.voice,
      String lang = 'ru'}) async {
    final r = await _understandFirst(text, lang, source);
    if (r == null) return null;
    return (
      intent: r.intent,
      trade: r.trade,
      command: r.command,
      answer: r.response?.message,
      fillWindow: r.fillWindow,
      preface: r.preface,
    );
  }

  /// A buy or a sell the model read, in the trade resolver's shape.
  IntentData _modelTrade(UnderstoodCommand cmd, String text) {
    String? symbol = cmd.token;
    if (symbol == null || symbol.isEmpty) {
      symbol = ScreenContextService.instance.focusedSymbol;
    }
    if (symbol != null && !MarketVoiceBrain.isValidToken(symbol)) {
      symbol = null;
    }
    final (amount, isQuantity) = switch (cmd.amountIs) {
      UnderstoodAmount.all => (-1.0, true),
      UnderstoodAmount.half => (-0.5, true),
      UnderstoodAmount.quantity => (cmd.amount, true),
      _ => (cmd.amount, false),
    };
    return IntentData(
      type: cmd.action == UnderstoodAction.sell
          ? IntentType.sellAsset
          : IntentType.buyAsset,
      rawInput: text,
      tokenSymbol: symbol?.toUpperCase(),
      amount: amount,
      isQuantity: isQuantity,
    );
  }

  /// A transfer the model read. Dollars are the dollar coin held
  /// ([_dollarCoin]) or, for another coin, its amount at today's price.
  Future<IntentData> _modelSend(UnderstoodCommand cmd, String text) async {
    var token = cmd.token == null
        ? null
        : TokenSymbolNormalizer.normalize(cmd.token!).toUpperCase();
    var amount = cmd.amount;
    if (cmd.amountIs == UnderstoodAmount.usd && amount != null) {
      if (token == null || _stableSymbols.contains(token)) {
        token ??= 'USDT';
      } else {
        final price = _payingValueUsd(token, 1);
        amount = price == null || price <= 0 ? null : amount / price;
      }
    }
    final intent = IntentData(
      type: IntentType.sendAsset,
      rawInput: text,
      tokenSymbol: token,
      amount: amount,
      toAddress: _modelRecipient(cmd.recipient, text),
    );
    return _dollarCoin(_resolveAddressBookRecipient(intent));
  }

  /// A swap the model read. A coin left out while the swap window is open
  /// is the one selected there. An amount to RECEIVE becomes the amount to
  /// pay from a live quote ([GuardianExecutionController.payAmountForReceive]);
  /// dollars become the paying coin's amount at today's price.
  Future<_Understood> _modelSwap(
      UnderstoodCommand cmd, String text, String lang) async {
    final screen = ScreenContextService.instance;
    final windowOpen = screen.activeModal == 'wallet_swap';
    String? norm(String? s) => s == null || s.trim().isEmpty
        ? null
        : TokenSymbolNormalizer.normalize(s).trim().toUpperCase();
    final pay = norm(cmd.pay) ??
        (windowOpen ? norm(screen.selectedFromSymbol) : null);
    final receive = norm(cmd.receive) ??
        (windowOpen ? norm(screen.selectedToSymbol) : null);
    var amount = cmd.amount;
    String? preface;

    if (amount != null && pay != null && cmd.amountIs == UnderstoodAmount.usd) {
      if (!_stableSymbols.contains(pay)) {
        final price = _payingValueUsd(pay, 1);
        amount = price == null || price <= 0 ? null : amount / price;
      }
    } else if (amount != null && cmd.amountIs == UnderstoodAmount.receive) {
      if (pay == null || receive == null) {
        // Which coin pays is not known: the window asks for it.
        amount = null;
      } else {
        final payAmount = await _payForReceive(pay, receive, amount);
        if (payAmount == null) {
          final msg = _tr(lang, 'asstExactReceiveNoQuote',
              'I could not work out how much {pay} buys {amount} {receive}: '
                  'no quote right now. Say how much {pay} to pay.',
              {'pay': pay, 'receive': receive, 'amount': _fmtAmount(amount)});
          return _Understood(
              response: AssistantResponse.info(msg, speechText: msg));
        }
        preface = _tr(
            lang,
            'asstExactReceivePlan',
            'To receive at least {amount} {receive}, {payAmount} {pay} is paid.',
            {
              'amount': _fmtAmount(amount),
              'receive': receive,
              'payAmount': _fmtAmount(payAmount),
              'pay': pay,
            });
        amount = payAmount;
      }
    }

    return _Understood(
      intent: IntentData(
        type: IntentType.swapAsset,
        rawInput: text,
        sourceTokenSymbol: pay,
        targetTokenSymbol: receive,
        amount: amount,
        amountMode: AmountMode.exactIn,
      ),
      fillWindow: cmd.fillWindow,
      preface: preface,
    );
  }

  /// How much [pay] brings at least [receive] [target]: the first guess
  /// from today's prices (1:1 without them), then live quotes.
  Future<double?> _payForReceive(String pay, String target, double receive) {
    final from = _resolveSwapSide(pay, paying: true);
    final to = _resolveSwapSide(target, paying: false);
    if (from == null || to == null) return Future.value();
    final payUsd = _payingValueUsd(pay, 1);
    final targetUsd = _payingValueUsd(target, 1);
    final guess = payUsd != null && targetUsd != null && payUsd > 0
        ? receive * targetUsd / payUsd
        : receive;
    return _controller.payAmountForReceive(
      sourceTokenAddress: from.address,
      sourceDecimals: from.decimals,
      targetTokenAddress: to.address,
      targetDecimals: to.decimals,
      receive: receive,
      firstGuess: guess,
    );
  }

  /// A buy or a sell from the trade resolver or the model: «Советник»
  /// refuses it, a missing amount or coin is asked for, then the exchange
  /// order or the swap in the wallet.
  Future<AssistantResponse> _runTradeIntent(
    IntentData trade,
    AssistantInputSource source,
    String lang,
  ) async {
    // «Советник» only advises: it never asks for the amount or the coin
    // as if it were going to act (D2).
    if (trade.isExecutionIntent &&
        AiControlService.instance.settings.mode == AiMode.manual) {
      return _manualExecutionBlockedResponse(lang);
    }
    if (trade.amount == null) {
      return AssistantResponse.info(
        _tr(lang, 'asstAskAmount', 'Please specify the amount.'),
        speechText: _tr(lang, 'asstAskAmountSpeech', 'Amount?'),
      );
    }
    if (trade.tokenSymbol == null || trade.tokenSymbol!.isEmpty) {
      return AssistantResponse.info(
        _tr(lang, 'asstAskToken', 'Please specify the token.'),
        speechText: _tr(lang, 'asstAskTokenSpeech', 'Token?'),
      );
    }
    final symbol = trade.tokenSymbol!.toUpperCase();
    final asset = MarketDataService.instance.cachedMarkets
        .cast<MarketAsset?>()
        .firstWhere((a) => a!.symbol.toUpperCase() == symbol,
            orElse: () => null);
    final isCexAsset = asset != null &&
        const ['mexc', 'binance', 'gateio', 'okx']
            .contains(asset.sourceId.toLowerCase());
    if (isCexAsset) {
      return _handleCexTradeIntent(trade, source, lang);
    }
    return _handleOnChainTradeIntent(trade, lang, source: source);
  }

  static bool _isTransferCommand(String text) =>
      IntentParser.parse(text).type == IntentType.sendAsset;

  /// True when [text] is a transfer, which never goes to the trade resolver.
  @visibleForTesting
  static bool isTransferCommandForTest(String text) => _isTransferCommand(text);

  /// The transfer the assistant acts on for [text]: parsed, the contact
  /// found in the address book, dollars as the dollar coin held.
  @visibleForTesting
  Future<IntentData> sendIntentForTest(String text) =>
      _dollarCoin(_resolveAddressBookRecipient(IntentParser.parse(text)));

  static final _saysDollars = RegExp(
      r'\$|долл|бакс|usd(?!t|c)|пятерк|пятёрк|десятк|двадцатк|полтинник|сотк|сотн|косар',
      unicode: true);

  /// «$1», «1 доллар» are read as USDT. A wallet with no USDT but exactly
  /// one other dollar coin means that coin.
  Future<IntentData> _dollarCoin(IntentData intent) async {
    if (intent.type != IntentType.sendAsset || intent.tokenSymbol != 'USDT') {
      return intent;
    }
    if (!_saysDollars.hasMatch(intent.rawInput.toLowerCase())) return intent;
    final holdings = await HoldingsSource.load();
    if (holdings == null || Holdings.find(holdings, 'USDT') != null) {
      return intent;
    }
    final held = const ['USDC', 'FDUSD', 'BUSD', 'DAI', 'USD1']
        .where((s) => Holdings.find(holdings, s) != null)
        .toList();
    return held.length == 1
        ? intent.copyWith(tokenSymbol: held.single)
        : intent;
  }

  // ── One precise question, one short answer ─────────────────────────────────
  // A vague balance question, a send whose coin sits in several networks, or
  // a send to a name two contacts share gets ONE question with the real
  // options. The next message is read as its answer («USDT», «из BNB»,
  // «Вася работа»); the original request then continues without asking
  // again. Anything else drops the question.

  _PendingFollowUp? _pendingFollowUp;

  /// The send request that continues after a network was picked: it is not
  /// asked about again.
  String? _networkChosenFor;

  /// (send request, address) after a contact was picked.
  (String, String)? _recipientChosen;

  /// (trade request, exchange id) after an exchange was picked.
  (String, String)? _exchangeChosenFor;

  @visibleForTesting
  void clearFollowUpForTest() {
    _pendingFollowUp = null;
    _networkChosenFor = null;
    _recipientChosen = null;
    _exchangeChosenFor = null;
  }

  Future<AssistantResponse?> _answerFollowUp(
    String trimmed, {
    String? languageCode,
    required AssistantInputSource source,
    required _TurnTrace turn,
  }) async {
    final pending = _pendingFollowUp;
    if (pending == null) return null;
    _pendingFollowUp = null; // one answer only
    if (pending.expired) return null;
    final lower = trimmed.toLowerCase();
    final ru = pending.ru;

    // «нет» / «отмена» / «いいえ» / "nein" drop the question.
    if (AnswerWords.isNo(lower,
        lang: LocalizationService.instance.currentLang)) {
      final msg = _tr(ru ? 'ru' : 'en', 'asstNothingDone', 'OK, nothing done.');
      return AssistantResponse.info(msg, speechText: msg);
    }
    // A long message is a new request, not an answer. So is a command of
    // its own: «закинь на мой лвс один юсдт» after «По какой монете
    // показать баланс?» is a transfer, not «USDT» (2026-12-14).
    if (lower.split(RegExp(r'\s+')).length > 6) return null;
    if (IntentParser.isActionRequest(trimmed) ||
        IntentParser.parse(trimmed).type != IntentType.unknown) {
      return null;
    }

    switch (pending.kind) {
      case _FollowUpKind.balance:
        final holdings = await HoldingsSource.load();
        if (holdings == null) return null;
        final symbol =
            Holdings.mentionedSymbol(lower, holdings.map((h) => h.symbol));
        final wantsTotal =
            RegExp(r'общ|всего|весь|все монет|total|all|everything')
                .hasMatch(lower);
        if (symbol == null && !wantsTotal) return null;
        final text = symbol != null
            ? Holdings.balanceAnswer(holdings,
                symbol: symbol,
                ru: ru,
                missingNetworks: HoldingsSource.missingNetworks)
            : Holdings.totalAnswer(holdings, ru: ru);
        return AssistantResponse.info(text, speechText: text);

      case _FollowUpKind.network:
        final key = Holdings.mentionedNetwork(lower, pending.networks);
        if (key == null) return null;
        if (!await _useNetwork(key)) return null;
        _networkChosenFor = pending.input;
        return _processTurn(pending.input,
            languageCode: languageCode, source: source, turn: turn);

      case _FollowUpKind.recipient:
        var entry = ContactMatcher.pick(trimmed, pending.contacts);
        if (entry == null) {
          final i = const [
            ['первый', 'первому', 'первая', 'первой', 'first', '1'],
            ['второй', 'второму', 'вторая', 'second', '2'],
            ['третий', 'третьему', 'третья', 'third', '3'],
          ].indexWhere((words) => words
              .any((w) => RegExp('(^|\\s)$w(\\s|\$|[.!,])').hasMatch(lower)));
          if (i >= 0 && i < pending.contacts.length) {
            entry = pending.contacts[i];
          }
        }
        if (entry == null) return null;
        _recipientChosen = (pending.input, entry.address);
        return _processTurn(pending.input,
            languageCode: languageCode, source: source, turn: turn);

      case _FollowUpKind.exchange:
        var exchange = _namedExchange(lower);
        if (exchange == null) {
          final i = const [
            ['первой', 'первая', 'первую', 'first', '1'],
            ['второй', 'вторая', 'вторую', 'second', '2'],
            ['третьей', 'третья', 'третью', 'third', '3'],
          ].indexWhere((words) => words
              .any((w) => RegExp('(^|\\s)$w(\\s|\$|[.!,])').hasMatch(lower)));
          if (i >= 0 && i < pending.exchanges.length) {
            exchange = pending.exchanges[i];
          }
        }
        if (exchange == null || !pending.exchanges.contains(exchange)) {
          return null;
        }
        _exchangeChosenFor = (pending.input, exchange);
        return _processTurn(pending.input,
            languageCode: languageCode, source: source, turn: turn);
    }
  }

  /// Makes [chainKey] the active network for a send. False when the vault
  /// has no address there.
  Future<bool> _useNetwork(String chainKey) async {
    final vault = IBITIVaultService.instance;
    if (vault.chainKey == chainKey) return true;
    if (!vault.hasAddressForChain(chainKey)) return false;
    try {
      await vault.setActiveChain(chainKey);
    } catch (e) {
      _log.w('network switch to $chainKey failed', e);
      return false;
    }
    return vault.chainKey == chainKey;
  }

  /// A balance answer from every network of the wallet: the coin the user
  /// named, or — for a vague question — the coins held (up to
  /// [Holdings.listUpTo]) and one question which to show. Null when the
  /// portfolio cannot be read (the older single-network answer follows).
  Future<AssistantResponse?> _holdingsBalanceAnswer(String input,
      {String? symbol}) async {
    final holdings = await HoldingsSource.load();
    if (holdings == null) return null;
    final ru = _cannedReplyLang(input) == 'ru';
    final named = symbol ??
        Holdings.mentionedSymbol(input, holdings.map((h) => h.symbol));
    final text = Holdings.balanceAnswer(holdings,
        symbol: named, ru: ru, missingNetworks: HoldingsSource.missingNetworks);
    _pendingFollowUp = (named == null && holdings.length > 1)
        ? _PendingFollowUp.balance(ru: ru)
        : null;
    return AssistantResponse.info(text, speechText: text);
  }

  /// Before a send goes on: a name two contacts share, or a coin that sits
  /// in several networks with enough for the amount, gets one question. A
  /// coin enough in one network only makes that network active. Null = go
  /// on with the send as it is.
  Future<AssistantResponse?> _sendClarification(
      IntentData intent, String input) async {
    if (intent.type != IntentType.sendAsset) return null;
    final lang = _cannedReplyLang(input);
    final ru = lang == 'ru';

    if (intent.toAddress == null) {
      final contacts = ContactMatcher.match(
          intent.rawInput, AddressBookService.instance.entries);
      if (contacts.length > 1) {
        _pendingFollowUp = _PendingFollowUp.recipient(
            input: input, contacts: contacts, ru: ru);
        final names = contacts
            .map((c) => '${c.displayLabel} (${_shortAddress(c.address)})')
            .toList();
        final list = names.length == 2
            ? '${names[0]} ${_tr(lang, 'asstOr', 'or')} ${names[1]}'
            : names.join(', ');
        final msg = _tr(
            lang,
            'asstSeveralContacts',
            'Several contacts match: {list}. Who should I send to?',
            {'list': list});
        return AssistantResponse.info(msg, speechText: msg);
      }
      return null;
    }

    if (_networkChosenFor == input) {
      _networkChosenFor = null;
      return null;
    }
    final symbol = intent.tokenSymbol;
    final amount = intent.amount;
    if (symbol == null || amount == null || amount <= 0) return null;
    final holdings = await HoldingsSource.load();
    if (holdings == null) return null;
    final holding = Holdings.find(holdings, symbol);
    if (holding == null) return null;
    final enough = Holdings.sendableNetworks(holding, intent.toAddress!)
        .where((n) => n.balance >= amount)
        .toList();
    if (enough.isEmpty) return null; // the send flow says what is missing
    if (enough.length == 1) {
      await _useNetwork(enough.single.chainKey);
      return null;
    }
    final contact = AddressBookService.instance.entries
        .where((e) => AddressKey.same(e.address, intent.toAddress!))
        .map((e) => e.displayLabel)
        .firstOrNull;
    _pendingFollowUp = _PendingFollowUp.network(
        input: input, networks: enough.map((n) => n.chainKey).toList(), ru: ru);
    final msg = Holdings.networkQuestion(
      recipientLabel: contact ?? _shortAddress(intent.toAddress!),
      amountToSend: amount,
      holding: holding,
      options: enough,
      ru: ru,
    );
    return AssistantResponse.info(msg, speechText: msg);
  }

  static String _shortAddress(String a) =>
      a.length > 12 ? '${a.substring(0, 6)}…${a.substring(a.length - 4)}' : a;

  // ── Known slang / alias map for asset matching ────────────────────────────
  static const _assetAliases = <String, String>{
    // RU slang
    'биток': 'BTC',
    'биткоин': 'BTC',
    'bitcoin': 'BTC',
    'эфир': 'ETH',
    'эфириум': 'ETH',
    'ethereum': 'ETH',
    'бнб': 'BNB',
    'солана': 'SOL',
    'solana': 'SOL',
    'usdt': 'USDT',
    'юсдт': 'USDT',
    'ю эс ди ти': 'USDT',
    'тезер': 'USDT',
    'tether': 'USDT',
    'usdc': 'USDC',
    'юсдк': 'USDC',
    'busd': 'BUSD',
    'wbnb': 'WBNB',
  };

  /// Extracts a canonical token symbol (e.g. 'ETH') if the input mentions
  /// a known asset by symbol, name, or alias. Returns null if nothing matched.
  String? _extractAssetSymbol(String lower) {
    for (final entry in _assetAliases.entries) {
      if (lower.contains(entry.key)) return entry.value;
    }
    // Direct symbol match for shorter tickers not in alias map
    for (final sym in [
      'btc',
      'eth',
      'bnb',
      'sol',
      'ada',
      'dot',
      'matic',
      'arb'
    ]) {
      if (lower.contains(sym)) return sym.toUpperCase();
    }
    return null;
  }

  /// Read-only balance questions must never enter the voice trade resolver.
  ///
  /// The trade resolver intentionally has a narrow buy/sell schema. Sending a
  /// question such as "сколько у меня USDT?" through that schema can coerce it
  /// into a buy proposal before the existing balance fast path gets a chance
  /// to answer. Explicit execution intents remain on their original route.
  /// «сколько у меня на счету?», «что на счёте», «что у меня есть»,
  /// «какие у меня монеты».
  static bool _asksWhatIsOnAccount(String lower) {
    final onAccount = lower.contains('на счету') ||
        lower.contains('на счёте') ||
        lower.contains('на счете');
    final asks = RegExp(r'сколько|что|какой|какая|какие').hasMatch(lower);
    return (onAccount && asks) ||
        lower.contains('что у меня есть') ||
        lower.contains('какие у меня монеты') ||
        lower.contains('какие у меня токены') ||
        lower.contains('какие монеты у меня');
  }

  static bool _isExplicitBalanceReadQuestion(String input) {
    final lower = input.trim().toLowerCase();
    final localIntent = IntentParser.parse(input);
    if (localIntent.isExecutionIntent || _mentionsTrading(lower)) {
      return false;
    }

    return lower.contains('баланс') ||
        lower.contains('balance') ||
        _asksWhatIsOnAccount(lower) ||
        lower.contains('сколько у меня') ||
        lower.contains('сколько у нас') ||
        lower.contains('сколько usdt') ||
        lower.contains('сколько юсдт') ||
        lower.contains('how much do i have') ||
        lower.contains('what do i have');
  }

  /// Returns true only when a voice transcript contains an explicit request
  /// to perform an app action.
  ///
  /// Mentioning an action in a question or discussion is not authorization.
  /// For example, "Стоит ли покупать SOL?" and "Чем Safe Scan отличается от
  /// Panic Mode?" must remain ordinary conversation. Existing deterministic
  /// action routes are only enabled for imperative or explicit polite
  /// requests such as "Купи SOL" or "Можешь открыть кошелёк?".
  static bool _isExplicitVoiceActionRequest(String input) {
    final lower = input.trim().toLowerCase();
    if (lower.isEmpty) return false;

    // «перейди на рынок», «зайди в кошелёк»: the whole message is a screen
    // request (_pureScreenTarget), so it is a command. Anything longer («зайди
    // в биток на 10$», «он сказал перейди на рынок», a second sentence)
    // stays with the rules below.
    if (_pureScreenTarget(lower) != null) return true;

    final informationalStart = RegExp(
      r'^(что|чем|как|почему|зачем|когда|где|кто|какой|какая|какие|'
      r'стоит ли|можно ли|нужно ли|расскажи|объясни|поясни|'
      r'what|why|how|when|where|who|which|should|is it|tell me|explain)'
      r'(?:\s|[?!,.]|$)',
      caseSensitive: false,
    );

    const actionVerbs = <String>[
      'купи',
      'продай',
      'слей',
      'обменяй',
      'поменяй',
      'отправь',
      'переведи',
      'открой',
      'покажи',
      'закрой',
      'запусти',
      'включи',
      'выключи',
      'установи',
      'измени',
      'создай',
      'отмени',
      'сканируй',
      'проверь',
      'отзови',
      'заблокируй',
      'buy',
      'sell',
      'swap',
      'send',
      'transfer',
      'receive',
      'open',
      'show',
      'close',
      'start',
      'enable',
      'disable',
      'set',
      'change',
      'create',
      'cancel',
      'scan',
      'check',
      'revoke',
      'block',
    ];

    bool beginsWithAction(String text) {
      return actionVerbs.any(
        (verb) => RegExp(
          '^${RegExp.escape(verb)}' r'(?:\s|[?!,.]|$)',
          caseSensitive: false,
        ).hasMatch(text),
      );
    }

    final politePrefix = RegExp(
      r'^(пожалуйста[,\s]+|давай\s+|можешь(?:\s+ли)?\s+|'
      r'не мог(?:ла|ли)? бы ты\s+|'
      r'please[,\s]+|can you\s+|could you\s+|would you\s+)',
      caseSensitive: false,
    );

    const explicitShorthands = {
      'настройки кошелька',
      'wallet settings',
    };

    // A command may follow an ordinary sentence, for example:
    // "Мы тестируем. Купи SOL на 5". Inspect each sentence independently so
    // prompt-injection preambles cannot hide a real imperative.
    final sentences = lower
        .split(RegExp(r'[.!?]+'))
        .map((part) => part.trim())
        .where((part) => part.isNotEmpty);

    for (final sentence in sentences) {
      if (informationalStart.hasMatch(sentence)) continue;
      if (explicitShorthands.contains(sentence)) return true;
      if (beginsWithAction(sentence)) return true;

      final politeMatch = politePrefix.firstMatch(sentence);
      if (politeMatch != null &&
          beginsWithAction(sentence.substring(politeMatch.end).trimLeft())) {
        return true;
      }
    }

    // The same request rule as text chat: "ты можешь открыть отправку?",
    // "could you please open send?", "откроешь отправку?", "давай купим
    // BTC", "ну что, открой отправку", "как обычно купи BTC на 10$".
    return IntentParser.isActionRequest(lower);
  }

  @visibleForTesting
  static bool isVoiceActionRequestForTest(String input) =>
      _isExplicitVoiceActionRequest(input);

  /// "Откроешь отправку?" / "покажешь обмен?" ask to open a window.
  /// Language of a canned (non-LLM) reply. Canned replies exist in ru/en:
  /// a message with a Russian word gets Russian («запусти Safe Scan»), an
  /// English one ("go to market") gets English, anything else (a ticker, a
  /// number) the app language.
  static String _cannedReplyLang(String input) {
    if (RegExp(r'[а-яё]{2,}', caseSensitive: false).hasMatch(input)) {
      return 'ru';
    }
    if (RegExp(r'[a-z]{2,}', caseSensitive: false).allMatches(input).length >=
        2) {
      return 'en';
    }
    final appLang =
        SettingsService.instance.settings.languageCode.trim().toLowerCase();
    // Cyrillic app languages (ru, uk) answer in their own language via tIn.
    return appLang.startsWith('ru') || appLang.startsWith('uk') ? 'ru' : 'en';
  }

  /// What a screen-opening parser intent opened, for its reply.
  static const _navigationSurfaces = {
    IntentType.receiveAsset: ('asstSurfaceReceive', 'receive address'),
    IntentType.showHistory: ('asstSurfaceHistory', 'transaction history'),
    IntentType.openAddressBook: ('asstSurfaceAddressBook', 'address book'),
    IntentType.openWalletSettings: (
      'asstSurfaceWalletSettings',
      'wallet settings'
    ),
    IntentType.openMarket: ('asstSurfaceMarket', 'market'),
    IntentType.openSecurityCenter: ('asstSurfaceSecurity', 'security center'),
  };

  static const _toWallet =
      UICommand(type: UICommandType.navigate, target: 'wallet');

  /// Screens a whole message may ask for by name (_pureScreenTarget). The
  /// tab bar: ИИ, Чат, Защита, Счёт, Рынок, Меню; and a few windows. The
  /// commands are the ones the other routes already use for them.
  /// Each one: the text key of its name in replies, its English name and
  /// the commands that open it.
  static const _screenTargets = <String, (String, String, List<UICommand>)>{
    'market': (
      'asstSurfaceMarket',
      'market',
      [UICommand(type: UICommandType.navigate, target: 'market')]
    ),
    'wallet': ('asstSurfaceAccount', 'wallet', [_toWallet]),
    'security': (
      'asstSurfaceProtection',
      'security center',
      [UICommand(type: UICommandType.navigate, target: 'security_center')]
    ),
    'chat': (
      'asstSurfaceChat',
      'chat',
      [UICommand(type: UICommandType.navigate, target: 'chat')]
    ),
    'settings': (
      'asstSurfaceMenu',
      'menu',
      [UICommand(type: UICommandType.navigate, target: 'settings')]
    ),
    'home': (
      'asstSurfaceHome',
      'home screen',
      [UICommand(type: UICommandType.navigate, target: 'ai')]
    ),
    'history': (
      'asstSurfaceHistory',
      'transaction history',
      [
        _toWallet,
        UICommand(type: UICommandType.openModal, target: 'wallet_history'),
      ]
    ),
    'addressBook': (
      'asstSurfaceAddressBook',
      'address book',
      [
        _toWallet,
        UICommand(type: UICommandType.openModal, target: 'wallet_address_book'),
      ]
    ),
    'aiCenter': (
      'asstSurfaceAiCenter',
      'AI Center',
      [UICommand(type: UICommandType.openModal, target: 'ai_control')]
    ),
    'policy': (
      'asstSurfacePolicy',
      'policy',
      [UICommand(type: UICommandType.openModal, target: 'policy_limits')]
    ),
  };

  static const _screenNamesRu = <String, String>{
    'рынок': 'market',
    'рынку': 'market',
    'биржу': 'market',
    'счёт': 'wallet',
    'счет': 'wallet',
    'кошелёк': 'wallet',
    'кошелек': 'wallet',
    'защиту': 'security',
    'защита': 'security',
    'безопасность': 'security',
    'центр безопасности': 'security',
    'чат': 'chat',
    'меню': 'settings',
    'главное меню': 'settings',
    'настройки': 'settings',
    'ии': 'home',
    'главную': 'home',
    'главная': 'home',
    'главный экран': 'home',
    'главную страницу': 'home',
    'историю': 'history',
    'история': 'history',
    'историю операций': 'history',
    'историю транзакций': 'history',
    'историю переводов': 'history',
    'адресную книгу': 'addressBook',
    'адресная книга': 'addressBook',
    'книгу адресов': 'addressBook',
    'контакты': 'addressBook',
    'ии центр': 'aiCenter',
    'ии-центр': 'aiCenter',
    'ai центр': 'aiCenter',
    'ai-центр': 'aiCenter',
    'аи центр': 'aiCenter',
    'центр ии': 'aiCenter',
    'центр ai': 'aiCenter',
    'политику': 'policy',
    'политика': 'policy',
  };

  static const _screenNamesEn = <String, String>{
    'market': 'market',
    'exchange': 'market',
    'wallet': 'wallet',
    'account': 'wallet',
    'security': 'security',
    'protection': 'security',
    'security center': 'security',
    'chat': 'chat',
    'menu': 'settings',
    'main menu': 'settings',
    'settings': 'settings',
    'home': 'home',
    'home screen': 'home',
    'ai tab': 'home',
    'history': 'history',
    'transaction history': 'history',
    'address book': 'addressBook',
    'contacts': 'addressBook',
    'ai center': 'aiCenter',
    'policy': 'policy',
  };

  static final _pureScreenRu = RegExp(
    r'^(?:(?:пожалуйста|ну|давай|а теперь)[,\s]+)?'
    r'(?:открой|откройте|покажи|покажите|перейди|перейдите|зайди|зайдите|'
    r'переключи|переключись|переключитесь)\s+'
    r'(?:(?:на|в|во|к)\s+)?(?:(?:вкладку|раздел|экран|страницу)\s+)?'
    r'(?:(?:мой|мою|моё|мое|мои)\s+)?'
    r'(.+?)(?:[,\s]+пожалуйста)?$',
  );

  static final _pureScreenEn = RegExp(
    r'^(?:please\s+)?(?:open|show|go to|switch to|navigate to)\s+'
    r'(?:the\s+)?(?:my\s+)?(.+?)(?:\s+please)?$',
  );

  /// The screen when the WHOLE message is "open <screen>" («открой рынок»,
  /// «перейди в чат», «зайди в мой счёт», "go to settings"), else null. A
  /// second sentence, a coin, an amount, «и купи…» or reported speech («он
  /// сказал перейди на рынок») make it something else.
  static String? _pureScreenTarget(String lower) {
    var text = lower.trim().replaceAll(RegExp(r'[.!?…]+$'), '').trim();
    if (text.isEmpty || RegExp(r'[.!?;:…]').hasMatch(text)) return null;
    text = text.replaceAll(RegExp(r'\s+'), ' ');
    final ru = _pureScreenRu.firstMatch(text);
    if (ru != null) return _screenNamesRu[ru.group(1)!.trim()];
    final en = _pureScreenEn.firstMatch(text);
    if (en != null) return _screenNamesEn[en.group(1)!.trim()];
    return null;
  }

  /// Opens the screen of a pure screen request (_pureScreenTarget), or says
  /// why it cannot: «Советник» opens nothing (D2), elsewhere the «Открытие
  /// окон» switch decides, as for every window the assistant opens.
  AssistantResponse? _screenRequestResponse(String text) {
    final key = _pureScreenTarget(text.toLowerCase());
    final target = key == null ? null : _screenTargets[key];
    if (target == null) return null;
    final settings = AiControlService.instance.settings;
    final mayOpen = settings.mode != AiMode.manual &&
        settings.allowedActions.contains(AiAction.openWindows);
    // The reply names the screen the way the user did.
    final lower = text.toLowerCase();
    final lang = _cannedReplyLang(text);
    final surface = switch (key) {
      'wallet' when lower.contains('кошел') =>
        _tr(lang, 'asstSurfaceWallet', 'wallet'),
      'security' when lower.contains('безопасн') =>
        _tr(lang, 'asstSurfaceSecurity', 'security center'),
      'settings'
          when lower.contains('настройк') || lower.contains('settings') =>
        _tr(lang, 'asstSurfaceSettings', 'settings'),
      _ => _tr(lang, target.$1, target.$2),
    };
    final msg = _surfaceOpenMessage(lang, surface: surface, mayOpen: mayOpen);
    final commands = mayOpen ? target.$3 : const <UICommand>[];
    if (commands.isNotEmpty) UICommandBus.instance.dispatchAll(commands);
    return AssistantResponse.info(msg, speechText: msg, commands: commands);
  }

  static final _secondPersonOpen = RegExp(
    '(^|[^а-яё])(откроешь|откроете|покажешь|покажете)([^а-яё]|\$)',
  );

  // ── Modal Open Fast-Path ──────────────────────────────────────────────────
  // Runs BEFORE IntentParser. Intercepts explicit "open send/swap" commands
  // and dispatches UICommands directly. Without this, IntentParser would
  // match 'отправ' → sendAsset (empty) → orchestrate → "не удалось создать".
  AssistantResponse? _modalOpenFastPath(String input, String lang) {
    final lower = input.toLowerCase();

    final hasOpenVerb = lower.contains('открой') ||
        lower.contains('открою') ||
        lower.contains('открыть') ||
        lower.contains('открыва') ||
        lower.contains('покажи') ||
        lower.contains('показать') ||
        lower.contains('запусти') ||
        lower.contains('запустить') ||
        _secondPersonOpen.hasMatch(lower) ||
        lower.contains('open') ||
        lower.contains('show') ||
        lower.contains('launch');

    if (!hasOpenVerb) return null;

    // "покажи историю переводов" is the history, not the send window.
    if (lower.contains('истори') || lower.contains('history')) return null;

    final wantsSend = lower.contains('отправ') ||
        lower.contains('перевод') ||
        lower.contains('send') ||
        lower.contains('transfer');
    final wantsSwap = lower.contains('обмен') ||
        lower.contains('свап') ||
        lower.contains('своп') ||
        lower.contains('swap') ||
        lower.contains('поменя');
    // Only the send and swap windows are handled here. Every other open
    // request ("покажи баланс", "открой рынок") goes on to its own rule,
    // so the Manual refusal below never answers it.
    if (!wantsSend && !wantsSwap) return null;

    // Manual mode cannot open execution modals
    if (AiControlService.instance.settings.mode == AiMode.manual) {
      return _manualExecutionBlockedResponse(lang);
    }

    // Window-open permission gate: respect the openWindows toggle.
    final canOpen = AiControlService.instance.settings.allowedActions
        .contains(AiAction.openWindows);
    if (!canOpen) {
      final msg = _tr(
          lang,
          _vk('asstOpenWindowsOff', 'asstOpenWindowsOffF'),
          'Opening windows is currently off in AI Center. Enable the '
          '"Open windows" permission to allow this.');
      return AssistantResponse.info(msg, speechText: msg);
    }

    if (wantsSend) {
      const modalCmd =
          UICommand(type: UICommandType.openModal, target: 'wallet_send');

      // AppShell._openModal handles tab switch + 220ms delay internally
      UICommandBus.instance.dispatch(modalCmd);

      // Short confirmation only — full tutorial is spoken by WalletSendModal._startGuideOnce()
      final sendMsg = _tr(lang, 'asstOpeningSend', 'Opening send.');
      return AssistantResponse.info(
        sendMsg,
        speechText: sendMsg,
        commands: const [modalCmd],
      );
    }

    if (wantsSwap) {
      const modalCmd =
          UICommand(type: UICommandType.openModal, target: 'wallet_swap');

      UICommandBus.instance.dispatch(modalCmd);

      // Short confirmation only — full tutorial is spoken by WalletSwapModal._startGuideOnce()
      final swapMsg = _tr(lang, 'asstOpeningSwap', 'Opening swap.');
      return AssistantResponse.info(
        swapMsg,
        speechText: swapMsg,
        commands: const [modalCmd],
      );
    }

    return null;
  }

  /// Resolve current price for a symbol from cache or live tickers.
  /// Returns null if symbol is not found anywhere.
  double? _findPriceForSymbol(String symbol) {
    final upper = symbol.toUpperCase();
    // 1. Try CoinGecko cache
    final markets = MarketDataService.instance.cachedMarkets;
    for (final a in markets) {
      if (a.symbol.toUpperCase() == upper && a.price > 0) return a.price;
    }
    // 2. Try live exchange tickers
    final live = MarketLiveEngine.instance;
    for (final exId in ExchangeRegistry.instance.availableExchanges) {
      final key = MarketLiveEngine.key(exId.name, '${upper}USDT');
      final ticker = live.latestByKey(key);
      if (ticker != null && ticker.lastPrice > 0) return ticker.lastPrice;
    }
    return null;
  }

  Future<AssistantResponse?> _fastPathCommand(
    String input,
    String detectedLang,
    AssistantInputSource source,
  ) async {
    final lower = input.toLowerCase();

    // Language lock — resolved first so EVERY branch uses the correct language.
    // Script of the input ('ru' Cyrillic / 'en' Latin); tIn then answers in
    // the app language when it uses the same script (see replyLang).
    final effectiveLang = _cannedReplyLang(input);

    // Permission flags — read once; fresh on every call.
    final allowedActions = AiControlService.instance.settings.allowedActions;
    final currentMode = AiControlService.instance.settings.mode;
    final canOpenWindows = allowedActions.contains(AiAction.openWindows);
    final canCloseWindows = allowedActions.contains(AiAction.closeWindows);

    // Manual + execution-intent early exit — now uses locked effectiveLang.
    if (currentMode == AiMode.manual &&
        (lower.contains('send') ||
            lower.contains('swap') ||
            lower.contains('отправ') ||
            lower.contains('обмен'))) {
      return _manualExecutionBlockedResponse(effectiveLang);
    }

    AssistantResponse info(
      String message,
      List<UICommand> commands, {
      String? speech,
    }) {
      final effectiveCommands = commands.where((c) {
        if ((c.type == UICommandType.navigate ||
                c.type == UICommandType.openModal) &&
            !canOpenWindows) {
          return false;
        }
        if (c.type == UICommandType.dismiss && !canCloseWindows) return false;
        return true;
      }).toList();
      if (effectiveCommands.isNotEmpty) {
        UICommandBus.instance.dispatchAll(effectiveCommands);
      }
      return AssistantResponse.info(
        message,
        speechText: speech ?? message,
        commands: effectiveCommands,
      );
    }

    // ── Dismiss / close / go back ────────────────────────────────────────────
    // Guard 1: "убери 2 USDT" or "убери сумму" is a correction, not dismiss.
    // Guard 2: "убери TP" / "убери алерт" = market action — NEVER dismiss.
    final norm = MarketIntentNormalizer.instance;
    final hasUberi = lower.contains('убери') || lower.contains('убрать');
    final uberiIsDismiss = hasUberi &&
        !RegExp(r'[0-9]').hasMatch(lower) &&
        !lower.contains('сумм') &&
        !lower.contains('поставь') &&
        !lower.contains('замени') &&
        !_containsKnownToken(lower) &&
        !norm.isMarketCommand(lower); // ← 10B fix: market commands skip dismiss

    final isCloseIntent = lower.contains('закрой') ||
        lower.contains('закрыть') ||
        lower.contains('скрой') ||
        uberiIsDismiss ||
        lower.contains('спрячь') ||
        lower.contains('выйди') ||
        lower.contains('выйти') ||
        (lower.contains('назад') && lower.length < 25) ||
        lower.contains('close') ||
        lower.contains('dismiss') ||
        lower.contains('go back') ||
        lower.contains('hide');
    if (isCloseIntent && !norm.isMarketCommand(lower)) {
      if (!canCloseWindows) {
        final msg = _tr(
            effectiveLang,
            _vk('asstCloseWindowsOff', 'asstCloseWindowsOffF'),
            'I cannot close windows right now: "Close windows" is off in '
            'AI Center (always off in the Advisor mode).');
        return info(
          msg,
          const [],
          speech: msg,
        );
      }
      final msg =
          _tr(effectiveLang, _vk('asstClosed', 'asstClosedF'), 'Closed.');
      return info(
        msg,
        const [UICommand(type: UICommandType.dismiss)],
      );
    }

    // ── App capabilities: what can you do ───────────────────────────────────
    if (lower.contains('что ты умеешь') ||
        lower.contains('что умеешь') ||
        lower.contains('what can you do') ||
        lower.contains('what can you') ||
        lower.contains('твои возможности') ||
        lower.contains('какие команды') ||
        lower.contains('список команд') ||
        lower.contains('help me') ||
        (lower.contains('помог') && lower.contains('команд'))) {
      final mode = AiControlService.instance.settings.mode;
      final s = AiControlService.instance.settings;
      final daily = '\$${s.dailyLimit.toStringAsFixed(0)}';
      final String capText;
      switch (mode) {
        case AiMode.manual:
          // «Советник»: window permissions are off (_applyWindowPermissions);
          // the AI only explains and reads data.
          capText = _tr(
              effectiveLang,
              _vk('asstCapAdvisor', 'asstCapAdvisorF'),
              'I am in the Advisor mode: I only advise. I can tell '
              'you your balance, assets, address, history, market data and '
              'limits and explain what to do. I open no windows and '
              'prepare or run no operations, alerts or stop-losses. Choose '
              'Manual or Autonomous for me to act.');
          break;
        case AiMode.guarded:
          capText = _tr(
              effectiveLang,
              'asstCapManual',
              'I am in the Manual mode. I know your balance, assets, '
                  'limits and market. I open and fill the send, swap, receive '
                  'and exchange order windows, and can open Safe, Panic, EPK, '
                  'AI Center and policy limits. You always confirm, with the '
                  'button and your PIN.');
          break;
        case AiMode.fullAutonomy:
          capText = s.aiPinConfirm
              ? _tr(
                  effectiveLang,
                  'asstCapAutoPin',
                  'I am in the Autonomous mode. On your request I fill '
                      'in and carry out operations within the daily limit of '
                      '{daily}, the AI Mandate and EPK, with a card and your '
                      'PIN before each one. I know your balance, assets and '
                      'market and can open any screen.',
                  {'daily': daily})
              : _tr(
                  effectiveLang,
                  'asstCapAutoNoPin',
                  'I am in the Autonomous mode. On your request I fill '
                      'in and carry out operations within the daily limit of '
                      '{daily}, the AI Mandate and EPK, without the PIN, only '
                      'to trusted addresses, with a notification after each '
                      'one. I know your balance, assets and market and can '
                      'open any screen.',
                  {'daily': daily});
          break;
      }
      return info(capText, const []);
    }

    // ── Exchange / биржи fast path ──────────────────────────────────────────
    if (lower.contains('бирж') ||
        lower.contains('exchange') ||
        lower.contains('какие бирж') ||
        lower.contains('сколько бирж') ||
        lower.contains('which exchange') ||
        lower.contains('how many exchange') ||
        lower.contains('подключен')) {
      final reg = ExchangeRegistry.instance;
      final connected = <String>[];
      for (final id in reg.availableExchanges) {
        final svc = reg.serviceFor(id);
        if (svc.isConnected) connected.add(id.displayName);
      }
      final live = MarketLiveEngine.instance;
      final pairCount = live.pairCount;

      final text = connected.isEmpty
          ? _tr(effectiveLang, 'asstExchangesConnecting',
              'Exchanges are still connecting.')
          : _tr(
              effectiveLang,
              'asstExchangesPrices',
              'Prices come from: {exchanges}. Trading pairs live: {pairs}.',
              {'exchanges': connected.join(', '), 'pairs': pairCount});
      return info(text, const []);
    }

    // ── Market price query: from cache only, honest fallback ─────────────────
    final isPriceQuery = lower.contains('курс') ||
        lower.contains('цена') ||
        lower.contains('price') ||
        lower.contains('стоит') ||
        lower.contains('сколько стоит') ||
        lower.contains('how much is') ||
        lower.contains('what is the price');
    if (isPriceQuery) {
      final sym = _extractAssetSymbol(lower);
      final cachedMarkets = MarketDataService.instance.cachedMarkets;
      if (cachedMarkets.isNotEmpty && sym != null) {
        // Try exact symbol match first, then name match.
        // Never fall back to a random token — let 'not found' handle it.
        final bySymbol =
            cachedMarkets.where((a) => a.symbol.toUpperCase() == sym).toList();
        final matches = bySymbol.isNotEmpty
            ? bySymbol
            : cachedMarkets
                .where((a) => lower.contains(a.name.toLowerCase()))
                .toList();
        if (matches.isNotEmpty) {
          final asset = matches.first;
          final sign = asset.change24h >= 0 ? '+' : '';
          final priceStr = asset.price >= 1
              ? asset.price.toStringAsFixed(2)
              : asset.price.toStringAsFixed(4);
          final text = _tr(
              effectiveLang,
              'asstPriceLine',
              '{symbol}: {price}. 24h: {change24h}. 7d: {change7d}. '
                  'Status: {status}.',
              {
                'symbol': asset.symbol,
                'price': '\$$priceStr',
                'change24h': '$sign${asset.change24h.toStringAsFixed(2)}%',
                'change7d':
                    '${asset.change7d >= 0 ? '+' : ''}${asset.change7d.toStringAsFixed(2)}%',
                'status': _marketStatusLabel(effectiveLang, asset.status),
              });
          return info(
            text,
            const [],
            speech: text,
          );
        }
      }
      if (sym != null) {
        final noData = _tr(
            effectiveLang,
            'asstPriceNotCached',
            '{symbol} not found in current market cache. Open the market '
                'screen for live data.',
            {'symbol': sym});
        return info(
          noData,
          const [],
          speech: noData,
        );
      }
    }

    // ── Specific asset balance ───────────────────────────────────────────────
    // A bare "сколько" / "how much" is not a balance question: "Сколько
    // стоит Safe Scan?" and "How much does a revoke cost?" ask about a price.
    final specificSym = _extractAssetSymbol(lower);
    final asksCost = lower.contains('стоит') ||
        lower.contains('стоимост') ||
        lower.contains('цена') ||
        lower.contains('цену') ||
        lower.contains('комисси') ||
        lower.contains('платн') ||
        lower.contains('cost') ||
        lower.contains('price') ||
        lower.contains('fee');
    final asksAmountOfAsset = (lower.contains('сколько') ||
            lower.contains('how much') ||
            lower.contains('how many')) &&
        specificSym != null &&
        !asksCost;
    final isBalanceQuery = lower.contains('баланс') ||
        lower.contains('balance') ||
        _asksWhatIsOnAccount(lower) ||
        lower.contains('сколько у меня') ||
        lower.contains('сколько у нас') ||
        lower.contains('сколько денег') ||
        lower.contains('сколько средств') ||
        lower.contains('мои актив') ||
        lower.contains('мои монет') ||
        lower.contains('how much money') ||
        lower.contains('what do i have') ||
        (lower.contains('how much') && lower.contains('do i have')) ||
        asksAmountOfAsset;
    if (isBalanceQuery && !lower.contains('истор')) {
      final answer = await _holdingsBalanceAnswer(input, symbol: specificSym);
      if (answer != null) return answer;
    }
    if (isBalanceQuery && specificSym != null && !lower.contains('истор')) {
      final portfolio = VaultPortfolioListener.instance.summary;
      if (portfolio != null && portfolio.allAssets.isNotEmpty) {
        // Sum balance across ALL entries with the same symbol (multi-chain support).
        // This avoids firstOrNull picking a zero-balance entry when another chain has funds.
        final matchingAssets = portfolio.allAssets
            .where((a) => a.symbol.toUpperCase() == specificSym)
            .toList();
        final String balText;
        if (matchingAssets.isNotEmpty) {
          final totalBal =
              matchingAssets.fold(0.0, (sum, a) => sum + a.balance);
          final totalUsd =
              matchingAssets.fold(0.0, (sum, a) => sum + a.valueUsd);
          final balStr = totalBal >= 1
              ? totalBal.toStringAsFixed(4)
              : totalBal.toStringAsFixed(6);
          final usdStr = totalUsd.toStringAsFixed(2);
          balText = _tr(effectiveLang, 'asstYouHaveAsset',
              'You have {symbol}: {amount} (≈{usd}).', {
            'symbol': specificSym,
            'amount': balStr,
            'usd': '\$$usdStr',
          });
        } else {
          balText = _tr(effectiveLang, 'asstAssetNotInWallet',
              '{symbol} is not found in your wallet.', {'symbol': specificSym});
        }
        // Voice-only: respond verbally without opening wallet.
        // Wallet opens only when the user explicitly says "open wallet" / "открой кошелёк".
        return info(
          balText,
          const [],
          speech: balText,
        );
      }
    }

    // ── Total balance (no specific asset mentioned) ──────────────────────────
    if (isBalanceQuery && specificSym == null && !lower.contains('истор')) {
      final portfolio = VaultPortfolioListener.instance.summary;
      final String balanceText;
      if (portfolio != null && portfolio.allAssets.isNotEmpty) {
        final total = portfolio.totalBalanceUsd;
        // Only include assets with non-zero balance in voice report.
        final nonZeroAssets = portfolio.allAssets
            .where((a) => a.balance > 0 && a.valueUsd > 0)
            .toList();
        if (total <= 0 || nonZeroAssets.isEmpty) {
          balanceText = _tr(
              effectiveLang,
              'asstTotalBalanceEmpty',
              'Total wallet balance: {total}. No assets with positive balance '
                  'found.',
              {'total': '\$0.00'});
        } else {
          final topStr = nonZeroAssets.take(3).map((a) {
            final bal = a.balance >= 1
                ? a.balance.toStringAsFixed(2)
                : a.balance.toStringAsFixed(4);
            return '${a.symbol}\u00a0$bal';
          }).join(', ');
          balanceText = _tr(effectiveLang, 'asstTotalBalanceAssets',
              'Total wallet balance: {total}. Assets: {assets}.', {
            'total': '\$${total.toStringAsFixed(2)}',
            'assets': topStr,
          });
        }
        // Voice-only: respond verbally without opening wallet.
        // Wallet opens only when the user explicitly says "open wallet" / "открой кошелёк".
        return info(
          balanceText,
          const [],
          speech: balanceText,
        );
      }
    }

    // в•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђ
    // STRICT NAVIGATION GATE
    // Rule: AI opens screens/modals ONLY when the user explicitly says an open
    // or show verb PLUS a target screen name. Informational queries (balance,
    // history, prices, risks, market data) are answered verbally with NO UI
    // side-effects. This prevents ghost windows from appearing mid-conversation.
    // в•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђв•ђ

    // Explicit open verbs (RU + EN)
    final hasOpenVerb = lower.contains('открой') ||
        lower.contains('открыть') ||
        lower.contains('покажи') ||
        lower.contains('показать') ||
        _secondPersonOpen.hasMatch(lower) ||
        lower.contains('перейди') ||
        lower.contains('перейти') ||
        lower.contains('запусти') ||
        lower.contains('запустить') ||
        lower.contains('open') ||
        lower.contains('show') ||
        lower.contains('go to') ||
        lower.contains('launch') ||
        lower.contains('navigate');

    // ── Wallet & sub-screens ─────────────────────────────────────────────────
    if (hasOpenVerb && (lower.contains('кошел') || lower.contains('wallet'))) {
      // History
      if (lower.contains('истори') || lower.contains('history')) {
        return info(
          _surfaceOpenMessage(effectiveLang,
              surface: _tr(
                  effectiveLang, 'asstSurfaceHistory', 'transaction history')),
          const [
            UICommand(type: UICommandType.navigate, target: 'wallet'),
            UICommand(type: UICommandType.openModal, target: 'wallet_history'),
          ],
        );
      }
      // Address book
      if (lower.contains('адресн') ||
          lower.contains('address book') ||
          lower.contains('contacts') ||
          lower.contains('контакт')) {
        return info(
          _surfaceOpenMessage(effectiveLang,
              surface:
                  _tr(effectiveLang, 'asstSurfaceAddressBook', 'address book')),
          const [
            UICommand(type: UICommandType.navigate, target: 'wallet'),
            UICommand(
                type: UICommandType.openModal, target: 'wallet_address_book'),
          ],
        );
      }
      // Wallet settings
      if (lower.contains('настройк') || lower.contains('settings')) {
        return info(
          _surfaceOpenMessage(effectiveLang,
              surface: _tr(effectiveLang, 'asstSurfaceWalletSettings',
                  'wallet settings')),
          const [
            UICommand(type: UICommandType.navigate, target: 'wallet'),
            UICommand(type: UICommandType.openModal, target: 'wallet_settings'),
          ],
        );
      }
      // Send modal
      if (lower.contains('отправ') ||
          lower.contains('send') ||
          lower.contains('перевод') ||
          lower.contains('transfer')) {
        return info(
          _surfaceOpenMessage(effectiveLang,
              surface: _tr(effectiveLang, 'asstSurfaceSendForm', 'send form')),
          const [
            UICommand(type: UICommandType.navigate, target: 'wallet'),
            UICommand(type: UICommandType.openModal, target: 'wallet_send'),
          ],
        );
      }
      // Swap modal
      if (lower.contains('обмен') ||
          lower.contains('swap') ||
          lower.contains('поменя') ||
          lower.contains('обменя')) {
        return info(
          _surfaceOpenMessage(effectiveLang,
              surface: _tr(effectiveLang, 'asstSurfaceSwapForm', 'swap form')),
          const [
            UICommand(type: UICommandType.navigate, target: 'wallet'),
            UICommand(type: UICommandType.openModal, target: 'wallet_swap'),
          ],
        );
      }
      // Receive modal
      if (lower.contains('получ') ||
          lower.contains('receive') ||
          lower.contains('адрес') ||
          lower.contains('address')) {
        return info(
          _surfaceOpenMessage(effectiveLang,
              surface:
                  _tr(effectiveLang, 'asstSurfaceReceive', 'receive address')),
          const [
            UICommand(type: UICommandType.navigate, target: 'wallet'),
            UICommand(type: UICommandType.openModal, target: 'wallet_receive'),
          ],
        );
      }
      // Plain wallet open
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceWallet', 'wallet')),
        const [UICommand(type: UICommandType.navigate, target: 'wallet')],
      );
    }

    // ── History standalone (e.g. "покажи историю") ───────────────────────────
    if (hasOpenVerb &&
        (lower.contains('истори') || lower.contains('history'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(
                effectiveLang, 'asstSurfaceHistory', 'transaction history')),
        const [
          UICommand(type: UICommandType.navigate, target: 'wallet'),
          UICommand(type: UICommandType.openModal, target: 'wallet_history'),
        ],
      );
    }

    // ── Address book standalone ──────────────────────────────────────────────
    if (hasOpenVerb &&
        (lower.contains('адресн') || lower.contains('address book'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface:
                _tr(effectiveLang, 'asstSurfaceAddressBook', 'address book')),
        const [
          UICommand(type: UICommandType.navigate, target: 'wallet'),
          UICommand(
              type: UICommandType.openModal, target: 'wallet_address_book'),
        ],
      );

      // ── Send standalone (e.g. «открой отправку», «открой send») ─────────────
    } else if (hasOpenVerb &&
        (lower.contains('отправ') ||
            lower.contains('send') ||
            lower.contains('перевод') ||
            lower.contains('transfer'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceSendForm', 'send form')),
        const [
          UICommand(type: UICommandType.navigate, target: 'wallet'),
          UICommand(type: UICommandType.openModal, target: 'wallet_send'),
        ],
      );

      // ── Swap standalone (e.g. «открой обмен», «открой swap») ────────────────
    } else if (hasOpenVerb &&
        (lower.contains('обмен') ||
            lower.contains('swap') ||
            lower.contains('поменя') ||
            lower.contains('обменя'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceSwapForm', 'swap form')),
        const [
          UICommand(type: UICommandType.navigate, target: 'wallet'),
          UICommand(type: UICommandType.openModal, target: 'wallet_swap'),
        ],
      );

      // ── Receive standalone (e.g. «открой получение», «покажи мой адрес») ────
    } else if (hasOpenVerb &&
        (lower.contains('получен') ||
            lower.contains('receive') ||
            lower.contains('принят'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface:
                _tr(effectiveLang, 'asstSurfaceReceive', 'receive address')),
        const [
          UICommand(type: UICommandType.navigate, target: 'wallet'),
          UICommand(type: UICommandType.openModal, target: 'wallet_receive'),
        ],
      );
    }

    // в”Ђв”Ђ Market в”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђ
    if (hasOpenVerb && (lower.contains('рынок') || lower.contains('market'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceMarket', 'market')),
        const [UICommand(type: UICommandType.navigate, target: 'market')],
      );
    }

    // ── Security center ──────────────────────────────────────────────────────
    if (hasOpenVerb &&
        (lower.contains('security') ||
            lower.contains('безопасност') ||
            lower.contains('центр безопасн'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface:
                _tr(effectiveLang, 'asstSurfaceSecurity', 'security center')),
        const [
          UICommand(type: UICommandType.navigate, target: 'security_center')
        ],
      );
    }

    // в”Ђв”Ђ Policy в”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђ
    if (hasOpenVerb &&
        (lower.contains('политик') ||
            lower.contains('policy') ||
            lower.contains('лимит'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfacePolicy', 'policy')),
        const [
          UICommand(type: UICommandType.openModal, target: 'policy_limits')
        ],
      );
    }

    // в”Ђв”Ђ AI center в”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђ
    if (hasOpenVerb &&
        (lower.contains('ai center') ||
            (lower.contains('центр') && lower.contains('ai')) ||
            lower.contains('ai контроль') ||
            lower.contains('ai control'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceAiCenter', 'AI Center')),
        const [UICommand(type: UICommandType.openModal, target: 'ai_control')],
      );
    }

    // в”Ђв”Ђ EPK в”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђ
    if (hasOpenVerb && lower.contains('epk')) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceEpk', 'EPK control')),
        const [UICommand(type: UICommandType.openModal, target: 'epk_control')],
      );
    }

    // в”Ђв”Ђ Audit в”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђв”Ђ
    if (hasOpenVerb && (lower.contains('аудит') || lower.contains('audit'))) {
      return info(
        _surfaceOpenMessage(effectiveLang,
            surface: _tr(effectiveLang, 'asstSurfaceAudit', 'audit')),
        const [
          UICommand(type: UICommandType.openModal, target: 'audit_history')
        ],
      );
    }

    // ── MARKET INTELLIGENCE ────────────────────────────────────────────────────
    // "что на рынке", "какие сигналы", "что посоветуешь", "анализ рынка"
    // Pulls live data from MarketScoutService and formats a briefing.
    if (_isMarketQuery(lower) &&
        ScreenContextService.instance.activeModal == null) {
      final markets = MarketDataService.instance.cachedMarkets;
      if (markets.isEmpty) {
        return info(
          _tr(effectiveLang, 'asstMarketDataLoading',
              'Market data is still loading. Data will appear shortly.'),
          const [],
          speech: _tr(effectiveLang, 'asstDataLoadingSpeech', 'Data loading.'),
        );
      }
      final aiSettings = AiControlService.instance.settings;
      final signals = MarketScoutService.instance
          .findTopOpportunities(markets, settings: aiSettings, topN: 5);
      final fullBriefing =
          _buildMarketBriefing(signals, effectiveLang, short: false);
      final voiceBriefing =
          _buildMarketBriefing(signals, effectiveLang, short: true);
      return info(
        fullBriefing,
        const [],
        speech: voiceBriefing,
      );
    }

    // Screen context — needed for focusedSymbol fallback in trade and market commands
    final ctx = ScreenContextService.instance;

    // ── TRADING COMMAND (buy/sell/swap specific asset) ───────────────────────
    // "купи BTC на 50 долларов", "продай ETH", "поменяй USDT на SOL"
    // "купи эту монету на 10$" (uses focusedSymbol from ScreenContextService)
    //
    // Phase 5D: mode-aware execution
    //   Manual    → analysis only (TradingPlan text, no UI action)
    //   Guarded   → open swap modal with prefill, user confirms
    //   Full Auto → open swap modal with prefill (safe first)
    // A story or question ("Я вчера купил BTC на 10$", "не знаю, стоит ли
    // купить BTC") never gets here: an exchange order in Full Autonomy
    // would be real.
    if (_isTradingCommand(lower)) {
      final explicitSymbol = _extractAssetSymbol(lower);
      // Fallback to focused token if user says "купи эту монету" / "buy this coin"
      final symbol = explicitSymbol ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol == null) {
        // No specific asset and not on token detail → market briefing
        final markets = MarketDataService.instance.cachedMarkets;
        if (markets.isEmpty) {
          final noData = _tr(effectiveLang, 'asstMarketDataLoadingRetry',
              'Market data is still loading. Please try again shortly.');
          return info(noData, const [], speech: noData);
        }
        final aiSettings = AiControlService.instance.settings;
        final signals = MarketScoutService.instance
            .findTopOpportunities(markets, settings: aiSettings, topN: 5);
        return info(
          _buildMarketBriefing(signals, effectiveLang, short: false),
          const [],
          speech: _buildMarketBriefing(signals, effectiveLang, short: true),
        );
      } else {
        final markets = MarketDataService.instance.cachedMarkets;
        final asset = markets.cast<MarketAsset?>().firstWhere(
              (a) => a!.symbol.toUpperCase() == symbol,
              orElse: () => null,
            );
        if (asset != null) {
          final sourceId = asset.sourceId.toLowerCase();
          if (sourceId == 'mexc' ||
              sourceId == 'binance' ||
              sourceId == 'gateio' ||
              sourceId == 'okx') {
            final parsedIntent = IntentParser.parse(input);
            final finalSymbol = parsedIntent.tokenSymbol ?? symbol;
            final finalAmount = parsedIntent.amount ?? _extractAmount(lower);
            final isQuantity = parsedIntent.isQuantity;
            final finalType = parsedIntent.type != IntentType.unknown
                ? parsedIntent.type
                : (_extractTradingDirection(lower) == TradingDirection.sell
                    ? IntentType.sellAsset
                    : IntentType.buyAsset);

            final intent = IntentData(
              type: finalType,
              tokenSymbol: finalSymbol,
              amount: finalAmount,
              isQuantity: isQuantity,
              rawInput: input,
            );
            return await _handleCexTradeIntent(intent, source, effectiveLang);
          }

          final direction = _extractTradingDirection(lower);
          // A buy or a sell of a wallet (non-exchange) coin: the same rules
          // for voice, market chat and general chat (prepare in «Ручной»,
          // the gate in «Автономный», advice in «Советник»).
          if (direction != TradingDirection.swap) {
            final parsed = IntentParser.parse(input);
            final tradeIntent = IntentData(
              type: direction == TradingDirection.sell
                  ? IntentType.sellAsset
                  : IntentType.buyAsset,
              tokenSymbol: symbol,
              amount: parsed.amount ?? _extractAmount(lower),
              isQuantity: parsed.isQuantity,
              rawInput: input,
            );
            return await _handleOnChainTradeIntent(
              tradeIntent,
              effectiveLang,
              source: source,
              asset: asset,
            );
          }

          final aiSettings = AiControlService.instance.settings;
          final plan = TradingPlanBuilder.build(
            asset: asset,
            direction: direction,
            settings: aiSettings,
          );
          final amount = _extractAmount(lower);

          final fullPlan =
              _buildTradingPlanBriefing(plan, effectiveLang, short: false);
          final voicePlan =
              _buildTradingPlanBriefing(plan, effectiveLang, short: true);

          if (currentMode == AiMode.manual) {
            return info(fullPlan + _advisorPlanNote(effectiveLang), const [],
                speech: voicePlan);
          }

          // «Автономный»: the prefilled swap window is the user's own and
          // checks no AI limit — never prepared around «AI Мандат», a
          // limit, EPK or the AI permissions (D6). It pays with USDT and
          // fills [amount] on that side (below), so that is its USD value —
          // when it can pick USDT on this network; otherwise it keeps its
          // own coin, which is checked too ([_swapWindowCheck]).
          SwapWindowLink.instance.revokeAiQuote();
          final buyAmount = amount != null && amount > 0 ? amount : null;
          final refusal = _aiWindowRefusal(
                kind: AiActionKind.onChainBuy,
                asset: null,
                target: symbol,
                valueUsd: buyAmount,
                source: source,
                lang: effectiveLang,
                preface: fullPlan,
              ) ??
              _swapWindowCheck(
                window: 'wallet_swap',
                opensWindow: true,
                namedFrom: 'USDT',
                amount: buyAmount,
                runsQuote: false,
                target: symbol,
                source: source,
                lang: effectiveLang,
                preface: fullPlan,
              );
          if (refusal != null) return refusal;

          // «Ручной» / «Автономный»: show plan + open swap modal with prefill
          final commands = <UICommand>[
            UICommand(
              type: UICommandType.showTradingPlan,
              payload: {'plan': plan},
            ),
            UICommand(
              type: UICommandType.openModal,
              target: direction == TradingDirection.swap
                  ? 'wallet_swap'
                  : (direction == TradingDirection.sell
                      ? 'wallet_sell'
                      : 'wallet_buy'),
            ),
          ];

          // Prefill source/target tokens
          if (direction == TradingDirection.sell) {
            commands.add(UICommand(
              type: UICommandType.selectToken,
              target: 'swap_from_token',
              payload: {'symbol': symbol},
            ));
            commands.add(const UICommand(
              type: UICommandType.selectToken,
              target: 'swap_to_token',
              payload: {'symbol': 'USDT'},
            ));
          } else {
            commands.add(const UICommand(
              type: UICommandType.selectToken,
              target: 'swap_from_token',
              payload: {'symbol': 'USDT'},
            ));
            commands.add(UICommand(
              type: UICommandType.selectToken,
              target: 'swap_to_token',
              payload: {'symbol': symbol},
            ));
          }

          if (amount != null && amount > 0) {
            final amountStr = amount >= 1
                ? amount.toStringAsFixed(2)
                : amount.toStringAsFixed(4);
            commands.add(UICommand(
              type: UICommandType.fillField,
              target: 'swap_amount',
              payload: {'value': amountStr},
            ));
          }

          final amountNote =
              amount != null ? ' \$${amount.toStringAsFixed(0)}' : '';
          final modeEmoji = currentMode == AiMode.guarded ? '🛡️' : '⚡';
          final openingForm = _tr(effectiveLang, 'asstOpeningFormConfirm',
              'Opening form. Confirm before execution.');
          final modeNote = '\n\n$modeEmoji $openingForm';
          final voiceSpeech = direction == TradingDirection.sell
              ? _tr(
                  effectiveLang,
                  'asstPreparingSellForm',
                  'Preparing sell {symbol}{amount}. Opening form.',
                  {'symbol': symbol, 'amount': amountNote})
              : _tr(
                  effectiveLang,
                  'asstPreparingBuyForm',
                  'Preparing buy {symbol}{amount}. Opening form.',
                  {'symbol': symbol, 'amount': amountNote});

          // Record buy/sell intent to market memory
          MarketMemoryService.instance.record(
            action: direction == TradingDirection.sell ? 'sell' : 'buy',
            symbol: symbol,
            source: 'voice',
            aiMode: currentMode.name,
            result: 'opened_form',
            amount: amount,
            priceThen: asset.price,
            rawInput: input,
          );
          return info(fullPlan + modeNote, commands, speech: voiceSpeech);
        } else {
          final notFound = _tr(effectiveLang, 'asstSymbolNotCached',
              '{symbol} not found in cache.', {'symbol': symbol});
          return info(notFound, const [], speech: notFound);
        }
      }
    }

    // ── PANIC / REVOKE ─────────────────────────────────────────────────────────
    // Guard: 'отправ'/'send' = send intent, NEVER panic (protects vs STT mis-transcription)
    final isPanicIntent = !lower.contains('отправ') &&
        !lower.contains('send') &&
        (lower.contains('panic') ||
            lower.contains('паник') ||
            lower.contains('revoke') ||
            // "отозв" now requires context — never a standalone trigger
            (lower.contains('отозв') &&
                (lower.contains('разрешен') ||
                    lower.contains('контракт') ||
                    lower.contains('апрув') ||
                    lower.contains('всё') ||
                    lower.contains('все') ||
                    lower.contains('все разрешения'))) ||
            lower.contains('экстренн') ||
            lower.contains('аварийн') ||
            (lower.contains('блокировк') &&
                (lower.contains('экстренн') ||
                    lower.contains('срочн') ||
                    lower.contains('аварийн'))) ||
            (lower.contains('срочно') &&
                (lower.contains('отозв') ||
                    lower.contains('разрешен') ||
                    lower.contains('всё') ||
                    lower.contains('все') ||
                    lower.contains('блокир'))));

    if (isPanicIntent) {
      // «Советник» opens nothing and starts no revoke (D2); the user's own
      // Panic (the «Защита» tab, a macro) works in every mode.
      if (currentMode == AiMode.manual) {
        return info(
          _tr(
              effectiveLang,
              _vk('asstAdvisorPanicRefusal', 'asstAdvisorPanicRefusalF'),
              'The "Advisor" mode is active: I do not start Panic '
              'myself. Open it in the Security tab, or choose "Manual".'),
          const [],
          speech: _tr(effectiveLang, 'asstAdvisorPanicRefusalSpeech',
              'Advisor mode: open Panic yourself.'),
        );
      }
      if (!canOpenWindows) {
        return info(
          _surfaceOpenMessage(effectiveLang, surface: 'Panic'),
          const [],
        );
      }
      return info(
        _surfaceOpenMessage(effectiveLang, surface: 'Panic'),
        const [UICommand(type: UICommandType.openModal, target: 'panic')],
      );
    }

    // ── SAFE / SCAN (scan approvals, check risks) ─────────────────────────────
    // Triggers: safe, сафе, scan, скан, сканирование, проверка разрешений/рисков
    // Does NOT include revoke/отозвать — those are Panic only.
    // Naming Safe Scan is not a request to run it ("что такое Safe Scan",
    // "Safe Scan нашёл риск"): it needs "запусти / открой / сделай скан",
    // "scan my wallet" or the bare command "скан" / "scan".
    final mentionsSafeScan = lower.contains('скан') ||
        lower.contains('scan') ||
        lower.contains('сафе') ||
        (lower.contains('safe') &&
            !lower.contains('panic') &&
            !lower.contains('паник'));
    final isSafeIntent =
        (mentionsSafeScan && _safeScanRunRequest.hasMatch(lower)) ||
            (lower.contains('провер') &&
                (lower.contains('разрешен') ||
                    lower.contains('риск') ||
                    lower.contains('контракт') ||
                    lower.contains('апрув') ||
                    lower.contains('безопас'))) ||
            (lower.contains('аудит') &&
                (lower.contains('безопас') ||
                    lower.contains('разрешен') ||
                    lower.contains('апрув')));

    if (isSafeIntent) {
      // «Советник» starts no scan and opens no window (D2). The refusal
      // follows the language of the message, like the other two routes.
      if (currentMode == AiMode.manual) {
        return _advisorScanRefusal(
            LanguageDetector.detect(lower) == 'ru' ? 'ru' : effectiveLang);
      }
      if (!canOpenWindows) {
        return info(
          _surfaceOpenMessage(effectiveLang, surface: 'Safe\u00a0Scan'),
          const [],
        );
      }
      return info(
        _surfaceOpenMessage(effectiveLang, surface: 'Safe\u00a0Scan'),
        const [UICommand(type: UICommandType.openModal, target: 'safe')],
      );
    }

    // ── MARKET COMMANDS: TP/SL, Watchlist, Alerts ─────────────────────────────
    // Deterministic fast-path for market-related voice/chat commands.
    // Uses ScreenContextService.focusedSymbol when user says "эту монету" / "this coin".
    // NEVER auto-trades. Always TriggerAction.notifyOnly.

    // --- Multi-action compound parser (10D) ---
    // "поставь TP 5%, SL 5%, алерт 10%" → all three in one go
    final multiActions = MarketMultiActionParser.instance.parse(lower);
    if (multiActions.length >= 2) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      final symbol =
          _extractAssetSymbol(lower) ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol == null) {
        final msg = _tr(effectiveLang, 'asstWhichCoin',
            'Which coin? Open a token detail or say the symbol.');
        return info(msg, const [], speech: msg);
      }
      final price = ctx.focusedSymbol?.toUpperCase() == symbol
          ? ctx.focusedPrice
          : _findPriceForSymbol(symbol);
      if (price == null || price <= 0) {
        final msg = _tr(effectiveLang, 'asstNoCurrentPrice',
            'Cannot determine current price of {symbol}.', {'symbol': symbol});
        return info(msg, const [], speech: msg);
      }

      final results = <String>[];
      for (final action in multiActions) {
        switch (action.type) {
          case MarketActionType.setTp:
            final pct = action.percent;
            if (pct != null && pct > 0 && pct <= 100) {
              AutomationEngine.instance.addTrigger(
                assetSymbol: symbol,
                type: TriggerType.takeProfit,
                requestedAction: TriggerAction.notifyOnly,
                thresholdPct: pct,
                entryPriceUsd: price,
                label: 'TP $symbol ${pct.toStringAsFixed(0)}% (voice)',
              );
              results.add('TP +${pct.toStringAsFixed(0)}%');
            }
            break;
          case MarketActionType.setSl:
            final pct = action.percent;
            if (pct != null && pct > 0 && pct <= 100) {
              AutomationEngine.instance.addTrigger(
                assetSymbol: symbol,
                type: TriggerType.stopLoss,
                requestedAction: TriggerAction.notifyOnly,
                thresholdPct: pct,
                entryPriceUsd: price,
                label: 'SL $symbol ${pct.toStringAsFixed(0)}% (voice)',
              );
              results.add('SL -${pct.toStringAsFixed(0)}%');
            }
            break;
          case MarketActionType.setAlert:
            final pct = action.percent;
            if (pct != null && pct > 0 && pct <= 100) {
              AutomationEngine.instance.addTrigger(
                assetSymbol: symbol,
                type: TriggerType.priceAbove,
                requestedAction: TriggerAction.notifyOnly,
                thresholdPct: pct,
                entryPriceUsd: price,
                label: 'Alert $symbol +${pct.toStringAsFixed(0)}% (voice)',
              );
              results.add(_tr(effectiveLang, 'asstMultiAlertSet',
                  'alert +{pct}%', {'pct': pct.toStringAsFixed(0)}));
            }
            break;
          case MarketActionType.addFavorite:
            final wl = WatchlistService.instance;
            wl.toggleSymbol(symbol);
            results.add(
                _tr(effectiveLang, 'asstMultiFavoriteAdded', '⭐ watchlist'));
            break;
          case MarketActionType.removeTp:
            AutomationEngine.instance.removeTriggersForSymbol(
                symbol, TriggerAction.notifyOnly,
                onlyType: TriggerType.takeProfit);
            results.add(_tr(effectiveLang, 'asstMultiTpRemoved', 'TP removed'));
            break;
          case MarketActionType.removeSl:
            AutomationEngine.instance.removeTriggersForSymbol(
                symbol, TriggerAction.notifyOnly,
                onlyType: TriggerType.stopLoss);
            results.add(_tr(effectiveLang, 'asstMultiSlRemoved', 'SL removed'));
            break;
          case MarketActionType.removeAlert:
            MarketPriceAlertService.instance.removeAllForSymbol(symbol);
            results.add(
                _tr(effectiveLang, 'asstMultiAlertRemoved', 'alert removed'));
            break;
          case MarketActionType.removeFavorite:
            final wl = WatchlistService.instance;
            if (wl.isFavoriteBySymbol(symbol)) wl.toggleSymbol(symbol);
            results.add(_tr(effectiveLang, 'asstMultiFavoriteRemoved',
                'removed from watchlist'));
            break;
        }
      }
      if (results.isNotEmpty) {
        MarketMemoryService.instance.record(
          action: 'multi',
          symbol: symbol,
          source: 'voice',
          aiMode: currentMode.name,
          result: 'confirmed',
          priceThen: price,
          rawInput: input,
        );
        final joined = results.join(', ');
        final msg = _tr(effectiveLang, 'asstMultiDone',
            'Done for {symbol}: {list}.', {'symbol': symbol, 'list': joined});
        return info(msg, const [], speech: msg);
      }
    }

    // --- TP/SL via voice/chat (10C: synonym dict + spoken numbers) ---
    // Understands: тейк / верхняя планка / take profit / stop loss / нижний предел
    // Numbers: "пять процентов" → 5.0 / "полтора" → 1.5
    final isTpSlCommand = norm.hasTpKeyword(lower) ||
        norm.hasSlKeyword(lower) ||
        // bare 'стоп' only counts as SL if paired with a number/percent
        (lower.contains('стоп') &&
            (lower.contains('%') || RegExp(r'\d').hasMatch(lower)));
    if (isTpSlCommand) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      // Determine TP or SL
      final isTp = norm.hasTpKeyword(lower);

      // Extract percent — numeric OR spoken ("пять процентов" → 5.0, "полтора" → 1.5)
      final pct = norm.parsePercent(lower);
      if (pct == null) {
        final noPercent = _tr(
            effectiveLang,
            'asstTpSlNoPercent',
            'Specify a percentage. Example: "set take profit 10%" or "stop '
                'loss five percent".');
        return info(noPercent, const [], speech: noPercent);
      }
      if (pct <= 0 || pct > 100) {
        final badPct = _tr(effectiveLang, 'asstTpSlBadPercent',
            'Percentage must be between 1 and 100.');
        return info(badPct, const [], speech: badPct);
      }

      // Resolve symbol — try explicit, then focused token
      final explicitSymbol = _extractAssetSymbol(lower);
      final symbol = explicitSymbol ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol == null) {
        final noSymbol = _tr(
            effectiveLang,
            'asstTpSlWhichCoin',
            'Which coin? Open a token detail or say the symbol. Example: '
                '"take profit BTC 10%".');
        return info(noSymbol, const [], speech: noSymbol);
      }

      // Get current price
      final price = ctx.focusedSymbol?.toUpperCase() == symbol
          ? ctx.focusedPrice
          : _findPriceForSymbol(symbol);
      if (price == null || price <= 0) {
        final noPrice = _tr(
            effectiveLang,
            'asstNoCurrentPriceOpenCard',
            'Cannot determine current price of {symbol}. Open the token '
                'detail.',
            {'symbol': symbol});
        return info(noPrice, const [], speech: noPrice);
      }

      // Create trigger via existing AutomationEngine
      final triggerType = isTp ? TriggerType.takeProfit : TriggerType.stopLoss;
      AutomationEngine.instance.addTrigger(
        assetSymbol: symbol,
        type: triggerType,
        requestedAction: TriggerAction.notifyOnly,
        thresholdPct: pct,
        entryPriceUsd: price,
        label:
            '${isTp ? "TP" : "SL"} $symbol ${pct.toStringAsFixed(0)}% (voice)',
      );

      final targetPrice =
          isTp ? price * (1 + pct / 100) : price * (1 - pct / 100);
      final fmtTarget = targetPrice < 1
          ? targetPrice.toStringAsFixed(6)
          : targetPrice.toStringAsFixed(2);

      final tpSlArgs = {
        'symbol': symbol,
        'pct': pct.toStringAsFixed(0),
        'price': '\$$fmtTarget',
      };
      final confirmMsg = isTp
          ? _tr(
              effectiveLang,
              'asstTpSet',
              '✅ Take Profit on {symbol}: +{pct}% → {price}. Will notify when '
                  'triggered.',
              tpSlArgs)
          : _tr(
              effectiveLang,
              'asstSlSet',
              '🛡 Stop Loss on {symbol}: -{pct}% → {price}. Will notify when '
                  'triggered.',
              tpSlArgs);
      // Record to market memory
      MarketMemoryService.instance.record(
        action: isTp ? 'tp' : 'sl',
        symbol: symbol,
        source: 'voice',
        aiMode: currentMode.name,
        result: 'confirmed',
        priceThen: price,
        rawInput: input,
      );
      return info(confirmMsg, const [], speech: confirmMsg);
    }

    // --- Watchlist via voice/chat (10C: synonym dict) ---
    // Understands: в избранное / звёздочку / добавь монету / следи за ней / add to watchlist etc.
    final isAddFav = norm.hasFavoriteKeyword(lower);
    final isRemoveFav = norm.hasRemoveFavoriteKeyword(lower);
    if (isAddFav || isRemoveFav) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      final explicitSymbol = _extractAssetSymbol(lower);
      final symbol = explicitSymbol ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol == null) {
        final noSymbol = _tr(effectiveLang, 'asstWhichCoin',
            'Which coin? Open a token detail or say the symbol.');
        return info(noSymbol, const [], speech: noSymbol);
      }

      final wl = WatchlistService.instance;
      final alreadyFav = wl.isFavoriteBySymbol(symbol);

      if (isAddFav) {
        if (alreadyFav) {
          final already = _tr(effectiveLang, 'asstFavAlready',
              '{symbol} is already in watchlist.', {'symbol': symbol});
          return info(already, const [], speech: already);
        }
        wl.toggleSymbol(symbol);
        MarketMemoryService.instance.record(
          action: 'favorite',
          symbol: symbol,
          source: 'voice',
          aiMode: currentMode.name,
          result: 'confirmed',
          rawInput: input,
        );
        final added = _tr(effectiveLang, 'asstFavAdded',
            '⭐ {symbol} added to watchlist.', {'symbol': symbol});
        return info(added, const [], speech: added);
      } else {
        if (!alreadyFav) {
          final notThere = _tr(effectiveLang, 'asstFavNotThere',
              '{symbol} is not in watchlist.', {'symbol': symbol});
          return info(notThere, const [], speech: notThere);
        }
        wl.toggleSymbol(symbol);
        MarketMemoryService.instance.record(
          action: 'favorite',
          symbol: symbol,
          source: 'voice',
          aiMode: currentMode.name,
          result: 'confirmed',
          rawInput: input,
        );
        final removed = _tr(effectiveLang, 'asstFavRemoved',
            '{symbol} removed from watchlist.', {'symbol': symbol});
        return info(removed, const [], speech: removed);
      }
    }

    // --- Remove TP/SL via voice/chat (10F: modify/remove) ---
    if (norm.hasRemoveTpKeyword(lower)) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      final symbol =
          _extractAssetSymbol(lower) ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol != null) {
        AutomationEngine.instance.removeTriggersForSymbol(
            symbol, TriggerAction.notifyOnly,
            onlyType: TriggerType.takeProfit);
        final msg = _tr(effectiveLang, 'asstTpRemoved',
            'Take profit for {symbol} removed.', {'symbol': symbol});
        return info(msg, const [], speech: msg);
      }
      final msg = _tr(effectiveLang, 'asstTpRemoveWhich',
          "Which coin's take profit should I remove?");
      return info(msg, const [], speech: msg);
    }

    if (norm.hasRemoveSlKeyword(lower)) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      final symbol =
          _extractAssetSymbol(lower) ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol != null) {
        AutomationEngine.instance.removeTriggersForSymbol(
            symbol, TriggerAction.notifyOnly,
            onlyType: TriggerType.stopLoss);
        final msg = _tr(effectiveLang, 'asstSlRemoved',
            'Stop loss for {symbol} removed.', {'symbol': symbol});
        return info(msg, const [], speech: msg);
      }
      final msg = _tr(effectiveLang, 'asstSlRemoveWhich',
          "Which coin's stop loss should I remove?");
      return info(msg, const [], speech: msg);
    }

    // --- Price alert via voice/chat (10C: synonym dict + spoken numbers) ---
    // Understands: алерт / колокольчик / маякни / notify me / when it jumps / etc.

    // Remove alert first
    if (norm.hasRemoveAlertKeyword(lower)) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      final symbol =
          _extractAssetSymbol(lower) ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol != null) {
        MarketPriceAlertService.instance.removeAllForSymbol(symbol);
        final msg = _tr(effectiveLang, 'asstAlertRemoved',
            'Alert for {symbol} removed.', {'symbol': symbol});
        return info(msg, const [], speech: msg);
      }
      final msg = _tr(effectiveLang, 'asstAlertRemoveWhich',
          "Which coin's alert should I remove?");
      return info(msg, const [], speech: msg);
    }

    final isAlertCommand = norm.hasAlertKeyword(lower);
    if (isAlertCommand && !isTpSlCommand) {
      if (currentMode == AiMode.manual) {
        return _advisorMarketRefusal(effectiveLang);
      }
      final explicitSymbol = _extractAssetSymbol(lower);
      final symbol = explicitSymbol ?? ctx.focusedSymbol?.toUpperCase();
      if (symbol == null) {
        final noSymbol = _tr(effectiveLang, 'asstWhichCoin',
            'Which coin? Open a token detail or say the symbol.');
        return info(noSymbol, const [], speech: noSymbol);
      }

      // Extract % — numeric OR spoken ("десять процентов" → 10.0)
      final pct = norm.parsePercent(lower);
      if (pct != null && pct > 0 && pct <= 100) {
        final price = ctx.focusedSymbol?.toUpperCase() == symbol
            ? ctx.focusedPrice
            : _findPriceForSymbol(symbol);
        if (price != null && price > 0) {
          // Default: alert on rise (take profit style)
          AutomationEngine.instance.addTrigger(
            assetSymbol: symbol,
            type: TriggerType.priceAbove,
            requestedAction: TriggerAction.notifyOnly,
            thresholdPct: pct,
            entryPriceUsd: price,
            label: 'Alert $symbol +${pct.toStringAsFixed(0)}% (voice)',
          );
          final target = price * (1 + pct / 100);
          final fmtTarget = target < 1
              ? target.toStringAsFixed(6)
              : target.toStringAsFixed(2);
          final msg = _tr(effectiveLang, 'asstAlertPctSet',
              '🔔 Alert: {symbol} +{pct}% → {price}. Will notify.', {
            'symbol': symbol,
            'pct': pct.toStringAsFixed(0),
            'price': '\$$fmtTarget',
          });
          MarketMemoryService.instance.record(
            action: 'alert',
            symbol: symbol,
            source: 'voice',
            aiMode: currentMode.name,
            result: 'confirmed',
            priceThen: price,
            rawInput: input,
          );
          return info(msg, const [], speech: msg);
        }
      }

      // Try absolute price: "алерт BTC 70000"
      final priceMatch = RegExp(r'(\d+(?:[.,]\d+)?)')
          .firstMatch(lower.replaceAll(RegExp(r'[a-zA-Z]+'), ' ').trim());
      if (priceMatch != null) {
        final targetPrice =
            double.tryParse(priceMatch.group(1)!.replaceAll(',', '.')) ?? 0;
        if (targetPrice > 0) {
          final currentPrice = ctx.focusedSymbol?.toUpperCase() == symbol
              ? ctx.focusedPrice
              : _findPriceForSymbol(symbol);
          final isAbove = currentPrice == null || targetPrice >= currentPrice;
          AutomationEngine.instance.addTrigger(
            assetSymbol: symbol,
            type: isAbove ? TriggerType.priceAbove : TriggerType.priceBelow,
            requestedAction: TriggerAction.notifyOnly,
            thresholdUsd: targetPrice,
            label:
                'Alert $symbol ${isAbove ? "≥" : "≤"}\$${targetPrice.toStringAsFixed(2)} (voice)',
          );
          final msg = _tr(effectiveLang, 'asstAlertPriceSet',
              '🔔 Alert: {symbol} {cmp} {price}. Will notify.', {
            'symbol': symbol,
            'cmp': isAbove ? '≥' : '≤',
            'price': '\$${targetPrice.toStringAsFixed(2)}',
          });
          MarketMemoryService.instance.record(
            action: 'alert',
            symbol: symbol,
            source: 'voice',
            aiMode: currentMode.name,
            result: 'confirmed',
            priceThen: currentPrice,
            rawInput: input,
          );
          return info(msg, const [], speech: msg);
        }
      }

      // No valid target
      final hint = _tr(
          effectiveLang,
          'asstAlertNoTarget',
          'Specify a price or percentage. Example: "alert +10%" or "alert BTC '
              '70000".');
      return info(hint, const [], speech: hint);
    }

    // --- Show active alerts ---
    // "покажи мои алерты", "мои триггеры", "show my alerts"
    final isShowAlerts = lower.contains('мои алерт') ||
        lower.contains('мои тригг') ||
        lower.contains('покажи алерт') ||
        lower.contains('покажи тригг') ||
        lower.contains('show alert') ||
        lower.contains('show trigger') ||
        lower.contains('my alert') ||
        lower.contains('my trigger') ||
        lower.contains('list alert') ||
        lower.contains('list trigger');
    if (isShowAlerts) {
      final triggers = AutomationEngine.instance.triggers;
      if (triggers.isEmpty) {
        final empty =
            _tr(effectiveLang, 'asstNoActiveAlerts', 'No active alerts.');
        return info(empty, const [], speech: empty);
      }
      final buf = StringBuffer();
      buf.writeln(_tr(effectiveLang, 'asstActiveAlertsHeader',
          '📋 Active alerts ({count}):', {'count': triggers.length}));
      for (final t in triggers) {
        buf.writeln('• ${t.label} — ${t.conditionDescription}');
      }
      final voiceSummary = _tr(effectiveLang, 'asstActiveAlertsSpeech',
          '{count} active alerts.', {'count': triggers.length});
      return info(buf.toString(), const [], speech: voiceSummary);
    }

    // --- Show market history ---
    // "что я делал", "мои действия", "покажи историю", "market history"
    final isShowHistory = lower.contains('что я делал') ||
        lower.contains('мои действ') ||
        lower.contains('покажи истори') ||
        lower.contains('рыночная истори') ||
        lower.contains('market history') ||
        lower.contains('my actions') ||
        lower.contains('what did i do') ||
        lower.contains('recent commands');
    if (isShowHistory) {
      final summary = await MarketMemoryService.instance.todaySummary(
        lang: effectiveLang,
      );
      final recent = await MarketMemoryService.instance.recent(limit: 10);
      if (recent.isEmpty) {
        return info(summary, const [], speech: summary);
      }
      final buf = StringBuffer();
      buf.writeln(summary);
      buf.writeln();
      for (final e in recent) {
        buf.writeln('• ${e.summary}');
      }
      return info(buf.toString(), const [], speech: summary);
    }

    return null;
  }

  /// A request to run or open Safe Scan (used only together with a Safe Scan
  /// word): an action verb, "scan my wallet", or the bare word "скан".
  static final _safeScanRunRequest = RegExp(
    '(^|[^а-яё])(запусти|запустить|запускай|открой|открыть|сделай|сделать|'
    'проведи|провести|начни|начать|покажи|показать|включи|проверь|'
    'просканируй|просканировать|отсканируй|сканируй|сканировать)'
    '([^а-яё]|\$)|'
    r'(^|[^a-z])(run|start|open|launch|show|perform|begin)([^a-z]|$)|'
    r'(^|[^a-z])scan\s+(my|the|this|wallet|approvals?|all|now|it)([^a-z]|$)|'
    r'^[\s.,!]*(safe\s*)?(scan|скан)[\s.,!]*$',
  );

  // ── Market Intelligence Helpers ──────────────────────────────────────────────

  /// Returns true if the user is asking about the market state, signals,
  /// recommendations, or analysis — NOT a specific price query for a named asset.
  ///
  /// KEY RULE: "что купить / what to buy" without a specific asset symbol is a
  /// market RECOMMENDATION query (handled here by MarketScoutService).
  /// With a specific asset ("купи BTC") it is a trading COMMAND — handled by
  /// _isTradingCommand instead.
  static bool _isMarketQuery(String lower) {
    // Explicit market overview queries
    if (lower.contains('что на рынке') ||
        lower.contains('обзор рынк') ||
        lower.contains('market overview')) {
      return true;
    }

    // Signal / opportunity / recommendation queries
    if (lower.contains('сигнал') || lower.contains('signal')) {
      return true;
    }
    if (lower.contains('возможност') || lower.contains('opportunity')) {
      return true;
    }
    if (lower.contains('посоветуй') ||
        lower.contains('рекомендац') ||
        lower.contains('recommend') ||
        lower.contains('совет')) {
      return true;
    }

    // Analysis / strategy queries
    if (lower.contains('анализ рынк') || lower.contains('market analys')) {
      return true;
    }
    if (lower.contains('стратеги') || lower.contains('strategy')) return true;
    if (lower.contains('прогноз') || lower.contains('forecast')) return true;
    if (lower.contains('тренд') || lower.contains('trend')) return true;

    // "What should I buy/sell/invest" — only when no specific asset is named.
    // If the user says "what coin to buy" without naming one, it's a market briefing.
    // If they name an asset ("купи BTC"), _isTradingCommand will catch it first
    // because it is checked AFTER _isMarketQuery in _fastPathCommand.
    final hasBuySellKeyword = lower.contains('купить') ||
        lower.contains('buy') ||
        lower.contains('продать') ||
        lower.contains('sell') ||
        lower.contains('инвестировать') ||
        lower.contains('invest') ||
        lower.contains('вложить') ||
        lower.contains('вложить');
    final hasQuestionWord = lower.contains('что') ||
        lower.contains('какую') ||
        lower.contains('какой') ||
        lower.contains('what') ||
        lower.contains('which') ||
        lower.contains('какие') ||
        lower.contains('лучше') ||
        lower.contains('стоит') ||
        lower.contains('выгодно') ||
        lower.contains('сейчас');
    if (hasBuySellKeyword && hasQuestionWord) return true;

    return false;
  }

  /// Builds a market briefing from ranked signals.
  ///
  /// [short] = true: voice-friendly (~10 seconds speech).
  /// [short] = false: full chat message with prices, actions, thesis.
  static String _buildMarketBriefing(
    List<MarketOpportunity> signals,
    String lang, {
    bool short = false,
  }) {
    if (signals.isEmpty) {
      return _tr(lang, 'asstNoSignals',
          'No strong signals on the market right now. Recommend waiting.');
    }

    final buf = StringBuffer();

    if (short) {
      // Voice: compact, ~10 seconds
      buf.write('${_tr(lang, 'asstTopSignals', 'Top signals:')} ');
      for (int i = 0; i < signals.length; i++) {
        final s = signals[i];
        final sign = s.asset.change24h >= 0 ? '+' : '';
        buf.write(
            '${s.asset.symbol} $sign${s.asset.change24h.toStringAsFixed(1)}%. ');
      }
      final best = signals.first;
      buf.write(_tr(lang, 'asstBestSignal', 'Best: {symbol}, {action}.', {
        'symbol': best.asset.symbol,
        'action': best.action.toLowerCase(),
      }));
    } else {
      // Chat: full detail
      final header = _tr(
          lang,
          'asstBriefingHeader',
          '📊 **Market Overview — Top {count} Signals:**',
          {'count': signals.length});
      buf.writeln('$header\n');

      for (int i = 0; i < signals.length; i++) {
        final s = signals[i];
        final sign = s.asset.change24h >= 0 ? '+' : '';
        final price = s.asset.price >= 1
            ? '\$${s.asset.price.toStringAsFixed(2)}'
            : '\$${s.asset.price.toStringAsFixed(4)}';

        // Source label: 📡 = exchange (with name), 🌐 = CoinGecko
        final isExchangeOnly = s.asset.id.isEmpty || s.asset.rank == 0;
        final String sourceTag;
        if (isExchangeOnly) {
          final exchanges =
              ExchangeRegistry.instance.exchangesFor(s.asset.symbol);
          sourceTag =
              exchanges.isNotEmpty ? ' 📡 ${exchanges.join(", ")}' : ' 📡';
        } else {
          sourceTag = ' 🌐';
        }

        final change = _tr(lang, 'asstChange24h', '{change}% 24h',
            {'change': '$sign${s.asset.change24h.toStringAsFixed(2)}'});
        buf.writeln(
            '**${i + 1}. ${s.asset.symbol}**$sourceTag — $price ($change)');
        buf.writeln('   ${s.action}');
        buf.writeln('   ${s.thesis}');

        // Confidence + liquidity tier
        final confPct = (s.confidence * 100).toInt();
        final confBar = _confidenceBar(s.confidence);
        final liqLabel = switch (s.liquidityTier) {
          LiquidityTier.high => _tr(lang, 'asstLiquidityHigh', '🟢 High'),
          LiquidityTier.medium => _tr(lang, 'asstLiquidityMedium', '🟡 Medium'),
          LiquidityTier.low => _tr(lang, 'asstLiquidityLow', '🔴 Low'),
        };
        final confidence = _tr(lang, 'asstConfidenceLiquidity',
            '{bar} confidence {pct}% · liquidity: {liquidity}', {
          'bar': confBar,
          'pct': confPct,
          'liquidity': liqLabel,
        });
        buf.writeln('   $confidence');

        if (!s.executableByAi && s.blockReason != null) {
          buf.writeln('   ⚠️ ${s.blockReason}');
        } else if (s.executableByAi) {
          buf.writeln(
              '   ✅ ${_tr(lang, 'asstReadyToExecute', 'Ready to execute')}');
        }
        buf.writeln();
      }

      // Mode capability summary
      final capNote = MarketScoutService.instance
          .buildModeCapabilityNote(AiControlService.instance.settings);
      buf.writeln('🤖 $capNote');

      // Exchange connection context
      final reg = ExchangeRegistry.instance;
      final connectedExchanges = reg.availableExchanges
          .where((id) => reg.serviceFor(id).isConnected)
          .map((id) =>
              _tr(lang, 'asstExchangePairs', '{exchange} ({count} pairs)', {
                'exchange': id.displayName,
                'count': reg.serviceFor(id).totalPairs,
              }))
          .join(', ');
      if (connectedExchanges.isNotEmpty) {
        buf.writeln();
        buf.writeln(_tr(
            lang,
            'asstBriefingData',
            '📡 Data: {exchanges} — real-time',
            {'exchanges': connectedExchanges}));
      }

      // New listings
      final newListings = reg.recentNewListings;
      if (newListings.isNotEmpty) {
        final names = newListings
            .take(5)
            .map((e) => '${e.ticker.baseAsset} (${e.exchange})')
            .join(', ');
        buf.writeln(_tr(lang, 'asstNewListings', '🆕 New listings: {names}',
            {'names': names}));
      }
    }

    return buf.toString().trim();
  }

  // ── Trading Command Helpers ───────────────────────────────────────────────

  /// Renders a visual confidence bar: ████░░░░░░ (filled vs empty).
  static String _confidenceBar(double confidence) {
    const total = 5;
    final filled = (confidence * total).round().clamp(0, total);
    return '█' * filled + '░' * (total - filled);
  }

  /// Trade imperatives as whole words: "купил" (a story) and "покупка" (a
  /// noun) are not "купи".
  static final _tradeImperativeRu = RegExp(
    '(^|[^а-яё])(купи|купите|покупай|покупайте|продай|продайте|продавай|'
    'обменяй|обменяйте|поменяй|поменяйте|вложи|вложите|инвестируй|'
    'инвестируйте)(?=[^а-яё]|\$)',
  );
  static final _tradeImperativeEn = RegExp(
    r'(^|[^a-z])(buy|sell|purchase|invest)(?=[^a-z]|$)',
  );

  /// Infinitives and "давай купим": a trade only in a request ("хочу купить
  /// BTC", "можешь купить BTC?", "давай купим BTC") or at the start of a
  /// sentence ("Купить BTC на 10$").
  static final _tradeInfinitive = RegExp(
    '(^|[^а-яё])(купить|продать|обменять|поменять|вложить|инвестировать|'
    'купим|продадим|обменяем|поменяем|вложим)(?=[^а-яё]|\$)',
  );
  static final _tradeInfinitiveStart = RegExp(
    '^(купить|продать|обменять|поменять|вложить|инвестировать)'
    '(?=[^а-яё]|\$)',
  );
  static final _wantsTo = RegExp(
    '(^|[^а-яё])(хочу|хотим|хотел|хотела|надо|нужно|давай|давайте)'
    '(?=[^а-яё]|\$)',
  );
  static final _negationBefore = RegExp(
    r"(^|[^а-яёa-z])(не|don't|dont|do not|never|not)\s*$",
  );

  static bool _hasUnnegated(RegExp rx, String lower) {
    for (final m in rx.allMatches(lower)) {
      final verbStart = m.start + (m.group(1)?.length ?? 0);
      if (!_negationBefore.hasMatch(lower.substring(0, verbStart))) {
        return true;
      }
    }
    return false;
  }

  /// Returns true if the user is giving a direct trading command
  /// (buy/sell/swap a specific asset), NOT a general market query.
  ///
  /// Never for a story or a question ("Я вчера купил BTC на 10$", "Не знаю,
  /// стоит ли купить BTC на 10$"): in Full Autonomy this branch can place a
  /// real exchange order. The verbs are whole words, so "купил" is not
  /// "купи".
  static bool _isTradingCommand(String lower) {
    if (IntentParser.isConversational(lower)) return false;
    if (_hasUnnegated(_tradeImperativeRu, lower) ||
        _hasUnnegated(_tradeImperativeEn, lower)) {
      return true;
    }
    if (!_hasUnnegated(_tradeInfinitive, lower)) return false;
    if (IntentParser.isActionRequest(lower) || _wantsTo.hasMatch(lower)) {
      return true;
    }
    return lower
        .split(RegExp(r'[!?;\n]+|\.(?!\d)'))
        .map(IntentParser.withoutLeadIns)
        .any(_tradeInfinitiveStart.hasMatch);
  }

  @visibleForTesting
  static bool isTradingCommandForTest(String text) =>
      _isTradingCommand(text.trim().toLowerCase());

  /// Any word about trading, even in a question ("Сколько BTC я могу
  /// купить?"): such a text is not a plain balance question.
  static bool _mentionsTrading(String lower) {
    // Direct buy commands
    if (lower.contains('купи') ||
        lower.contains('куплю') ||
        lower.contains('покупай') ||
        lower.contains('покупк')) {
      return true;
    }
    if (lower.contains('buy') || lower.contains('purchase')) return true;

    // Direct sell commands
    if (lower.contains('продай') ||
        lower.contains('продать') ||
        lower.contains('продаж')) {
      return true;
    }
    if (lower.contains('sell')) return true;

    // Swap / exchange commands (but not general "обмен" without asset)
    // These are already caught earlier in send/swap, but we handle them
    // more intelligently here with TradingPlan
    if (lower.contains('обменяй') || lower.contains('поменяй')) return true;

    // Investment commands
    if (lower.contains('вложи') || lower.contains('инвестир')) return true;
    if (lower.contains('invest')) return true;

    return false;
  }

  /// Derives the trading direction from user text.
  static TradingDirection _extractTradingDirection(String lower) {
    if (lower.contains('продай') ||
        lower.contains('продать') ||
        lower.contains('продаж') ||
        lower.contains('sell')) {
      return TradingDirection.sell;
    }
    if (lower.contains('обменяй') ||
        lower.contains('поменяй') ||
        lower.contains('swap') ||
        lower.contains('обмен')) {
      return TradingDirection.swap;
    }
    // Default to buy for "купи", "buy", "вложи", "invest"
    return TradingDirection.buy;
  }

  /// Extracts a USD amount from user text.
  /// Handles: "на 50 долларов", "$50", "50$", "100 usdt", "за 200"
  static double? _extractAmount(String lower) {
    return IntentParser.extractAmount(lower);
  }

  /// Builds a human-readable trading plan briefing.
  ///
  /// [short] = true: voice (~10s) — asset, direction, size, risk, execution status
  /// [short] = false: full chat with all plan details
  static String _buildTradingPlanBriefing(
    TradingPlan plan,
    String lang, {
    bool short = false,
  }) {
    final dirLabel = switch (plan.direction) {
      TradingDirection.buy => _tr(lang, 'asstPlanDirBuy', 'Buy'),
      TradingDirection.sell => _tr(lang, 'asstPlanDirSell', 'Sell'),
      TradingDirection.swap => _tr(lang, 'asstPlanDirSwap', 'Swap'),
      TradingDirection.swing => _tr(lang, 'asstPlanDirSwing', 'Swing Trade'),
    };

    final priceStr = plan.entryPrice >= 1
        ? '\$${plan.entryPrice.toStringAsFixed(2)}'
        : '\$${plan.entryPrice.toStringAsFixed(4)}';

    final riskLabel = switch (plan.riskLevel) {
      TradingRisk.low => _tr(lang, 'asstPlanRiskLow', 'Low'),
      TradingRisk.medium => _tr(lang, 'asstPlanRiskMedium', 'Medium'),
      TradingRisk.high => _tr(lang, 'asstPlanRiskHigh', 'High'),
      TradingRisk.excessive => _tr(lang, 'asstPlanRiskExcessive', 'Excessive'),
    };

    if (short) {
      final sizeStr = '\$${plan.suggestedSizeUsd.toStringAsFixed(0)}';
      final status = plan.executableByAi
          ? _tr(lang, 'asstPlanStatusReady', 'ready to execute')
          : _tr(lang, 'asstPlanStatusBlocked', 'blocked');
      return _tr(
          lang,
          'asstPlanShort',
          '{direction} {symbol}. Price {price}. Size {size}. Risk: {risk}. '
              'Status: {status}.',
          {
            'direction': dirLabel,
            'symbol': plan.asset.symbol,
            'price': priceStr,
            'size': sizeStr,
            'risk': riskLabel,
            'status': status,
          });
    }

    final buf = StringBuffer();
    buf.writeln(
        '${_tr(lang, 'asstPlanTitle', '📋 **Trading Plan: {direction} {symbol}**', {
          'direction': dirLabel,
          'symbol': plan.asset.symbol,
        })}\n');
    buf.writeln(_tr(
        lang,
        'asstPlanPriceZone',
        '**Price:** {price} | **Zone:** {zone}',
        {'price': priceStr, 'zone': plan.zone}));
    if (plan.targetPrice != null && plan.stopLossPrice != null) {
      final targetStr = plan.targetPrice! >= 1
          ? '\$${plan.targetPrice!.toStringAsFixed(2)}'
          : '\$${plan.targetPrice!.toStringAsFixed(4)}';
      final stopStr = plan.stopLossPrice! >= 1
          ? '\$${plan.stopLossPrice!.toStringAsFixed(2)}'
          : '\$${plan.stopLossPrice!.toStringAsFixed(4)}';
      buf.writeln(_tr(
          lang,
          'asstPlanTargetStop',
          '**Target:** {target} | **Stop:** {stop}',
          {'target': targetStr, 'stop': stopStr}));
    }
    buf.writeln(_tr(lang, 'asstPlanSize', '**Size:** {size} (max: {max})', {
      'size': '\$${plan.suggestedSizeUsd.toStringAsFixed(0)}',
      'max': '\$${plan.maxSizeUsd.toStringAsFixed(0)}',
    }));
    buf.writeln(_tr(lang, 'asstPlanRoute', '**Route:** {route}',
        {'route': plan.routeNote}));
    buf.writeln(_tr(lang, 'asstPlanRisk', '**Risk:** {risk} — {note}',
        {'risk': riskLabel, 'note': plan.riskNote}));
    buf.writeln(_tr(lang, 'asstPlanSlippage', '**Slippage:** ~{pct}%',
        {'pct': plan.estimatedSlippagePct.toStringAsFixed(2)}));
    buf.writeln();
    buf.writeln('💡 ${plan.thesis}');
    buf.writeln();
    if (plan.executableByAi) {
      buf.writeln(_tr(
          lang, 'asstPlanReady', '✅ **Ready to execute** in current mode.'));
    } else {
      buf.writeln(_tr(lang, 'asstPlanBlocked', '⛔ **Blocked:** {reason}', {
        'reason':
            plan.blockReason ?? _tr(lang, 'asstPlanSeeMandate', 'see mandate'),
      }));
    }

    return buf.toString();
  }

  List<UICommand> _fallbackUiCommandsForText(String input) =>
      UICommandResolver.fallbackUiCommandsForText(input);

  /// Helper: returns true if [text] contains any of the given [phrases].
  static bool _matchesAnyPhrase(String text, List<String> phrases) {
    return phrases.any((p) => text.contains(p));
  }

  /// Detect the optimal Voice Mode based on command traits
  AssistantToneMode _detectMode(String input, String actionName) {
    if ([
      'sendAsset',
      'revokeApproval',
      'scanApprovals',
      'showBalances',
      'showAddress',
      'swapAsset'
    ].contains(actionName)) {
      return AssistantToneMode.operator;
    }

    final lower = input.toLowerCase();
    final analystHints = [
      'курс',
      'цена',
      'рынок',
      'стратег',
      'bitcoin',
      'btc',
      'eth',
      'новости',
      'аналит',
      'доллар',
      'портфель',
      'price',
      'market'
    ];

    if (analystHints.any(lower.contains)) {
      return AssistantToneMode.analyst;
    }

    return AssistantToneMode.companion;
  }

  // ── Text chat question guard ──────────────────────────────────────────────

  /// A question opener, optionally after a filler ("а", "слушай,", "hey").
  static final _chatQuestionStart = RegExp(
    r'^((а|и|ну|слушай|скажи|скажите|guardian|гардиан|hey|ok|okay|so)[,\s]+)?'
    r'(что|чем|как|почему|отчего|зачем|когда|где|куда|откуда|кто|чей|'
    r'какой|какая|какое|какие|каким|какую|каких|сколько|'
    r'стоит ли|можно ли|нужно ли|надо ли|правда ли|есть ли|'
    r'расскажи|расскажите|объясни|объясните|поясни|поясните|подскажи|'
    r'what|why|how|when|where|who|whose|which|should i|is it|is there|'
    r'are there|do i|does|can i|could i|tell me|explain)'
    r'(?![a-zа-яё])',
  );

  /// A question: a "?" or a sentence that opens with a question word. Lead-ins
  /// that only look like one ("как обычно", "как договаривались", "что ж",
  /// "ну что") do not count.
  static bool _looksLikeChatQuestion(String lower) {
    if (lower.contains('?')) return true;
    return lower
        .split(RegExp(r'[.!?]+'))
        .map(IntentParser.withoutLeadIns)
        .any((part) => part.isNotEmpty && _chatQuestionStart.hasMatch(part));
  }

  /// A question or a story that does not ask for anything.
  static bool _isQuestionOrStory(String lower) =>
      _looksLikeChatQuestion(lower) || IntentParser.isConversational(lower);

  /// Text-chat twin of the voice rule (see `voiceConversationOnly` in
  /// [process]): a question ("Что такое Safe Scan?", "Сколько стоит
  /// отзыв?", "What is Safe Scan?") or a story ("Я вчера купил BTC на 10$")
  /// is conversation and goes to the LLM without opening windows or starting
  /// actions. An explicit request ("открой отправку", "покажи баланс", "купи
  /// BTC на 10$", "ты можешь открыть отправку?", "could you please open
  /// send?", "давай купим BTC на 10$?", "откроешь отправку?") and a balance
  /// question ("сколько у меня USDT?") keep their command routes.
  static bool _isChatConversationOnly(
    String input,
    AssistantInputSource source,
  ) {
    if (source != AssistantInputSource.generalChat &&
        source != AssistantInputSource.marketChat) {
      return false;
    }
    final lower = input.trim().toLowerCase();
    if (lower.isEmpty || !_isQuestionOrStory(lower)) return false;
    if (_isExplicitVoiceActionRequest(lower)) return false;
    if (_isExplicitBalanceReadQuestion(input)) return false;
    return true;
  }

  @visibleForTesting
  static bool isChatConversationOnlyForTest(
    String input, {
    AssistantInputSource source = AssistantInputSource.generalChat,
  }) =>
      _isChatConversationOnly(input, source);

  /// Gives a turn answered without the LLM (canned text, fast path, command
  /// route) to the LLM history, so a follow-up ("а почему?") keeps its
  /// context. LLM turns are recorded by [OpenAIChatService.solve] itself.
  void _rememberAnswer(String input, AssistantResponse response) {
    final answer = response.message.trim().isNotEmpty
        ? response.message
        : response.speechText;
    _openai.rememberTurn(user: input, assistant: answer);
  }

  Future<AssistantResponse> process(
    String input, {
    String? languageCode,
    required AssistantInputSource source,
  }) async {
    final turn = _TurnTrace();
    // The turn rides in the zone, so code deep in the pipeline can tell how
    // long this request has been running ([_tooLateToActUnasked]).
    final response = await runZoned(
      () => _processTurn(
        input,
        languageCode: languageCode,
        source: source,
        turn: turn,
      ),
      zoneValues: {_TurnTrace.zoneKey: turn},
    );
    if (!turn.askedLlm && source != AssistantInputSource.automated) {
      _rememberAnswer(input, response);
    }
    return response;
  }

  Future<AssistantResponse> _processTurn(
    String input, {
    String? languageCode,
    required AssistantInputSource source,
    required _TurnTrace turn,
    // The model has already read this turn ([_understandFirst]): [input] is
    // its plain command.
    bool understood = false,
  }) async {
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      // Nothing was said, so the app language.
      return AssistantResponse.error(LocalizationService.instance
          .t('asstInputEmpty', {'default': 'Input is empty.'}));
    }

    // 1. Dynamic Language Detection
    final detectedLang = languageCode ?? LanguageDetector.detect(trimmed);
    final lower = trimmed.toLowerCase();

    // An AI confirmation card is open: «да» = tap «Подтвердить» (the PIN
    // still follows), «нет» / «отмена» = cancel.
    final cardAnswer = _cardAnswerFor(lower, source);
    if (cardAnswer != null) {
      AiActionGate.instance.answerByVoice(cardAnswer);
      final msg = cardAnswer
          ? _tr(detectedLang, 'asstCardConfirmed',
              'Confirmed. Enter your PIN on the screen.')
          : _tr(detectedLang, 'asstCardCancelled',
              'Cancelled. Nothing was done.');
      return AssistantResponse.info(msg, speechText: msg);
    }

    // The answer to the one question asked last turn («USDT», «из BNB»).
    final followUp = await _answerFollowUp(trimmed,
        languageCode: languageCode, source: source, turn: turn);
    if (followUp != null) return followUp;

    // ── 0. Hard Greeting Fast-Path (Isolate "Hello" from Operational Context) ──
    // Strictly matching pure greetings to prevent LLM operational hallucinations.
    const pureGreetings = [
      'привет',
      'здравствуй',
      'здравствуйте',
      'hello',
      'hi',
      'добрый день',
      'доброе утро',
      'добрый вечер',
    ];

    // Whisper transcripts usually include punctuation (e.g. "Привет.").
    final normalizedGreeting =
        lower.replaceAll(RegExp(r'[^\w\sа-яА-Я]'), '').trim();

    // If the user says strictly just one of these words, we shortcut.
    if (pureGreetings.contains(normalizedGreeting)) {
      final hi = _tr(detectedLang, 'asstGreeting', 'Hi. How can I help?');
      return AssistantResponse.info(hi, speechText: hi);
    }

    // ── Personal Memory Layer ────────────────────────────────────────────────
    final memory = UserMemoryService.instance;

    // 1a. Learn command: "запомни: котлета = купить на весь USDT"
    final learnResult = _tryLearnCommand(lower, trimmed, detectedLang);
    if (learnResult != null) return learnResult;

    // 1b. Forget command: "забудь что такое котлета"
    final forgetResult = _tryForgetCommand(lower, trimmed, detectedLang);
    if (forgetResult != null) return forgetResult;

    // 1c. Memory query: "что ты обо мне помнишь?"
    if (_isMemoryQuery(lower)) {
      return AssistantResponse.info(memory.describeMemory(detectedLang));
    }

    // 1d. Macro intercept — deterministic, bypasses AI entirely
    final macro = memory.matchMacro(trimmed);
    if (macro != null) {
      return _executeMacro(macro, detectedLang, source: source);
    }

    // 1e. Vocabulary expansion — rewrite slang before the rest of the pipeline
    final expanded = memory.expandVocab(trimmed);
    final voiceConversationOnly = source == AssistantInputSource.voice &&
        !_isExplicitVoiceActionRequest(expanded);
    // Text chat gets the same guard for questions: "Что такое Safe Scan?"
    // must not open the scanner, "Сколько стоит Safe Scan?" must not read
    // out the balance. Explicit requests keep their command routes.
    final conversationOnly =
        voiceConversationOnly || _isChatConversationOnly(expanded, source);
    // -- Pipeline: mode/limits checks -> fast-path -> intent -> LLM --------

    if (_isModeStatusQuestion(expanded)) {
      return _modeContractResponse(detectedLang);
    }

    // Before the limits answer: "разрешённые адреса" contains "разрешен".
    final trustedAnswer = _trustedAddressesFastPath(
      expanded,
      detectedLang,
      conversationOnly: conversationOnly,
    );
    if (trustedAnswer != null) return trustedAnswer;

    if (_isLimitsStatusQuestion(expanded)) {
      return _limitsStatusResponse(detectedLang);
    }

    // «открой рынок», «перейди в чат», «зайди в мой счёт»: the whole message
    // is "open <screen>" and nothing else. It opens at once, in every source,
    // without waiting for the model.
    if (!conversationOnly) {
      final screen = _screenRequestResponse(expanded);
      if (screen != null) return screen;
    }

    // ── The model reads the whole message first (CommandUnderstanding) ──────
    // A transfer, a swap, a buy or a sell is taken as the model read it; any
    // other request comes back as one plain command and runs through the
    // rules below. No model (no key, no answer in time): the rules alone.
    final reading = understood
        ? null
        : await _understandFirst(expanded, detectedLang, source);
    if (reading != null) {
      final answer = reading.response;
      if (answer != null) return answer;
      final command = reading.command;
      if (command != null) {
        return _processTurn(command,
            languageCode: detectedLang,
            source: source,
            turn: turn,
            understood: true);
      }
      final trade = reading.trade;
      if (trade != null) {
        return _runTradeIntent(trade, source, detectedLang);
      }
    }
    final readIntent = reading?.intent;
    final modelRead = understood || reading != null;

    // ── Amount Fast-Path: intercept "вставь 5" when a modal is open ────────
    final amountFastResult = readIntent != null
        ? null
        : _tryAmountFastPath(
            lower,
            detectedLang,
            conversationOnly: conversationOnly,
          );
    if (amountFastResult != null) return amountFastResult;

    // ── Modal-open fast-path: intercept "открой отправку" BEFORE IntentParser ──
    // IntentParser would match 'отправ' → sendAsset (empty params) → orchestrate
    // would fail with "не удалось создать транзакцию". This fast-path dispatches
    // the actual UI commands and returns a friendly voice ack.
    if (!conversationOnly && readIntent == null) {
      final modalOpenFastPath = _modalOpenFastPath(expanded, detectedLang);
      if (modalOpenFastPath != null) return modalOpenFastPath;
    }

    // A voice balance question is read-only. Give the existing balance fast
    // path first refusal and, even if live portfolio data is unavailable,
    // never coerce the question through the buy/sell-only trade resolver.
    final isVoiceBalanceRead = source == AssistantInputSource.voice &&
        readIntent == null &&
        _isExplicitBalanceReadQuestion(expanded);
    if (isVoiceBalanceRead) {
      final balanceFastPath =
          await _fastPathCommand(expanded, detectedLang, source);
      if (balanceFastPath != null) return balanceFastPath;
    }


    // ── Primary OpenAI & Local Fallback voice/chat trade intent pipeline ──────
    // Never for a story or a question ("Я вчера купил BTC на 10$", "Не знаю,
    // стоит ли купить BTC на 10$"): the local fallback reads "купил" as
    // "купи", and in Full Autonomy an exchange order is real. Polite
    // requests ("можешь купить BTC на 10$?") are not questions here.
    final isVoiceOrChat = (source == AssistantInputSource.voice ||
            source == AssistantInputSource.marketChat) &&
        !conversationOnly &&
        !IntentParser.isConversational(expanded);
    // A transfer («переведи на мой адрес, мой LVS, $1») is no exchange
    // trade: the trade resolver read the contact's name as a coin and asked
    // which token to buy. It goes on to the send path below.
    // The model that read the whole message said it is no buy or sell.
    if (isVoiceOrChat &&
        !modelRead &&
        !isVoiceBalanceRead &&
        !_isTransferCommand(expanded)) {
      IntentData? resolvedTradeIntent;
      bool hasTradeIntent = false;

      // 1. Primary OpenAI Resolver
      final openaiResult =
          await _openai.solveTradeIntent(expanded, languageCode: detectedLang);
      if (openaiResult != null) {
        final typeStr = openaiResult['type'];
        final double confidence =
            (openaiResult['confidence'] ?? 0.0).toDouble();
        // "А можешь купить BTC на 10$?" names the coin and the amount: a
        // polite request, not a question about what the assistant can do.
        final politeTrade = typeStr == 'capabilityQuestion' &&
                IntentParser.isActionRequest(expanded)
            ? MarketVoiceBrain.parseTradeIntent(expanded)
            : null;
        if (politeTrade != null &&
            politeTrade.amount != null &&
            (politeTrade.tokenSymbol?.isNotEmpty ?? false)) {
          hasTradeIntent = true;
          resolvedTradeIntent = politeTrade;
        } else if (typeStr == 'capabilityQuestion' && confidence >= 0.6) {
          final msg = _canTradeAnswer(detectedLang);
          return AssistantResponse.info(msg, speechText: msg);
        }

        if (typeStr != 'unknown' &&
            typeStr != 'capabilityQuestion' &&
            confidence >= 0.6) {
          hasTradeIntent = true;
          final type = typeStr == 'sellAsset'
              ? IntentType.sellAsset
              : IntentType.buyAsset;
          final String? rawSymbol = openaiResult['tokenSymbol'];
          final double? amount = openaiResult['amount'] != null
              ? (openaiResult['amount'] as num).toDouble()
              : null;
          final bool isQuantity = openaiResult['isQuantity'] ?? false;

          // Resolve symbol. If it's null/implicit, fallback to screen context focusedSymbol
          String? symbol = rawSymbol;
          if (symbol == null ||
              symbol.isEmpty ||
              symbol.toLowerCase() == 'монету' ||
              symbol.toLowerCase() == 'this coin' ||
              symbol.toLowerCase() == 'it') {
            symbol = ScreenContextService.instance.focusedSymbol;
          }

          // If symbol is not null, verify if it is a known valid token.
          // If it's not a known token (like "blabla"), treat it as null/invalid.
          if (symbol != null && !MarketVoiceBrain.isValidToken(symbol)) {
            symbol = null;
          }

          resolvedTradeIntent = IntentData(
            type: type,
            rawInput: expanded,
            tokenSymbol: symbol,
            amount: amount,
            isQuantity: isQuantity,
          );
        }
      } else {
        // 2. Local fallback if OpenAI is offline, timed out, or failed
        final localIntent = MarketVoiceBrain.parseTradeIntent(expanded);
        if (localIntent != null) {
          hasTradeIntent = true;
          resolvedTradeIntent = localIntent;
        }
      }

      if (hasTradeIntent && resolvedTradeIntent != null) {
        return _runTradeIntent(resolvedTradeIntent, source, detectedLang);
      }
    }

    // The model's transfer or swap, else the rules' reading.
    final parsedIntent = readIntent ??
        await _dollarCoin(
            _resolveAddressBookRecipient(IntentParser.parse(expanded)));

    if (parsedIntent.type != IntentType.unknown &&
        (!conversationOnly || readIntent != null)) {
      if (parsedIntent.isExecutionIntent &&
          AiControlService.instance.settings.mode == AiMode.manual) {
        return _manualExecutionBlockedResponse(detectedLang);
      }

      // «Советник» starts no Safe Scan either (D2): «сканируй кошелёк» is
      // not an execution intent, but the controller would run the scan.
      if (parsedIntent.type == IntentType.scanApprovals &&
          AiControlService.instance.settings.mode == AiMode.manual) {
        return _advisorScanRefusal(detectedLang);
      }

      if (parsedIntent.type == IntentType.showBalances) {
        final answer = await _holdingsBalanceAnswer(expanded);
        if (answer != null) return answer;
      }
      final clarification = await _sendClarification(parsedIntent, expanded);
      if (clarification != null) return clarification;

      // A "go to screen" request while the AI may not open windows (always
      // so in Manual): say so instead of "Opening market." with nothing open.
      if (_navigationOnlyIntents.contains(parsedIntent.type) &&
          !AiControlService.instance.settings.allowedActions
              .contains(AiAction.openWindows)) {
        return _windowsBlockedResponse(detectedLang);
      }

      if (parsedIntent.type == IntentType.buyAsset ||
          parsedIntent.type == IntentType.sellAsset) {
        final symbol =
            parsedIntent.tokenSymbol ?? _extractAssetSymbol(expanded);
        final markets = MarketDataService.instance.cachedMarkets;
        final asset = markets.cast<MarketAsset?>().firstWhere(
              (a) => a!.symbol.toUpperCase() == symbol?.toUpperCase(),
              orElse: () => null,
            );
        final isCexAsset = asset != null &&
            const ['mexc', 'binance', 'gateio', 'okx']
                .contains(asset.sourceId.toLowerCase());

        if (isCexAsset) {
          return await _handleCexTradeIntent(
              parsedIntent, source, detectedLang);
        }
      }

      // ── Async swap branch: delegate to SwapVoiceOrchestrator ──────────────
      // SwapVoiceOrchestrator is async → cannot go through _fallbackUiCommandsForIntent()
      // which is sync. Intercept here, before the generic command pipeline.
      if (parsedIntent.type == IntentType.swapAsset) {
        // «Чтобы получить не меньше 1 USDC, нужно отдать 1.0063 USDT.»
        final swapPreface = reading?.preface;
        // «Автономный»: a swap with both tokens and the amount runs through
        // the gate (voice / market chat) or comes back as a preview card
        // the chat carries out (general chat), without opening the window.
        // A token it cannot resolve reliably opens the prefilled window.
        // «Поставь…» with the swap window open only fills it.
        if (reading?.fillWindow != true &&
            AiControlService.instance.settings.mode == AiMode.fullAutonomy &&
            source != AssistantInputSource.automated &&
            _isHeadlessCandidate(parsedIntent)) {
          final preview = await _buildSwapPreview(parsedIntent);
          if (preview != null) {
            if (_runsHeadless(source)) {
              return _headlessFromPreview(preview,
                  source: source,
                  lang: detectedLang,
                  intent: parsedIntent,
                  preface: swapPreface);
            }
            if (preview.type != ResponseType.preview) {
              // Refused (limits, policy, no route): the reason, never a
              // window around it.
              return _refusalFrom(preview, detectedLang,
                  preface: swapPreface);
            }
            // No USD value: the user confirms it in the prefilled window
            // (D17).
            final window = _chatUnknownValueWindow(
                preview, parsedIntent, detectedLang,
                preface: swapPreface);
            if (window != null) return window;
            return _enhanceForVoice(preview,
                languageCode: detectedLang,
                displayPreface: swapPreface,
                speechPreface: swapPreface);
          }
        }
        // The prefilled window: «Ручной», or «Автономный» when the AI cannot
        // carry the swap out itself (D17) — never around «AI Мандат» or a
        // limit (D6): the window is the user's own and checks neither.
        return _swapWindowResponse(parsedIntent, detectedLang, source,
            preface: swapPreface);
      }

      // «Автономный»: a transfer with a recipient and an amount is carried
      // out by the AI itself through the gate — headless from voice / market
      // chat, as the preview card in the general chat — so the send window
      // is decided against BEFORE anything is dispatched (C11). A revoke
      // never runs this way (C12).
      // «Поставь…» with the send window open only fills it.
      final fillSendWindow = reading?.fillWindow == true &&
          ScreenContextService.instance.activeModal == 'wallet_send';
      final aiRunsSend = parsedIntent.type == IntentType.sendAsset &&
          !fillSendWindow &&
          AiControlService.instance.settings.mode == AiMode.fullAutonomy &&
          source != AssistantInputSource.automated &&
          _isHeadlessCandidate(parsedIntent);
      final headlessSend = aiRunsSend && _runsHeadless(source);
      // Voice and the market chat show no preview card: a transfer with the
      // recipient and the amount that the AI prepares (and does not run
      // itself) opens in the prefilled send window once the controller has
      // accepted it (D3). Without one of them («хочу отправить», «отправь
      // USDT Саше») nothing can be previewed: the send window and its known
      // fields come from the fallback commands below, as before.
      final sendInWindow = parsedIntent.type == IntentType.sendAsset &&
          !aiRunsSend &&
          (_showsNoPreviewCard(source) || fillSendWindow) &&
          _isHeadlessCandidate(parsedIntent);

      final parsedCommands = (aiRunsSend || sendInWindow)
          ? const <UICommand>[]
          : _commandsAllowedForMode(
              parsedIntent,
              _mergeUiCommands(
                _fallbackUiCommandsForIntent(parsedIntent),
                _fallbackUiCommandsForText(expanded),
              ),
            );
      // Apply window permissions (openWindows/closeWindows) on top of
      // _commandsAllowedForMode so Manual mode cannot navigate/openModal via
      // the IntentParser fast route either.
      final permParsedCmds = _applyWindowPermissions(parsedCommands);
      // «Автономный»: a money window these commands would fill (a transfer
      // the AI does not run itself) is the user's own, so it is checked
      // like every window the AI prepares — never around «AI Мандат» or a
      // limit (D6), never with EPK paused or the AI permissions off.
      final parsedWindowRefusal =
          _preparedWindowRefusal(permParsedCmds, source, detectedLang);
      if (parsedWindowRefusal != null) return parsedWindowRefusal;
      if (permParsedCmds.isNotEmpty) {
        UICommandBus.instance.dispatchAll(permParsedCmds);
      }

      final parsedActionName = parsedIntent.type.name;
      final parsedMode = _detectMode(expanded, parsedActionName);
      VoiceGreetingService.instance.setPersonaMode(
        parsedMode == AssistantToneMode.operator
            ? VoicePersonaMode.operator
            : parsedMode == AssistantToneMode.analyst
                ? VoicePersonaMode.analyst
                : VoicePersonaMode.companion,
      );

      if (parsedIntent.type == IntentType.sendAsset ||
          parsedIntent.type == IntentType.receiveAsset ||
          parsedIntent.type == IntentType.swapAsset ||
          parsedIntent.type == IntentType.scanApprovals ||
          parsedIntent.type == IntentType.revokeApproval ||
          parsedIntent.type == IntentType.showBalances ||
          parsedIntent.type == IntentType.showWalletCards ||
          parsedIntent.type == IntentType.showAddress ||
          parsedIntent.type == IntentType.showHistory ||
          parsedIntent.type == IntentType.openAddressBook ||
          parsedIntent.type == IntentType.openWalletSettings ||
          parsedIntent.type == IntentType.openMarket ||
          parsedIntent.type == IntentType.openSecurityCenter ||
          parsedIntent.type == IntentType.showRisks) {
        final parsedResponse =
            await _controller.orchestrate(IntentRouter.route(parsedIntent));
        // The controller only says "Opening market." (English): the screen
        // the user asked for is named in the message's language.
        final surface = _navigationSurfaces[parsedIntent.type];
        if (surface != null &&
            parsedResponse.type == ResponseType.info &&
            permParsedCmds.isNotEmpty) {
          final ackLang = _cannedReplyLang(expanded);
          final ack = _surfaceOpenMessage(ackLang,
              surface: _tr(ackLang, surface.$1, surface.$2));
          return AssistantResponse.info(ack,
              speechText: ack, intent: parsedIntent, commands: permParsedCmds);
        }
        if (headlessSend) {
          return _headlessFromPreview(parsedResponse,
              source: source, lang: detectedLang, intent: parsedIntent);
        }
        if (sendInWindow) {
          return _sendWindowResponse(
              parsedResponse, parsedIntent, detectedLang);
        }
        if (aiRunsSend && parsedResponse.type != ResponseType.preview) {
          // General chat, «Автономный»: refused (outside «AI Мандат», over a
          // limit): the reason with the «Политика» hint (D6), never a window.
          return _refusalFrom(parsedResponse, detectedLang);
        }
        if (aiRunsSend) {
          // No USD value: the user confirms it in the prefilled window (D17).
          final window = _chatUnknownValueWindow(
              parsedResponse, parsedIntent, detectedLang);
          if (window != null) return window;
        }
        return _enhanceForVoice(
          parsedResponse,
          languageCode: detectedLang,
          // Use permParsedCmds so the response records what was actually dispatched.
          commands: permParsedCmds,
        );
      }
    }

    if (!conversationOnly) {
      final fastPath = await _fastPathCommand(expanded, detectedLang, source);
      if (fastPath != null) {
        return fastPath;
      }
    }

    // LLM fallback — panic/safe/scan are already handled by _fastPathCommand()
    // so they won't reach here via voice. Chat path may still reach LLM.
    // 3. Fetch AI Intent via OpenAI, with optional market context prepend.
    // Market context is compact — only what the assistant needs to reason.
    // Built from cache (no new API calls).
    final enrichedInput = _enrichWithMarketContext(expanded);
    // The LLM keeps its own history of this turn (process() must not add it
    // a second time).
    turn.askedLlm = true;
    final aiResult = await _openai.solve(
      enrichedInput,
      detectedLang,
      !conversationOnly,
      expanded,
      source == AssistantInputSource.voice,
    );
    final directive = AssistantDirective.fromJson(aiResult);

    // The model's JSON is untrusted (it may have read a web page or token
    // names): keep only the user-level meaning and re-derive addresses and
    // amounts in the app. See LlmIntentGuard.
    final untrustedContext = aiResult['untrustedContext'] == true;
    final knownAddresses = AddressBookService.instance.entries
        .map((e) => e.address)
        .toList(growable: false);
    // A story or a question that asks for nothing never becomes a money
    // action or opens a window, from any source (the automated one has no
    // chat guard).
    final storyOrQuestion = IntentParser.isConversational(expanded) &&
        !IntentParser.isActionRequest(expanded);
    final modelIntent = conversationOnly ? null : directive.explicitIntent;
    final llmIntent = (modelIntent != null &&
            storyOrQuestion &&
            modelIntent.isExecutionIntent)
        ? null
        : modelIntent;
    final guardedIntent = LlmIntentGuard.sanitize(
      llmIntent,
      userText: expanded,
      untrustedContext: untrustedContext,
      knownAddresses: knownAddresses,
    );
    if (llmIntent != null &&
        llmIntent.isExecutionIntent &&
        guardedIntent == null) {
      return _untrustedExecutionBlockedResponse(detectedLang);
    }
    final effectiveIntent = guardedIntent == null
        ? null
        : _resolveAddressBookRecipient(guardedIntent);
    final llmUiCommands = _guardLlmUiCommands(
      directive.uiCommands,
      userText: expanded,
      untrustedContext: untrustedContext,
      knownAddresses: knownAddresses,
    );

    final mergedUiCommands = (conversationOnly || storyOrQuestion)
        ? const <UICommand>[]
        : _mergeUiCommands(
            _mergeUiCommands(
              llmUiCommands,
              _fallbackUiCommandsForIntent(effectiveIntent),
            ),
            _fallbackUiCommandsForText(expanded),
          );
    final filteredUiCommands = _commandsAllowedForMode(
      effectiveIntent,
      mergedUiCommands,
    );

    if (effectiveIntent != null &&
        effectiveIntent.isExecutionIntent &&
        AiControlService.instance.settings.mode == AiMode.manual) {
      return _manualExecutionBlockedResponse(detectedLang);
    }

    // «Советник» starts no Safe Scan from the model's intent either (D2).
    if (effectiveIntent?.type == IntentType.scanApprovals &&
        AiControlService.instance.settings.mode == AiMode.manual) {
      return _advisorScanRefusal(detectedLang);
    }

    // Dispatch UI commands with unified window-permission filtering.
    // _commandsAllowedForMode handled execution intents; _applyWindowPermissions
    // handles navigate/openModal/dismiss based on openWindows/closeWindows flags.
    // «Автономный»: a transfer or swap the AI can run itself goes through
    // the gate (headless from voice / market chat, the preview card in the
    // general chat) instead of its window, so the window commands are not
    // dispatched at all (C11).
    final aiRunsIntent = effectiveIntent != null &&
        AiControlService.instance.settings.mode == AiMode.fullAutonomy &&
        source != AssistantInputSource.automated &&
        _isHeadlessCandidate(effectiveIntent);
    final headlessIntent = aiRunsIntent && _runsHeadless(source);
    // Voice and the market chat show no preview card: a transfer with the
    // recipient and the amount, or a swap, that the AI prepares (and does
    // not run itself) opens in its prefilled window below. So does a swap
    // without its amount or a token from any chat ([_swapWindowResponse]).
    // Nothing is dispatched for them here, so the window never opens twice
    // and never before the «AI Мандат» check of «Автономный» (D3, D6).
    final preparedType = effectiveIntent?.type;
    final opensPreparedWindow = effectiveIntent != null &&
        !aiRunsIntent &&
        ((preparedType == IntentType.sendAsset &&
                _showsNoPreviewCard(source) &&
                _isHeadlessCandidate(effectiveIntent)) ||
            (preparedType == IntentType.swapAsset &&
                (_showsNoPreviewCard(source) ||
                    !_isHeadlessCandidate(effectiveIntent))));
    final permFilteredCmds = (aiRunsIntent || opensPreparedWindow)
        ? const <UICommand>[]
        : _applyWindowPermissions(filteredUiCommands);
    // «Автономный»: the model's own window commands for anything else — a
    // buy, a sell, a transfer without its recipient or amount, or no
    // intent at all — would open or fill a money window that is the
    // user's own. They pass the same check as the windows the app prepares
    // (D6): over a limit, outside «AI Мандат», with EPK paused or the AI
    // permissions off, nothing is dispatched and the answer says why. The
    // model's own text is left out then: it may say it opened the window.
    final modelWindowRefusal =
        _preparedWindowRefusal(permFilteredCmds, source, detectedLang);
    if (modelWindowRefusal != null) return modelWindowRefusal;
    if (permFilteredCmds.isNotEmpty) {
      UICommandBus.instance.dispatchAll(permFilteredCmds);
    }

    final String actionName =
        effectiveIntent != null ? effectiveIntent.type.name : 'CHAT';

    AssistantSessionContext.instance.update(
      symbol: effectiveIntent?.tokenSymbol,
      intentType: actionName,
      topic: expanded,
    );

    final mode = _detectMode(expanded, actionName);

    VoicePersonaMode personaMode = VoicePersonaMode.companion;
    if (mode == AssistantToneMode.operator) {
      personaMode = VoicePersonaMode.operator;
    }
    if (mode == AssistantToneMode.analyst) {
      personaMode = VoicePersonaMode.analyst;
    }

    // Explicit override for panic/security tasks handled by LLM explicitly
    if (actionName == 'PANIC_REVOKE' || actionName == 'SAFE_REVOKE') {
      personaMode = VoicePersonaMode.alert;
    }

    VoiceGreetingService.instance.setPersonaMode(personaMode);

    if (mode == AssistantToneMode.companion ||
        mode == AssistantToneMode.analyst ||
        effectiveIntent == null) {
      String finalDisplay = directive.displayMessage;
      String finalSpeech = directive.speechText;
      if (finalDisplay.isEmpty) {
        finalDisplay = _tr(
            detectedLang,
            _vk('asstDidNotCatch', 'asstDidNotCatchF'),
            "I didn't quite catch that.");
        finalSpeech = finalDisplay;
      }
      return AssistantResponse.info(finalDisplay,
          speechText: finalSpeech,
          // Use permFilteredCmds so the response records what was actually dispatched.
          commands: permFilteredCmds);
    }

    // Operator Mode
    final intent = effectiveIntent;

    if (intent.type == IntentType.swapAsset) {
      if (aiRunsIntent) {
        final preview = await _buildSwapPreview(intent);
        if (preview != null) {
          if (headlessIntent) {
            return _headlessFromPreview(preview,
                source: source,
                lang: detectedLang,
                preface: directive.displayMessage,
                intent: intent);
          }
          if (preview.type != ResponseType.preview) {
            // Refused (limits, policy, no route): the reason, never a window.
            return _refusalFrom(preview, detectedLang,
                preface: directive.displayMessage);
          }
          // No USD value: the user confirms it in the prefilled window (D17).
          final window = _chatUnknownValueWindow(preview, intent, detectedLang,
              preface: directive.displayMessage);
          if (window != null) return window;
          return _enhanceForVoice(preview,
              languageCode: detectedLang,
              displayPreface: directive.displayMessage,
              speechPreface: directive.speechText);
        }
      }
      // A swap the AI does not carry out itself: the prefilled window from
      // voice and the market chat (no preview card there), for a swap
      // without its amount or a token, and in «Автономный» for a token it
      // cannot resolve reliably (D17) — only within «AI Мандат» and the
      // limits.
      if (aiRunsIntent ||
          opensPreparedWindow ||
          !_isHeadlessCandidate(intent)) {
        return _swapWindowResponse(intent, detectedLang, source,
            preface: directive.displayMessage);
      }
      // The general chat: the preview card the user confirms with the PIN.
      // Both tokens are the vetted registry ones on the active network (or
      // its native coin), never a contract guessed from the symbol.
      final preview = await _buildSwapPreview(intent);
      if (preview == null) {
        return _unsupportedSwapTokenResponse(
            detectedLang,
            _resolveSwapSide(intent.sourceTokenSymbol ?? '', paying: true) ==
                    null
                ? (intent.sourceTokenSymbol ?? '?')
                : (intent.targetTokenSymbol ?? '?'));
      }
      if (preview.type != ResponseType.preview) {
        return _refusalFrom(preview, detectedLang,
            preface: directive.displayMessage);
      }
      return _enhanceForVoice(preview,
          languageCode: detectedLang,
          displayPreface: directive.displayMessage,
          speechPreface: directive.speechText,
          // Use permFilteredCmds so the response records what was actually dispatched.
          commands: permFilteredCmds);
    }

    final routerAction = IntentRouter.route(intent);
    final systemResponse = await _controller.orchestrate(routerAction);

    if (headlessIntent) {
      return _headlessFromPreview(systemResponse,
          source: source,
          lang: detectedLang,
          preface: directive.displayMessage,
          intent: intent);
    }
    if (opensPreparedWindow) {
      // A transfer from voice or the market chat: its prefilled window.
      return _sendWindowResponse(systemResponse, intent, detectedLang,
          preface: directive.displayMessage);
    }
    if (aiRunsIntent && systemResponse.type != ResponseType.preview) {
      // General chat, «Автономный»: refused (outside «AI Мандат», over a
      // limit): the reason with the «Политика» hint (D6) after the model's
      // text — never the model's text alone, which hid the reason.
      return _refusalFrom(systemResponse, detectedLang,
          preface: directive.displayMessage);
    }
    if (aiRunsIntent) {
      // No USD value: the user confirms it in the prefilled window (D17).
      final window = _chatUnknownValueWindow(
          systemResponse, intent, detectedLang,
          preface: directive.displayMessage);
      if (window != null) return window;
    }

    return _enhanceForVoice(systemResponse,
        languageCode: detectedLang,
        displayPreface: directive.displayMessage,
        speechPreface: directive.speechText,
        // Use permFilteredCmds so the response records what was actually dispatched.
        commands: permFilteredCmds);
  }

  AssistantResponse _enhanceForVoice(
    AssistantResponse response, {
    String languageCode = 'ru',
    String? speechPreface,
    String? displayPreface,
    List<UICommand> commands = const [],
  }) {
    List<String> spokenOutputs = [];
    if (speechPreface != null && speechPreface.isNotEmpty) {
      spokenOutputs.add(speechPreface);
    }

    if (response.policy?.blocked == true) {
      spokenOutputs.add(_tr(
          languageCode, 'asstSpokenOperationBlocked', 'Operation blocked.'));
    } else if (response.explanation != null) {
      if (response.policy?.requiresConfirmation == true) {
        spokenOutputs.add(
            _tr(languageCode, 'asstSpokenPleaseConfirm', 'Please confirm.'));
      }
    } else {
      spokenOutputs.add(response.message);
    }

    final spoken = spokenOutputs
        .map((e) => e.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((e) => e.isNotEmpty)
        .join(' ');

    String finalDisplay = (displayPreface != null && displayPreface.isNotEmpty)
        ? displayPreface
        : response.message;
    if (response.explanation != null && displayPreface != null) {
      finalDisplay = '$displayPreface\n\n${response.explanation!.headline}';
    }

    if (spoken.isEmpty) {
      return AssistantResponse(
        message: finalDisplay,
        speechText: finalDisplay,
        uiCommands: commands,
        type: response.type,
        detail: response.detail,
        sourceIntent: response.sourceIntent,
        pendingTransaction: response.pendingTransaction,
        policy: response.policy,
        explanation: response.explanation,
        rpcSimulation: response.rpcSimulation,
        executionPath: response.executionPath,
        swapPlan: response.swapPlan,
      );
    }

    return AssistantResponse(
      message: finalDisplay,
      speechText: spoken,
      uiCommands: commands,
      type: response.type,
      detail: response.detail,
      sourceIntent: response.sourceIntent,
      pendingTransaction: response.pendingTransaction,
      policy: response.policy,
      explanation: response.explanation,
      rpcSimulation: response.rpcSimulation,
      executionPath: response.executionPath,
      swapPlan: response.swapPlan,
    );
  }

  // ── Personal Memory Helpers ───────────────────────────────────────────────

  /// Detects "запомни: X = Y" / "remember: X means Y" patterns.
  /// Returns an AssistantResponse if this is a learn command, null otherwise.
  AssistantResponse? _tryLearnCommand(
      String lower, String original, String lang) {
    // Patterns:
    //   "запомни: котлета = купить на весь USDT"
    //   "запомни что котлета это купить на весь USDT"
    //   "remember: котлета means buy max USDT"
    //   "когда я говорю котлета, это значит купить на весь USDT"
    final isLearn = lower.startsWith('запомни') ||
        lower.startsWith('remember') ||
        lower.contains('когда я говорю') ||
        lower.contains('when i say');

    if (!isLearn) return null;

    String? phrase;
    String? meaning;

    // Try "X = Y" pattern
    if (original.contains('=')) {
      final parts = original.split('=');
      if (parts.length == 2) {
        phrase = parts[0]
            .replaceAll(
                RegExp(r'^(запомни|remember)[:\s]*', caseSensitive: false), '')
            .trim();
        meaning = parts[1].trim();
      }
    }

    // Try "когда я говорю X, это значит Y" pattern
    if (phrase == null && lower.contains('когда я говорю')) {
      final match =
          RegExp(r'когда я говорю\s+(.+?)\s*,?\s*(это значит|это)\s+(.+)')
              .firstMatch(lower);
      if (match != null) {
        phrase = match.group(1)?.trim();
        meaning = match.group(3)?.trim();
      }
    }

    // Try "when i say X, it means Y" pattern
    if (phrase == null && lower.contains('when i say')) {
      final match = RegExp(r'when i say\s+(.+?)\s*,?\s*(it means|means)\s+(.+)')
          .firstMatch(lower);
      if (match != null) {
        phrase = match.group(1)?.trim();
        meaning = match.group(3)?.trim();
      }
    }

    // Try "запомни: X это Y" pattern
    if (phrase == null) {
      final match = RegExp(
              r'(?:запомни|remember)[:\s]+(.+?)\s+(?:это|значит|means|is)\s+(.+)',
              caseSensitive: false)
          .firstMatch(original);
      if (match != null) {
        phrase = match.group(1)?.trim();
        meaning = match.group(2)?.trim();
      }
    }

    if (phrase == null ||
        meaning == null ||
        phrase.isEmpty ||
        meaning.isEmpty) {
      return AssistantResponse.info(
        _tr(
            lang,
            _vk('asstVocabParseFailed', 'asstVocabParseFailedF'),
            'Could not parse the rule. Try:\n'
            '"Remember: котлета = buy max USDT"\n'
            'or: "When I say котлета, it means buy max USDT"'),
      );
    }

    // Save it
    UserMemoryService.instance.addVocab(
      phrase: phrase,
      normalizedMeaning: meaning,
    );

    return AssistantResponse.info(
      _tr(
          lang,
          _vk('asstVocabSaved', 'asstVocabSavedF'),
          '✓ Got it! When you say "{phrase}", I will understand it as '
          '"{meaning}".',
          {'phrase': phrase, 'meaning': meaning}),
    );
  }

  /// Detects "забудь X" / "forget X" patterns.
  AssistantResponse? _tryForgetCommand(
      String lower, String original, String lang) {
    final isForget = lower.startsWith('забудь') ||
        lower.startsWith('forget') ||
        lower.contains('удали правило') ||
        lower.contains('delete rule');

    if (!isForget) return null;

    final phrase = original
        .replaceAll(
            RegExp(
                r'^(забудь|forget|удали правило|delete rule)\s*(что такое|about|)\s*',
                caseSensitive: false),
            '')
        .trim()
        .toLowerCase();

    if (phrase.isEmpty) {
      return AssistantResponse.info(
        _tr(lang, 'asstForgetWhat',
            'What should I forget? Say: "Forget котлета"'),
      );
    }

    final existing = UserMemoryService.instance.allVocab
        .where((v) => v.phrase == phrase)
        .firstOrNull;

    if (existing == null) {
      return AssistantResponse.info(
        _tr(lang, 'asstForgetNoRule', 'I don\'t have a rule for "{phrase}".',
            {'phrase': phrase}),
      );
    }

    UserMemoryService.instance.removeVocab(phrase);
    return AssistantResponse.info(
      _tr(lang, _vk('asstForgotRule', 'asstForgotRuleF'),
          '✓ Forgot the rule "{phrase}".', {'phrase': phrase}),
    );
  }

  /// Detects "что ты помнишь" / "what do you remember" queries.
  bool _isMemoryQuery(String lower) {
    return lower.contains('что ты помнишь') ||
        lower.contains('что помнишь') ||
        lower.contains('что ты обо мне') ||
        lower.contains('мои правила') ||
        lower.contains('my rules') ||
        lower.contains('what do you remember') ||
        lower.contains('what do you know about me');
  }

  /// Execute a voice macro — deterministic action chain, bypasses AI.
  ///
  /// A macro is the user's own fixed phrase, defined by the user (or the
  /// built-in «эвакуация» / «разведка»): its windows are the user's own, so
  /// they open in every mode — also in «Советник», where the AI itself opens
  /// nothing (D2: the user's own Safe / Panic works in every mode). The
  /// model can never mark a window as the user's: 'byUserMacro' is stripped
  /// from its commands ([_resultPayloadKeys]). Only the mode switch is
  /// limited: a phrase may lower the mode, never raise it.
  AssistantResponse _executeMacro(
    VoiceMacro macro,
    String lang, {
    required AssistantInputSource source,
  }) {
    final currentMode = AiControlService.instance.settings.mode;

    // Check if macro is allowed in current mode.
    if (!macro.allowedModes.contains(currentMode)) {
      final label = _aiModeLabel(currentMode, lang);
      return AssistantResponse.info(
        _tr(
            lang,
            'asstMacroNotInMode',
            'Macro "{name}" is not available in the {mode} mode.',
            {'name': macro.triggerPhrase, 'mode': label}),
      );
    }

    // Build UICommands from macro actions. A macro is the user's own fixed
    // phrase: the windows it opens are marked as the user's ('byUserMacro'),
    // so a Panic opened by «эвакуация» keeps its revoke button after the
    // switch to «Советник». Only an app-made (automated) input is not the
    // user speaking: its windows stay the AI's and keep the AI window
    // permission.
    final byUser = source != AssistantInputSource.automated;
    final commands = <UICommand>[];
    var modeRaiseBlocked = false;
    AiMode? switchTo;
    for (final action in macro.actions) {
      switch (action.type) {
        case MacroActionType.navigate:
          commands.add(UICommand(
            type: UICommandType.navigate,
            target: action.target,
            payload: action.payload,
          ));
        case MacroActionType.openModal:
          final payload = Map<String, dynamic>.from(action.payload ?? const {})
            ..remove('byUserMacro');
          commands.add(UICommand(
            type: UICommandType.openModal,
            target: action.target,
            payload: byUser
                ? {...payload, 'byUserMacro': true}
                : (payload.isEmpty ? null : payload),
          ));
        case MacroActionType.executeAction:
          commands.add(UICommand(
            type: UICommandType.executeAction,
            target: action.target,
            payload: action.payload,
          ));
        case MacroActionType.switchMode:
          // Direct mode switch via AiControlService
          final targetMode = switch (action.target) {
            'manual' => AiMode.manual,
            'guarded' => AiMode.guarded,
            'fullAutonomy' => AiMode.fullAutonomy,
            _ => null,
          };
          // A phrase may only tighten the mode. Raising it (towards
          // «Автономный») needs PIN in AI Control — never a typed/spoken
          // macro.
          if (targetMode != null) {
            if (targetMode.index <= currentMode.index) {
              if (switchTo == null || targetMode.index < switchTo.index) {
                switchTo = targetMode;
              }
            } else {
              modeRaiseBlocked = true;
            }
          }
      }
    }

    // Windows first, the mode switch after. The user's own phrase opens its
    // windows without the AI «Открытие окон» permission (always off in
    // «Советник»); an automated input keeps that permission.
    final permitted = byUser ? commands : _windowBundle(commands);
    final windowsDropped = commands.isNotEmpty && permitted.isEmpty;
    if (permitted.isNotEmpty) {
      UICommandBus.instance.dispatchAll(permitted);
    }
    final newMode = switchTo;
    if (newMode != null && newMode != currentMode) {
      unawaited(AiControlService.instance.updateMode(newMode));
    }

    final noRaise = _tr(
        lang,
        'asstMacroNoModeRaise',
        'I will not raise the AI mode from a macro — enable it in AI Center '
            '(PIN required).');
    final raiseNote = !modeRaiseBlocked ? '' : '\n$noRaise';
    final noWindow = _tr(
        lang,
        _vk('asstMacroWindowNotOpened', 'asstMacroWindowNotOpenedF'),
        'I did not open the window: "Open windows" is off (always in the '
        'Advisor mode). Please open it yourself.');
    final windowNote = !windowsDropped ? '' : '\n$noWindow';
    // Built-in macros were saved with Russian descriptions: translate them.
    final description = UserMemoryService.displayDescription(macro, lang: lang);
    return AssistantResponse(
      message: '${_tr(lang, 'asstMacroRun', '⚡ Macro "{name}": {description}', {
            'name': macro.triggerPhrase,
            'description': description,
          })}$raiseNote$windowNote',
      speechText: _tr(lang, 'asstMacroExecuting', 'Executing {name}.',
          {'name': macro.triggerPhrase}),
      type: ResponseType.info,
    );
  }

  // ── Modal Voice Fast-Path ─────────────────────────────────────────────────
  // Deterministic intercept for voice commands when wallet_send or wallet_swap
  // modal is active. Handles:
  //   - Token selection: "выбери USDT", "USDT выбери", "актив USDT"
  //   - Amount fill: "вставь 5", "5 USDT", "поставь 10"
  //   - Amount correction: "убери 2 USDT и поставь 0.10", "замени на 0.05"
  //   - Combined: "поставь 2 USDT" → detect USDT → check balance → clamp
  // Fires BEFORE IntentParser and OpenAI — never touches the LLM.

  /// Extract all numbers from phrase
  static final _allNumbersRx = RegExp(r'([0-9]+(?:[.,][0-9]+)?)');

  /// Market commands with a coin and a number are not amounts: "поставь
  /// стоп-лосс на SOL 120", "set stop loss SOL 120", "поставь алерт на BTC
  /// 70000" go on to the TP/SL and alert handlers.
  static final _marketOrderWord = RegExp(
    '(стоп|тейк|алерт)|(^|[^a-z])(stop|take|alert)',
  );

  static bool _isMarketCommandText(String lower) =>
      MarketIntentNormalizer.instance.isMarketCommand(lower) ||
      _marketOrderWord.hasMatch(lower);

  AssistantResponse? _tryAmountFastPath(
    String lower,
    String lang, {
    bool conversationOnly = false,
  }) {
    final modal = ScreenContextService.instance.activeModal;

    // Check if the user is trying to set an amount
    final hasAmountVerb = lower.contains('поставь') ||
        lower.contains('вставь') ||
        lower.contains('ставь') ||
        lower.contains('укажи') ||
        lower.contains('введи') ||
        lower.contains('напиши') ||
        lower.contains('сумм') ||
        lower.contains('set') ||
        lower.contains('enter') ||
        lower.contains('put') ||
        lower.contains('amount');

    if (modal == null) {
      // A stop-loss, take-profit or alert with a coin and a price is not an
      // amount: its own handler in _fastPathCommand answers it.
      if (_isMarketCommandText(lower)) return null;

      // If no modal is open but user is trying to set an amount for a known token, block LLM
      if (hasAmountVerb &&
          _containsKnownToken(lower) &&
          _allNumbersRx.hasMatch(lower)) {
        return AssistantResponse.info(_tr(lang, 'asstOpenWindowForAmount',
            'Please open the swap or send window to set an amount.'));
      }
      return null;
    }

    if (modal != 'wallet_send' && modal != 'wallet_swap') return null;

    // A question with the window open ("Сколько стоит отправка USDT?") is
    // conversation: it neither fills the form nor gets the Manual refusal.
    // "5 USDT" and "поставь 10" still fill it.
    if (conversationOnly && !hasAmountVerb && _isQuestionOrStory(lower)) {
      return null;
    }

    if (AiControlService.instance.settings.mode == AiMode.manual) {
      // Manual never fills the form. Only an amount or token instruction
      // gets the refusal; anything else (a question) goes on to its answer.
      final fillsForm = hasAmountVerb ||
          _allNumbersRx.hasMatch(lower) ||
          _containsKnownToken(lower);
      return fillsForm ? _manualExecutionBlockedResponse(lang) : null;
    }

    // ignore: avoid_print
    // ignore: avoid_print

    final isSwap = modal == 'wallet_swap';
    final commands = <UICommand>[];
    final messageParts = <String>[];

    // ── 1. Token detection — scan ENTIRE phrase ──────────────────────────────
    String? selectedSymbol;
    final words = lower.split(RegExp(r'[\s,.:;!?]+'));
    for (final w in words) {
      if (w.isEmpty) continue;
      final norm = TokenSymbolNormalizer.normalize(w);
      if (_isKnownToken(norm)) {
        selectedSymbol = norm;
        break;
      }
    }

    if (selectedSymbol == null) {
      // Try 2-word, 3-word, 4-word bigrams for aliases like "ю эс ди ти"
      for (int window = 4; window >= 2; window--) {
        if (selectedSymbol != null) break;
        for (int i = 0; i <= words.length - window; i++) {
          final nGram = words.sublist(i, i + window).join(' ');
          final norm = TokenSymbolNormalizer.normalize(nGram);
          if (_isKnownToken(norm)) {
            selectedSymbol = norm;
            break;
          }
        }
      }
    }

    // ── 1b. Fallback: use token already selected in the modal ────────────────
    bool tokenFromModal = false;
    if (selectedSymbol == null) {
      final modalFrom = ScreenContextService.instance.selectedFromSymbol;
      if (modalFrom != null && modalFrom.isNotEmpty) {
        selectedSymbol = modalFrom;
        tokenFromModal = true;
        // ignore: avoid_print
      }
    }
    if (selectedSymbol != null) {
      // ignore: avoid_print
    }

    // ── 2. Determine intent: select token, fill amount, or both ─────────────
    final hasSelectVerb = lower.contains('выбери') ||
        lower.contains('выбрать') ||
        lower.contains('выбираю') ||
        lower.contains('актив') ||
        lower.contains('токен') ||
        lower.contains('select') ||
        lower.contains('choose');

    final hasCorrectionVerb = lower.contains('убери') ||
        lower.contains('замени') ||
        lower.contains('исправ') ||
        lower.contains('поменяй сумм') ||
        lower.contains('смени') ||
        lower.contains('remove') ||
        lower.contains('change') ||
        lower.contains('replace') ||
        lower.contains('fix');

    final hasToField = lower.contains('получа') ||
        lower.contains('получить') ||
        lower.contains('на что') ||
        lower.contains(' to ') ||
        lower.contains(' for ') ||
        lower.contains(' за ');

    // ── 3. Select token command ──────────────────────────────────────────────
    if (selectedSymbol != null &&
        !tokenFromModal &&
        (hasSelectVerb || hasAmountVerb || hasCorrectionVerb)) {
      final swapField = ScreenContextService.instance.activeSwapField ?? 'from';
      final fieldTarget = hasToField ? 'to' : swapField;
      final target = isSwap
          ? (fieldTarget == 'to' ? 'swap_to_token' : 'swap_from_token')
          : 'send_asset';
      commands.add(UICommand(
        type: UICommandType.selectToken,
        target: target,
        payload: {'symbol': selectedSymbol},
      ));
      // No select token voice message here to keep it concise, unless there is no amount
    }

    // ── 4. Extract amount ────────────────────────────────────────────────────
    final allNumbers = _allNumbersRx
        .allMatches(lower)
        .map((m) => m.group(1)!.replaceAll(',', '.'))
        .toList();

    double? requestedAmount;
    String? normalizedAmount;

    if (allNumbers.isNotEmpty) {
      final rawAmt = hasCorrectionVerb && allNumbers.length > 1
          ? allNumbers.last
          : allNumbers.first;
      normalizedAmount = rawAmt;
      requestedAmount = double.tryParse(rawAmt);
    }

    if (requestedAmount != null) {
      // ignore: avoid_print
    }

    // ── 5. Balance validation — BEFORE dispatching fillField ─────────────────
    if (requestedAmount != null && requestedAmount > 0) {
      double? balance;
      final portfolio = VaultPortfolioListener.instance.summary;

      final balanceSymbol = selectedSymbol;

      if (portfolio != null && balanceSymbol != null) {
        final matchingAsset = portfolio.allAssets.cast<dynamic>().firstWhere(
              (a) =>
                  a.symbol.toString().toUpperCase() ==
                  balanceSymbol.toUpperCase(),
              orElse: () => null,
            );
        if (matchingAsset != null) {
          balance = double.tryParse(matchingAsset.balance.toString()) ?? 0.0;
        }
      }

      if (balance != null) {
        // ignore: avoid_print

        if (balance <= 0) {
          final errMsg =
              insufficientFundsText(balanceSymbol!, 0, requestedAmount);
          if (commands.isNotEmpty) {
            UICommandBus.instance.dispatchAll(commands);
          }
          return AssistantResponse.info(
            errMsg,
            speechText: errMsg,
            commands: commands,
          );
        } else if (requestedAmount > balance) {
          normalizedAmount = balance.toStringAsFixed(balance >= 1
              ? 2
              : balance >= 0.01
                  ? 4
                  : 8);
          if (normalizedAmount.contains('.')) {
            normalizedAmount = normalizedAmount
                .replaceAll(RegExp(r'0*$'), '')
                .replaceAll(RegExp(r'\.$'), '');
          }
          final shortfall =
              insufficientFundsText(balanceSymbol!, balance, requestedAmount);
          requestedAmount = balance;
          messageParts.add(
              '$shortfall ${LocalizationService.instance.t('assistantSetMax', {
                'amount': normalizedAmount,
                'symbol': balanceSymbol,
                'default': 'Setting the maximum: {amount} {symbol}.',
              })}');
        }
      }

      final amountTarget = isSwap ? 'swap_amount' : 'send_amount';
      commands.add(UICommand(
        type: UICommandType.fillField,
        target: amountTarget,
        payload: {'value': normalizedAmount},
      ));

      if (messageParts.isEmpty) {
        messageParts.add(_tr(
                lang,
                'asstSettingAmount',
                'Setting {amount} {symbol}.',
                {'amount': normalizedAmount, 'symbol': balanceSymbol ?? ''})
            .trim());
      }
      // ignore: avoid_print
    } else if (selectedSymbol != null && commands.isNotEmpty) {
      // If only selecting token, say that we selected it
      messageParts.add(_tr(lang, _vk('asstSelectedToken', 'asstSelectedTokenF'),
          'Selected {symbol}.', {'symbol': selectedSymbol}));
    }

    if (commands.isEmpty) return null;

    UICommandBus.instance.dispatchAll(commands);

    final msg = messageParts.join(' ');
    // ignore: avoid_print
    return AssistantResponse.info(msg, speechText: msg, commands: commands);
  }

  /// Check if a symbol is a known token (not just a random uppercased word)
  static bool _isKnownToken(String symbol) {
    const known = {
      'IBITI', 'USDT', 'USDC', 'ETH', 'BNB', 'BTC', 'SOL', 'TRX',
      'POL', 'DOGE', 'PEPE', 'WBNB', 'BUSD', 'DAI', 'CAKE', 'ADA',
      'DOT', 'MATIC', 'ARB', 'OP', 'LINK', 'UNI', 'AAVE', 'SHIB',
      'AVAX', 'ATOM', 'FTM', 'NEAR', 'APT', 'SUI', 'SEI', 'INJ',
      // Add more as needed
    };
    return known.contains(symbol.toUpperCase());
  }

  /// Check if a lowercased phrase contains any known token symbol or alias.
  /// Used by dismiss guard to distinguish "убери окно" from "убери 2 USDT".
  static bool _containsKnownToken(String lower) {
    // Check common aliases/symbols that might appear in voice
    const checks = [
      'usdt', 'usdc', 'bnb', 'eth', 'btc', 'sol', 'ibiti', 'trx',
      'doge', 'pepe', 'busd', 'wbnb', 'dai', 'cake',
      // Russian aliases
      'юсдт', 'усдт', 'тезер', 'тетер', 'эфир', 'эфириум',
      'бнб', 'биткоин', 'солана', 'ибити', 'ибитикоин',
    ];
    return checks.any(lower.contains);
  }

  // ── Market context injection ───────────────────────────────────────────────

  static const _marketContextKeywords = [
    'buy',
    'sell',
    'купи',
    'продай',
    'swap',
    'обмен',
    'price',
    'цена',
    'market',
    'рынок',
    'trade',
    'торг',
    'analyze',
    'анализ',
    'route',
    'маршрут',
    'план',
    'plan',
    'trend',
    'тренд',
    'btc',
    'eth',
    'bnb',
    'sol',
    'usdt',
    'usdc',
    'bitcoin',
    'ethereum',
    'solana',
  ];

  /// Returns true if the input looks like it might benefit from market context.
  /// More permissive than [_isMarketQuery] — used for GPT context enrichment.
  static bool _isMarketRelatedInput(String input) {
    final lower = input.toLowerCase();
    return _marketContextKeywords.any(lower.contains);
  }

  /// Builds a compact market context string from cached data.
  /// No network calls — reads only what is already in memory.
  /// Returns empty string if no relevant cached data is found.
  String _buildMarketContext(String input) {
    final lower = input.toLowerCase();
    final ai = AiControlService.instance.settings;
    final mode = switch (ai.mode) {
      AiMode.manual =>
        'Advisor (advice only: the AI opens, prepares and runs nothing)',
      AiMode.guarded =>
        'Manual (the AI prepares windows; the user confirms with the PIN)',
      AiMode.fullAutonomy =>
        'Autonomous (the AI executes within limits, mandate and EPK; '
            'AI action PIN confirmation: ${ai.aiPinConfirm ? 'ON' : 'OFF'})',
    };
    final mandate = ai.mandate;

    // Try to find a mentioned token in the cached market list
    final buffer = StringBuffer();

    // Look for a cached asset whose symbol or name appears in the query
    MarketAsset? matchedAsset;
    final cachedMarkets = MarketDataService.instance.cachedMarkets;
    for (final asset in cachedMarkets) {
      if (lower.contains(asset.symbol.toLowerCase()) ||
          lower.contains(asset.name.toLowerCase())) {
        matchedAsset = asset;
        break;
      }
    }

    if (matchedAsset != null) {
      final a = matchedAsset;
      final sign = a.change24h >= 0 ? '+' : '';
      buffer.writeln('[Market Context]');
      buffer.writeln(
          '${a.symbol} (${a.networkGroup}): \$${a.price.toStringAsFixed(a.price >= 1 ? 2 : 4)} '
          '| 24h: $sign${a.change24h.toStringAsFixed(2)}% '
          '| 7d: ${a.change7d >= 0 ? '+' : ''}${a.change7d.toStringAsFixed(2)}% '
          '| Status: ${a.status}');
      buffer.writeln('Volume: \$${(a.volume / 1000000).toStringAsFixed(1)}M '
          '| MCap: \$${(a.marketCap / 1000000000).toStringAsFixed(2)}B');

      // Exposure context — AI knows whether it can/should add, hold, or reduce.
      final exposure = WalletExposureService.instance.snapshotFor(
        a.symbol,
        mandate,
      );
      buffer.writeln(exposure.promptLine);
    }

    // AI mode + limits always included when market query detected
    buffer.writeln('[AI Context]');
    buffer
        .writeln('Mode: $mode | Daily: \$${ai.dailyLimit.toStringAsFixed(0)}');
    if (mandate.allowedAssets.isNotEmpty) {
      buffer.writeln('Mandate assets: ${mandate.allowedAssets.join(", ")}');
    }
    if (mandate.allowedNetworks.isNotEmpty) {
      buffer.writeln('Mandate networks: ${mandate.allowedNetworks.join(", ")}');
    }
    if (mandate.allowedVenues.isNotEmpty) {
      buffer.writeln('Mandate venues: ${mandate.allowedVenues.join(", ")}');
    }

    return buffer.toString().trim();
  }

  /// Returns the input enriched with compact market context if the query
  /// is market-related and cached data is available. Otherwise returns input as-is.
  String _enrichWithMarketContext(String input) {
    if (!_isMarketRelatedInput(input)) return input;
    final ctx = _buildMarketContext(input);
    if (ctx.isEmpty) return input;
    return '$ctx\n\n$input';
  }

  /// [MarketAsset.status] in the reply language.
  String _marketStatusLabel(String lang, String status) => switch (status) {
        'Breakout' => _tr(lang, 'asstMarketStatusBreakout', 'Breakout'),
        'Bullish' => _tr(lang, 'asstMarketStatusBullish', 'Bullish'),
        'Flush' => _tr(lang, 'asstMarketStatusFlush', 'Flush'),
        'Pullback' => _tr(lang, 'asstMarketStatusPullback', 'Pullback'),
        _ => _tr(lang, 'asstMarketStatusRange', 'Range'),
      };

  List<UICommand> _mergeUiCommands(
    List<UICommand> primary,
    List<UICommand> fallback,
  ) {
    if (primary.isNotEmpty) return primary;
    return fallback;
  }

  List<UICommand> _fallbackUiCommandsForIntent(dynamic intent) {
    if (intent == null) return const [];
    final type = intent.type.toString();
    if (AiControlService.instance.settings.mode == AiMode.manual) {
      return const [];
    }
    if (type.endsWith('swapAsset')) {
      final commands = <UICommand>[];
      final sourceSymbol = intent.sourceTokenSymbol?.toString();
      final targetSymbol = intent.targetTokenSymbol?.toString();
      final amount = intent.amount;
      if (sourceSymbol != null && sourceSymbol.isNotEmpty) {
        commands.add(UICommand(
          type: UICommandType.selectToken,
          target: 'swap_from_token',
          payload: {'symbol': TokenSymbolNormalizer.normalize(sourceSymbol)},
        ));
      }
      if (targetSymbol != null && targetSymbol.isNotEmpty) {
        commands.add(UICommand(
          type: UICommandType.selectToken,
          target: 'swap_to_token',
          payload: {'symbol': TokenSymbolNormalizer.normalize(targetSymbol)},
        ));
      }
      if (amount != null) {
        commands.add(UICommand(
          type: UICommandType.fillField,
          target: 'swap_amount',
          payload: {'value': amount.toString()},
        ));
      }
      if (targetSymbol != null && targetSymbol.isNotEmpty && amount != null) {
        commands.add(const UICommand(
          type: UICommandType.executeAction,
          target: 'wallet_swap_quote',
        ));
      }
      return commands;
    }
    if (type.endsWith('sendAsset')) {
      final commands = <UICommand>[];
      final symbol = intent.tokenSymbol?.toString();
      final amount = intent.amount;
      final recipient = intent.toAddress?.toString();
      if (symbol != null && symbol.isNotEmpty) {
        commands.add(UICommand(
          type: UICommandType.selectToken,
          target: 'send_token',
          payload: {'symbol': TokenSymbolNormalizer.normalize(symbol)},
        ));
      }
      if (amount != null) {
        commands.add(UICommand(
          type: UICommandType.fillField,
          target: 'send_amount',
          payload: {'value': amount.toString()},
        ));
      }
      if (recipient != null && recipient.isNotEmpty) {
        commands.add(UICommand(
          type: UICommandType.fillField,
          target: 'send_address',
          payload: {'value': recipient},
        ));
      }
      if (amount != null && recipient != null && recipient.isNotEmpty) {
        commands.add(const UICommand(
          type: UICommandType.executeAction,
          target: 'wallet_send_preview',
        ));
      }
      return commands;
    }
    // Navigation intents come only from explicit phrases ("настройки
    // кошелька", "адресная книга", "история транзакций"), so they open their
    // window here. This used to happen through the broad keyword fallback,
    // which also fired on conversation.
    if (intent is IntentData) {
      switch (intent.type) {
        case IntentType.showAddress:
        case IntentType.receiveAsset:
        case IntentType.showHistory:
        case IntentType.openAddressBook:
        case IntentType.openWalletSettings:
        case IntentType.openMarket:
        case IntentType.openSecurityCenter:
          return UICommandResolver.fallbackUiCommandsForIntent(intent);
        default:
          break;
      }
    }
    return const [];
  }

  Future<AssistantResponse> _handleCexTradeIntent(
    IntentData intent,
    AssistantInputSource source,
    String lang,
  ) async {
    final isBuy = intent.type == IntentType.buyAsset;

    // 1. Exchange orders only on the user's own request — voice, market
    // chat or general chat (D8). Automated signals never place them.
    if (source == AssistantInputSource.automated) {
      final msg = _tr(lang, 'asstCexOnlyOnRequest',
          'CEX trading is only supported on your request: by voice or in chat.');
      return AssistantResponse.info(msg, speechText: msg);
    }

    // 2. Resolve token symbol and handle placeholders
    String? rawSymbol = intent.tokenSymbol;
    String? symbol;
    if (rawSymbol != null) {
      final lowerSym = rawSymbol.toLowerCase();
      if (lowerSym == 'this coin' ||
          lowerSym == 'эту монету' ||
          lowerSym == 'эту' ||
          lowerSym == 'this') {
        symbol = ScreenContextService.instance.focusedSymbol?.toUpperCase();
      } else {
        symbol = rawSymbol.toUpperCase();
      }
    }

    // Resolve slang/aliases if any
    if (symbol != null) {
      final canonicalSym = _assetAliases[symbol.toLowerCase()];
      if (canonicalSym != null) {
        symbol = canonicalSym;
      }
    }

    final mode = AiControlService.instance.settings.mode;
    final modeStr = mode == AiMode.manual
        ? 'manual'
        : mode == AiMode.guarded
            ? 'guarded'
            : 'fullAutonomy';

    // 3. «Советник»: advice only — the user places the order himself. Said
    // before asking for the coin or the amount: the AI never asks for
    // details as if it were going to act (D2).
    if (mode == AiMode.manual) {
      const msg = 'Advisor mode: the AI only advises.';
      if (symbol != null && symbol.isNotEmpty) {
        await MarketMemoryService.instance.record(
          action: isBuy ? 'buy' : 'sell',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'blocked',
          amount: intent.amount,
          priceThen: 0.0,
          reason: msg,
          rawInput: intent.rawInput,
        );
      }
      return _manualExecutionBlockedResponse(lang);
    }

    if (symbol == null || symbol.isEmpty) {
      final msg = _tr(lang, 'asstAskToken', 'Please specify the token.');
      final speech = _tr(lang, 'asstAskTokenSpeech', 'Token?');
      return AssistantResponse.info(msg, speechText: speech);
    }

    // --- «Ручной»: the prefilled order window, the user confirms with PIN ---
    if (mode == AiMode.guarded) {
      if (intent.amount == null) {
        final msg = _tr(lang, 'asstAskAmount', 'Please specify the amount.');
        final speech = _tr(lang, 'asstAskAmountSpeech', 'Amount?');
        return AssistantResponse.info(msg, speechText: speech);
      }

      // The window opens only on an exchange the user has connected and
      // that trades this coin. The market list's price source is not that:
      // it once offered «Binance Spot» with no Binance key at all.
      final venue = await _pickManualExchange(intent, symbol, isBuy, lang);
      if (venue.$2 != null) return venue.$2!;
      final String exchangeId = venue.$1!.exchangeId;
      final String quoteAsset = venue.$1!.quoteAsset;
      final double price = venue.$1!.price;

      double? orderAmount;
      final double amt = intent.amount!;
      if (isBuy) {
        if (intent.isQuantity) {
          orderAmount = amt * price;
        } else {
          orderAmount = amt;
        }
      } else {
        if (amt == -1.0) {
          orderAmount = null;
        } else if (amt < 0.0) {
          orderAmount = null;
        } else if (intent.isQuantity) {
          orderAmount = amt;
        } else {
          orderAmount = amt / price;
        }
      }

      // Not enough on that exchange: say so — in text or by voice, as the
      // request came — and open no window.
      final shortfall = await _manualShortfall(
          exchangeId, quoteAsset, symbol, isBuy, orderAmount);
      if (shortfall != null) {
        final msg =
            '$shortfall ${LocalizationService.instance.t('assistantWindowNotOpened', {
              'default': "I'm not opening the window."
            })}';
        MarketMemoryService.instance.record(
          action: isBuy ? 'buy' : 'sell',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'failed',
          amount: orderAmount,
          priceThen: price,
          reason: shortfall,
          rawInput: intent.rawInput,
        );
        return AssistantResponse.info(msg, speechText: msg);
      }

      final modalPayload = {
        'symbol': symbol,
        'isBuy': isBuy,
        'exchangeId': exchangeId,
        'initialAmount': orderAmount,
        'price': price,
        'quoteAsset': quoteAsset,
      };

      final modalCmd = UICommand(
        type: UICommandType.openModal,
        target: 'cex_trade',
        payload: modalPayload,
      );

      // The prepared window obeys «Открытие окон» like every other.
      if (!_dispatchWindow(modalCmd)) {
        return _windowsBlockedResponse(lang);
      }

      // Async/fire-and-forget record to MarketMemory
      MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: modeStr,
        result: 'opened_preview',
        amount: orderAmount,
        priceThen: price,
        rawInput: intent.rawInput,
      );

      final preparedArgs = {
        'symbol': symbol,
        'exchange': exchangeId.toUpperCase(),
      };
      final msg = isBuy
          ? _tr(
              lang,
              _vk('asstCexBuyPrepared', 'asstCexBuyPreparedF'),
              'Prepared trade modal to buy {symbol} on {exchange}. Please '
              'confirm manually, with the button and your PIN.',
              preparedArgs)
          : _tr(
              lang,
              _vk('asstCexSellPrepared', 'asstCexSellPreparedF'),
              'Prepared trade modal to sell {symbol} on {exchange}. Please '
              'confirm manually, with the button and your PIN.',
              preparedArgs);
      return AssistantResponse.info(
        msg,
        speechText: msg,
        commands: [modalCmd],
      );
    }

    // 4. Resolve exchange («Автономный» only)
    final resolvedInfo = await _resolveBestExchangeAndPrice(symbol);
    if (resolvedInfo == null) {
      final msg = _tr(
          lang,
          'asstCexNoExchange',
          'Could not find a suitable, connected exchange with an active '
              'trading pair for {symbol}.',
          {'symbol': symbol});
      await MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: modeStr,
        result: 'failed',
        amount: intent.amount,
        priceThen: 0.0,
        reason: msg,
        rawInput: intent.rawInput,
      );
      return AssistantResponse.info(msg, speechText: msg);
    }

    final String exchangeId = resolvedInfo['exchangeId'];
    final String quoteAsset = resolvedInfo['quoteAsset'];
    final double price = resolvedInfo['price'];
    final ExchangeExecutionAdapter adapter = resolvedInfo['adapter'];

    // 5. Amount Checks & Conversion Rules («Автономный» only)
    if (intent.amount == null) {
      final msg = _tr(lang, 'asstAskAmount', 'Please specify the amount.');
      final speech = _tr(lang, 'asstAskAmountSpeech', 'Amount?');
      return AssistantResponse.info(msg, speechText: speech);
    }

    // For a buy: the quote value to spend. For a sell: the coins to sell.
    final double amt = intent.amount!;
    final double orderAmount;
    if (isBuy) {
      orderAmount = intent.isQuantity ? amt * price : amt;
    } else {
      final baseBalance = await adapter.fetchAssetBalance(symbol);
      if (amt == -1.0) {
        orderAmount = baseBalance;
      } else if (amt < 0.0) {
        orderAmount = baseBalance * amt.abs();
      } else if (intent.isQuantity) {
        orderAmount = amt;
      } else {
        orderAmount = amt / price;
      }
    }

    final settings = AiControlService.instance.settings;

    // 6. Balance Checks («Автономный» only)
    if (isBuy) {
      final quoteBalance = await adapter.fetchAssetBalance(quoteAsset);
      final minTradeBal = settings.minTradeBalance;
      if (quoteBalance < minTradeBal || quoteBalance < orderAmount) {
        final msg = insufficientFundsText(quoteAsset, quoteBalance, orderAmount,
            exchangeId: exchangeId);
        await MarketMemoryService.instance.record(
          action: 'buy',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'failed',
          amount: orderAmount,
          priceThen: price,
          reason: msg,
          rawInput: intent.rawInput,
        );
        return AssistantResponse.info(msg, speechText: msg);
      }
    } else {
      final baseBalance = await adapter.fetchAssetBalance(symbol);
      if (orderAmount <= 0.0 || baseBalance < orderAmount) {
        final msg = insufficientFundsText(symbol, baseBalance, orderAmount,
            exchangeId: exchangeId);
        await MarketMemoryService.instance.record(
          action: 'sell',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'failed',
          amount: orderAmount,
          priceThen: price,
          reason: msg,
          rawInput: intent.rawInput,
        );
        return AssistantResponse.info(msg, speechText: msg);
      }
    }

    // 7. Policy Limits check («Автономный» only)
    if (!settings.isActive) {
      final msg = _tr(
          lang,
          'asstCexAiInactive',
          'AI trading is blocked: AI permissions were turned off by the '
              'emergency stop or have expired. Renew them in AI Center.');
      await MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: modeStr,
        result: 'blocked',
        amount: orderAmount,
        priceThen: price,
        reason: msg,
        rawInput: intent.rawInput,
      );
      return AssistantResponse.info(msg, speechText: msg);
    }

    final txValueUsdt = isBuy ? orderAmount : orderAmount * price;
    final delegation = DelegationController.instance;

    if (isBuy) {
      if (!delegation.canSpend(txValueUsdt)) {
        final overBudget = _tr(
            lang,
            'asstCexOverBudget',
            'Order value ({value}) exceeds remaining daily budget.',
            {'value': '\$${txValueUsdt.toStringAsFixed(2)}'});
        final msg =
            '$overBudget ${delegation.usageSummary()} ${_raiseHint(lang)}';
        await MarketMemoryService.instance.record(
          action: 'buy',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'blocked',
          amount: orderAmount,
          priceThen: price,
          reason: msg,
          rawInput: intent.rawInput,
        );
        return AssistantResponse.info(msg, speechText: msg);
      }
    }

    // Selling the whole balance (or a share of it) always goes through the
    // order window, even in «Автономный» and with the PIN setting off: one
    // misheard "продай всё" must not dump a position (D8).
    final sellsBalanceShare = !isBuy && amt < 0.0;
    if (sellsBalanceShare) {
      // The order window places the user's own order, which the exchange
      // service checks against no AI rule, so «AI Мандат» (assets, venues)
      // and the AI permissions hold before the AI prepares it, as for every
      // window it prepares (D6). No dollar check: the user's own exchange
      // sell is never stopped by the trading budget (an exit must stay
      // possible), only the AI's own sells count against it.
      final refusal = _aiWindowRefusal(
        kind: AiActionKind.cexOrder,
        asset: symbol,
        target: null,
        venue: exchangeId,
        isBuy: false,
        valueUsd: null,
        source: source,
        lang: lang,
      );
      if (refusal != null) {
        await MarketMemoryService.instance.record(
          action: 'sell',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'blocked',
          amount: orderAmount,
          priceThen: price,
          reason: refusal.speechText,
          rawInput: intent.rawInput,
        );
        return refusal;
      }
      final modalCmd = UICommand(
        type: UICommandType.openModal,
        target: 'cex_trade',
        payload: {
          'symbol': symbol,
          'isBuy': isBuy,
          'exchangeId': exchangeId,
          'initialAmount': orderAmount,
          'price': price,
          'quoteAsset': quoteAsset,
        },
      );
      if (!_dispatchWindow(modalCmd)) {
        final msg = _tr(
            lang,
            'asstCexSellShareNoWindow',
            'Selling all or a share of a balance is confirmed in the order '
                'window, and I cannot open it now: "Open windows" is off. '
                'Open the order yourself on the Market screen.');
        return AssistantResponse.info(msg, speechText: msg);
      }

      await MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: modeStr,
        result: 'opened_preview',
        amount: orderAmount,
        priceThen: price,
        rawInput: intent.rawInput,
      );

      final msg = _tr(
          lang,
          _vk('asstCexSellSharePrepared', 'asstCexSellSharePreparedF'),
          'Prepared trade modal to sell {symbol} on {exchange}. Please '
          'confirm manually: I never sell all or a share of a balance '
          'without you.',
          {'symbol': symbol, 'exchange': exchangeId.toUpperCase()});
      return AssistantResponse.info(
        msg,
        speechText: msg,
        commands: [modalCmd],
      );
    }

    // 8. «Автономный»: through AiActionGate — the card + PIN (the setting ON,
    // the default) or by itself within the limits (OFF); never above a limit
    // or outside «AI Мандат» (D5–D7).
    final amountLabel = isBuy
        ? '${_fmtAmount(orderAmount)} $quoteAsset'
        : '${_fmtAmount(orderAmount)} $symbol (≈ ${txValueUsdt.toStringAsFixed(2)} $quoteAsset)';
    final summary = ExchangeOrderService.aiOrderSummary(
      exchangeId: exchangeId,
      symbol: symbol,
      isBuy: isBuy,
      valueUsd: txValueUsdt,
      title: _cexOrderTitle(isBuy, symbol, exchangeId),
      amountLabel: amountLabel,
      feeLabel: LocalizationService.instance
          .t('aiCexFeeLabel', {'default': '≈0.1% exchange fee'}),
      source: source.name,
    );

    final pre = AiActionGate.instance.precheck(summary);
    if (!pre.mayExecute) {
      final msg = pre.reason ??
          _tr(lang, 'asstCexCannotPlace', 'I cannot place this order.');
      await MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: modeStr,
        result: 'blocked',
        amount: orderAmount,
        priceThen: price,
        reason: msg,
        rawInput: intent.rawInput,
      );
      return AssistantResponse.info(msg, speechText: msg);
    }
    // Another AI money action holds the lock (its card, its PIN step, its
    // order or transaction): say so now, not after a card that never comes.
    if (AiActionGate.instance.isBusy) return _busyResponse(lang);

    Future<AssistantResponse> run({required bool background}) =>
        _runGatedCexOrder(
          summary: summary,
          exchangeId: exchangeId,
          symbol: symbol!,
          isBuy: isBuy,
          orderAmount: orderAmount,
          price: price,
          quoteAsset: quoteAsset,
          source: source,
          modeStr: modeStr,
          lang: lang,
          rawInput: intent.rawInput,
          background: background,
        );

    // The card + PIN may take longer than the 30 s voice turn: never wait
    // for them inside it (D15). The result comes as the order window
    // (success) or a line on the screen, plus «ИИ выполнил: …». Whenever
    // the gate will show the card — the PIN setting, a locked wallet, EPK
    // paused (an exchange order then asks first) — the answer says
    // «подтвердите на экране», never «ставлю ордер».
    final needsCard = _gateWillAskFor(summary);
    if (needsCard) {
      _trackPending(run(background: true).then((_) {}));
      final exchange = _exchangeLabel(exchangeId);
      final orderArgs = {
        'symbol': symbol,
        'exchange': exchange,
        'amount': amountLabel,
      };
      final msg = isBuy
          ? _tr(
              lang,
              'asstCexCardBuy',
              'The order card is on the screen: buy {symbol} on {exchange}, '
                  '{amount}. Confirm it with the button or by saying "yes", '
                  'then enter your PIN.',
              orderArgs)
          : _tr(
              lang,
              'asstCexCardSell',
              'The order card is on the screen: sell {symbol} on {exchange}, '
                  '{amount}. Confirm it with the button or by saying "yes", '
                  'then enter your PIN.',
              orderArgs);
      final speech = _tr(lang, 'asstCardOnScreenSpeech',
          'Please confirm on the screen, then enter your PIN.');
      return AssistantResponse.info(msg, speechText: speech);
    }
    // PIN setting OFF, by voice: the order (several exchange requests)
    // must not run inside the 30 s voice turn either. A turn that times out
    // tells the user to try again while the order still fills, which
    // invites a second order. It is placed after the turn; the result comes
    // as the order window and «ИИ выполнил: …», a failure as a line on the
    // screen. When the checks above (the exchange, the balances) already
    // took most of the turn, it is not placed at all: the answer could come
    // after the voice said «попробуйте снова».
    if (source == AssistantInputSource.voice) {
      if (_tooLateToActUnasked(source)) {
        final tooLate = _tooLateResponse(lang);
        await MarketMemoryService.instance.record(
          action: isBuy ? 'buy' : 'sell',
          symbol: symbol,
          source: source.name,
          aiMode: modeStr,
          result: 'failed',
          amount: orderAmount,
          priceThen: price,
          reason: tooLate.message,
          rawInput: intent.rawInput,
        );
        return tooLate;
      }
      _trackPending(run(background: true).then((_) {}));
      final exchange = _exchangeLabel(exchangeId);
      final orderArgs = {
        'symbol': symbol,
        'exchange': exchange,
        'amount': amountLabel,
      };
      final msg = isBuy
          ? _tr(
              lang,
              'asstCexPlacingBuy',
              'Placing the order: buy {symbol} on {exchange}, {amount}. I will '
                  'show the result in the order window and send a '
                  'notification.',
              orderArgs)
          : _tr(
              lang,
              'asstCexPlacingSell',
              'Placing the order: sell {symbol} on {exchange}, {amount}. I '
                  'will show the result in the order window and send a '
                  'notification.',
              orderArgs);
      final speech = _tr(lang, 'asstCexPlacingSpeech', 'Placing the order.');
      return AssistantResponse.info(msg, speechText: speech);
    }
    return run(background: false);
  }

  /// The gate, then the order, then the report (audit + «ИИ выполнил»).
  /// [background]: nobody waits for the answer (the voice turn has ended),
  /// so a refusal or a failure is also shown as a line on the screen.
  Future<AssistantResponse> _runGatedCexOrder({
    required AiActionSummary summary,
    required String exchangeId,
    required String symbol,
    required bool isBuy,
    required double orderAmount,
    required double price,
    required String quoteAsset,
    required AssistantInputSource source,
    required String modeStr,
    required String lang,
    required String rawInput,
    required bool background,
  }) async {
    final gate = AiActionGate.instance;

    AssistantResponse notDone(String msg, {String memory = 'blocked'}) {
      MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: modeStr,
        result: memory,
        amount: orderAmount,
        priceThen: price,
        reason: msg,
        rawInput: rawInput,
      );
      if (background) _notifyInApp(msg);
      return AssistantResponse.info(msg, speechText: msg);
    }

    AiGateDecision decision;
    try {
      decision = await gate.confirm(summary);
    } catch (e) {
      _log.e('AI order confirmation failed', e);
      return notDone(_tr(lang, 'asstCexConfirmFailed',
          'Could not show the confirmation. No order was placed.'));
    }
    if (!decision.mayExecute) {
      final msg = decision.reason ??
          _tr(lang, 'asstCexNotPlaced', 'No order was placed.');
      return notDone(msg,
          memory: decision.outcome == AiGateOutcome.cancelled
              ? 'cancelled'
              : 'blocked');
    }
    if (!decision.matches(summary)) {
      gate.release(decision);
      return notDone(_tr(lang, 'asstCexConfirmMismatch',
          'The confirmation does not match this order. No order was placed.'));
    }

    ExchangeOrderResult orderResult;
    try {
      orderResult = await ExchangeOrderService.instance.placeMarketOrder(
        exchangeId: exchangeId,
        symbol: symbol,
        isBuy: isBuy,
        amount: orderAmount,
        price: price,
        source: source.name,
        aiGate: decision,
      );
    } catch (e) {
      orderResult = ExchangeOrderResult(
          isSuccess: false, errorMessage: 'Execution error: $e');
    }

    try {
      await gate.reportExecuted(
        summary,
        decision,
        success: orderResult.isSuccess,
        detail: orderResult.isSuccess
            ? (orderResult.orderId == null ? null : '#${orderResult.orderId}')
            : orderResult.errorMessage,
        historyId: orderResult.historyId,
      );
    } catch (e) {
      _log.w('AI order report failed: $e');
      gate.release(decision);
    }

    if (orderResult.isSuccess) {
      final successMsg = _tr(lang, 'asstCexOrderDone',
          'Order executed successfully on {exchange}! Order ID: {orderId}', {
        'exchange': exchangeId.toUpperCase(),
        'orderId': '${orderResult.orderId}',
      });

      final speechMsg =
          _tr(lang, 'asstCexOrderDoneSpeech', 'Order executed, happy trading.');

      final modalCmd = UICommand(
        type: UICommandType.openModal,
        target: 'cex_trade',
        payload: {
          'symbol': symbol,
          'isBuy': isBuy,
          'exchangeId': exchangeId,
          'initialAmount': orderAmount,
          'price': price,
          'quoteAsset': quoteAsset,
          'isSuccess': true,
          'orderId': orderResult.orderId,
          'executedQty': orderResult.executedQty,
          'executedPrice': orderResult.executedPrice,
          if (orderResult.historyId != null) 'historyId': orderResult.historyId,
        },
      );
      // The result window obeys «Открытие окон»; the notification and the
      // history entry are there either way. After the turn (background)
      // without the window, a line on the screen says it too.
      final shown = _dispatchWindow(modalCmd);
      if (background && !shown) _notifyInApp(successMsg);

      return AssistantResponse(
        message: successMsg,
        speechText: speechMsg,
        type: ResponseType.info,
        uiCommands: shown ? [modalCmd] : const [],
      );
    }

    final failure = _cexFailureResponse(
      orderResult.errorMessage ?? '',
      code: orderResult.errorCode,
      minOrderUsd: orderResult.minOrderUsd,
      lang: lang,
      exchangeId: exchangeId,
      orderAmount: orderAmount,
    );
    if (background) _notifyInApp(failure.speechText);
    return failure;
  }

  /// A failed exchange order, said in the user's language.
  AssistantResponse _cexFailureResponse(
    String raw, {
    String? code,
    double? minOrderUsd,
    required String lang,
    required String exchangeId,
    required double orderAmount,
  }) {
    final String displayMsg;
    final String speechMsg;

    // Guardian's own refusals carry a code; the text checks below are for
    // the exchanges' own error messages (English API texts).
    // Min notional / minimum order value
    if (code == ExchangeOrderError.minOrder ||
        raw.contains('below the minimum required') ||
        raw.contains('minNotional') ||
        raw.contains('MIN_NOTIONAL')) {
      final minMatch = RegExp(r'\$(\d+(?:\.\d+)?)').allMatches(raw).toList();
      final minVal = minOrderUsd != null
          ? minOrderUsd.toStringAsFixed(minOrderUsd % 1 == 0 ? 0 : 2)
          : (minMatch.length >= 2 ? minMatch[1].group(1) : '5');
      displayMsg = _tr(lang, 'asstCexMinOrder',
          'Minimum order amount is {min}.', {'min': '\$$minVal'});
      speechMsg = _tr(
          lang,
          'asstCexMinOrderSpeech',
          'Cannot buy for {amount} dollars. Minimum is {min} dollars.',
          {'amount': orderAmount.toStringAsFixed(0), 'min': '$minVal'});
    }
    // Insufficient balance
    else if (code == ExchangeOrderError.insufficient ||
        raw.contains('Insufficient') ||
        raw.contains('баланс меньше')) {
      displayMsg = _tr(
          lang, 'asstCexInsufficient', 'Insufficient balance for this order.');
      speechMsg = _tr(lang, 'asstCexInsufficientSpeech',
          'Not enough balance for this order.');
    }
    // Daily budget exceeded
    else if (code == ExchangeOrderError.dailyLimit ||
        raw.contains('daily budget') ||
        raw.contains('dailyLimit')) {
      final why =
          _tr(lang, 'asstCexDailyExceeded', 'Daily trading limit exceeded.');
      displayMsg = '$why ${_raiseHint(lang)}';
      speechMsg = displayMsg;
    }
    // Policy / AI limits block
    else if (code == ExchangeOrderError.policyBlocked ||
        raw.contains('Blocked by AI Policy') ||
        raw.contains('Kill Switch')) {
      final why = _tr(
          lang, 'asstCexPolicyBlocked', 'Order blocked by security policy.');
      displayMsg = '$why ${_raiseHint(lang)}';
      speechMsg = displayMsg;
    }
    // Per-tx limit
    else if (raw.contains('single transaction limit') ||
        raw.contains('perTxLimit')) {
      final why = _tr(lang, 'asstCexPerTxExceeded',
          'Amount exceeds per-transaction limit.');
      displayMsg = '$why ${_raiseHint(lang)}';
      speechMsg = displayMsg;
    }
    // Symbol not found
    else if (code == ExchangeOrderError.pairMissing ||
        raw.contains('does not exist')) {
      displayMsg = _tr(
          lang,
          'asstCexPairNotFound',
          'Trading pair not found on {exchange}.',
          {'exchange': exchangeId.toUpperCase()});
      speechMsg = displayMsg;
    }
    // Fallback
    else {
      displayMsg = _tr(lang, 'asstCexFailed', 'Failed to execute order.');
      speechMsg = displayMsg;
    }

    return AssistantResponse(
      message: '$displayMsg${raw.isNotEmpty ? '\n\n$raw' : ''}',
      speechText: speechMsg,
      type: ResponseType.error,
    );
  }

  static String _exchangeLabel(String exchangeId) =>
      switch (exchangeId.toLowerCase()) {
        'mexc' => 'MEXC',
        'binance' => 'Binance',
        'gateio' || 'gate.io' => 'Gate.io',
        'okx' => 'OKX',
        _ => exchangeId.toUpperCase(),
      };

  /// The card / notification title, in the app language.
  static String _cexOrderTitle(bool isBuy, String symbol, String exchangeId) {
    final ex = _exchangeLabel(exchangeId);
    final t = LocalizationService.instance;
    return isBuy
        ? t.t('aiCexBuyTitle', {
            'symbol': symbol,
            'exchange': ex,
            'default': 'Buy $symbol on $ex',
          })
        : t.t('aiCexSellTitle', {
            'symbol': symbol,
            'exchange': ex,
            'default': 'Sell $symbol on $ex',
          });
  }

  /// 20 → '20', 0.5 → '0.5', 0.00012345 → '0.00012345'.
  static String _fmtAmount(double v) {
    if (v == 0) return '0';
    final digits = v.abs() >= 1 ? 4 : 8;
    var s = v.toStringAsFixed(digits);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '');
      if (s.endsWith('.')) s = s.substring(0, s.length - 1);
    }
    return s;
  }

  /// Words that name an exchange in a request or an answer.
  static const _exchangeWords = {
    'mexc': ['mexc', 'мекс', 'мэкс'],
    'binance': ['binance', 'бинанс', 'байнанс'],
    'gateio': ['gate', 'гейт'],
    'okx': ['okx', 'окх', 'окекс'],
  };

  /// The exchange [text] names, or null.
  static String? _namedExchange(String text) {
    final lower = text.toLowerCase();
    for (final e in _exchangeWords.entries) {
      if (e.value.any((w) => RegExp('(^|[^a-zа-яё])$w').hasMatch(lower))) {
        return e.key;
      }
    }
    return null;
  }

  /// Connected exchanges that trade [symbol], with its price there. A price
  /// comes from that exchange's own live ticker, never from another venue.
  Future<List<_ExchangeQuote>> _connectedExchangeQuotes(String symbol) async {
    final out = <_ExchangeQuote>[];
    for (final ex in const ['mexc', 'binance', 'gateio', 'okx']) {
      if (!await ExchangeAccountStore.instance.isConnected(ex)) continue;
      var quoteAsset = 'USDT';
      if (ex == 'okx') {
        // No OKX tickers loaded yet means no OKX price: never wait for a
        // REST refresh inside the user's request.
        if (OkxExchangeService.instance.currentTickers.isEmpty) continue;
        try {
          final region =
              await ExchangeAccountStore.instance.getOkxRegion() ?? 'global';
          final pair =
              await OkxExchangeService.instance.findBestPair(symbol, region);
          if (pair == null || !pair.contains('-')) continue;
          quoteAsset = pair.split('-')[1];
        } catch (_) {
          continue;
        }
      }
      final price = _resolveLivePrice(
              exchangeId: ex, baseSymbol: symbol, quoteAsset: quoteAsset) ??
          _snapshotPrice(ex, symbol, quoteAsset);
      if (price == null || price <= 0) continue;
      out.add(_ExchangeQuote(ex, quoteAsset, price));
    }
    return out;
  }

  /// The price of [base]/[quote] in [exchangeId]'s own ticker snapshot.
  static double? _snapshotPrice(String exchangeId, String base, String quote) {
    ExchangeId? id;
    for (final e in ExchangeId.values) {
      if (e.name == exchangeId) id = e;
    }
    if (id == null) return null;
    for (final t in ExchangeRegistry.instance.serviceFor(id).currentTickers) {
      if (t.baseAsset.toUpperCase() == base.toUpperCase() &&
          t.quoteAsset.toUpperCase() == quote.toUpperCase() &&
          t.lastPrice > 0) {
        return t.lastPrice;
      }
    }
    return null;
  }

  /// «Ручной»: the exchange for the prepared order window. One connected
  /// exchange with the coin is used; several are asked about once; none is
  /// explained and no window opens. A named exchange is used only when it is
  /// connected and trades the coin. Returns the venue, or the answer to give
  /// instead of a window.
  /// "Not enough USDT on MEXC: you have 2.15, need 5." when the exchange
  /// clearly lacks what the prepared order needs; null when it is enough or
  /// the balance cannot be read (the window then shows it).
  Future<String?> _manualShortfall(String exchangeId, String quoteAsset,
      String symbol, bool isBuy, double? orderAmount) async {
    if (orderAmount == null || !(orderAmount > 0)) return null;
    final asset = isBuy ? quoteAsset : symbol;
    try {
      double? have;
      if (isBuy &&
          asset.toUpperCase() == 'USDT' &&
          exchangeId.toLowerCase() != 'okx') {
        // null here means "could not read", unlike the adapters' 0.
        have = await ExchangeAccountStore.instance
            .fetchUsdtBalance(exchangeId)
            .timeout(const Duration(seconds: 8));
      }
      if (have == null) {
        final adapter = ExchangeOrderService.instance.adapterFor(exchangeId);
        if (adapter == null) return null;
        final b = await adapter
            .fetchAssetBalance(asset)
            .timeout(const Duration(seconds: 8));
        // These reads also return 0 on a failure: only a positive
        // answer is a known balance.
        have = b > 0 ? b : null;
      }
      if (have == null || !exceedsBalance(orderAmount, have)) return null;
      return insufficientFundsText(asset, have, orderAmount,
          exchangeId: exchangeId);
    } catch (_) {
      return null;
    }
  }

  Future<(_ExchangeQuote?, AssistantResponse?)> _pickManualExchange(
    IntentData intent,
    String symbol,
    bool isBuy,
    String lang,
  ) async {
    AssistantResponse say(String msg) =>
        AssistantResponse.info(msg, speechText: msg);
    final quotes = await _connectedExchangeQuotes(symbol);

    String? wanted;
    final chosen = _exchangeChosenFor;
    if (chosen != null && chosen.$1 == intent.rawInput) {
      _exchangeChosenFor = null;
      wanted = chosen.$2;
    } else {
      wanted = _namedExchange(intent.rawInput);
    }

    if (wanted != null) {
      for (final q in quotes) {
        if (q.exchangeId == wanted) return (q, null);
      }
      final label = _exchangeLabel(wanted);
      final connected = await ExchangeAccountStore.instance.isConnected(wanted);
      return (
        null,
        say(connected
            ? _tr(
                lang,
                'asstCexNoPriceOn',
                'No {symbol} price on {exchange} right now; no window opened.',
                {'symbol': symbol, 'exchange': label})
            : _tr(
                lang,
                'asstCexNotConnected',
                '{exchange} is not connected; no window opened. To connect: '
                    'Market → {exchange} → API key.',
                {'exchange': label})),
      );
    }

    if (quotes.length == 1) return (quotes.single, null);

    if (quotes.length > 1) {
      _pendingFollowUp = _PendingFollowUp.exchange(
        input: intent.rawInput,
        exchanges: [for (final q in quotes) q.exchangeId],
        ru: lang.startsWith('ru'),
      );
      final names = [for (final q in quotes) _exchangeLabel(q.exchangeId)];
      final or = _tr(lang, 'asstOr', 'or');
      final list = names.length == 2
          ? '${names[0]} $or ${names[1]}'
          : '${names.sublist(0, names.length - 1).join(', ')} $or ${names.last}';
      return (
        null,
        say(isBuy
            ? _tr(
                lang,
                'asstCexWhichExchangeBuy',
                'Which exchange should I buy {symbol} on: {list}?',
                {'symbol': symbol, 'list': list})
            : _tr(
                lang,
                'asstCexWhichExchangeSell',
                'Which exchange should I sell {symbol} on: {list}?',
                {'symbol': symbol, 'list': list})),
      );
    }

    final connected = <String>[
      for (final ex in const ['mexc', 'binance', 'gateio', 'okx'])
        if (await ExchangeAccountStore.instance.isConnected(ex))
          _exchangeLabel(ex),
    ];
    return (
      null,
      say(connected.isEmpty
          ? _tr(
              lang,
              'asstCexNoneConnected',
              'No exchange is connected; no window opened. To connect: Market '
                  '→ an exchange → API key.')
          : _tr(
              lang,
              'asstCexNoPriceConnected',
              'No {symbol} price on your connected exchanges ({exchanges}) '
                  'right now; no window opened.',
              {'symbol': symbol, 'exchanges': connected.join(', ')})),
    );
  }

  Future<Map<String, dynamic>?> _resolveBestExchangeAndPrice(
      String tokenSymbol) async {
    final settings = AiControlService.instance.settings;
    final candidates = ['mexc', 'gateio', 'binance', 'okx'];
    for (final ex in candidates) {
      if (!settings.activeSources.contains(ex)) continue;
      final isConnected = await ExchangeAccountStore.instance.isConnected(ex);
      if (!isConnected) continue;
      final adapter = ExchangeOrderService.instance.adapterFor(ex);
      if (adapter == null) continue;

      String quoteAsset = 'USDT';
      if (ex == 'okx') {
        final region =
            await ExchangeAccountStore.instance.getOkxRegion() ?? 'global';
        final okxPair =
            await OkxExchangeService.instance.findBestPair(tokenSymbol, region);
        if (okxPair == null) continue;
        quoteAsset = okxPair.split('-')[1];
      }
      final price = _resolveLivePrice(
          exchangeId: ex, baseSymbol: tokenSymbol, quoteAsset: quoteAsset);
      if (price == null || price <= 0.0) continue;

      return {
        'exchangeId': ex,
        'quoteAsset': quoteAsset,
        'price': price,
        'adapter': adapter,
      };
    }
    return null;
  }

  double? _resolveLivePrice({
    required String exchangeId,
    required String baseSymbol,
    required String quoteAsset,
  }) {
    final live = MarketLiveEngine.instance;
    final ex = exchangeId.toLowerCase();
    final base = baseSymbol.toUpperCase();
    final quote = quoteAsset.toUpperCase();
    final pairStr = '$base$quote';
    final key = MarketLiveEngine.key(ex, pairStr);
    final ticker = live.latestByKey(key);
    if (ticker != null && ticker.lastPrice > 0) {
      return ticker.lastPrice;
    }
    return null;
  }

  /// A buy or a sell of a wallet (non-exchange) coin, from any source.
  ///
  /// «Советник»: the plan as advice only. «Ручной»: the prefilled trade
  /// window with the quote requested; the user confirms with the PIN.
  /// «Автономный»: the swap is built on the active network and carried out
  /// through [AiActionGate] (voice / market chat) or shown as a preview
  /// card the chat carries out (general chat). Selling all or a share of a
  /// balance keeps the window (C13); a coin the app cannot resolve reliably
  /// opens the prefilled window (D17); a refusal over a limit never does.
  static String _sellShareInWindow(String lang) => _tr(
      lang,
      'asstSellShareInWindow',
      'Selling all or a share of a balance is confirmed in the window.');

  Future<AssistantResponse> _handleOnChainTradeIntent(
    IntentData intent,
    String lang, {
    required AssistantInputSource source,
    MarketAsset? asset,
  }) async {
    final symbol = intent.tokenSymbol!.toUpperCase();
    final markets = MarketDataService.instance.cachedMarkets;
    var resolved = asset ??
        markets.cast<MarketAsset?>().firstWhere(
              (a) => a!.symbol.toUpperCase() == symbol,
              orElse: () => null,
            );

    // A real price only: never size a trade from a guessed one.
    final focus = ScreenContextService.instance;
    final focusedPrice = focus.focusedSymbol?.toUpperCase() == symbol
        ? focus.focusedPrice
        : null;
    final double? realPrice = (resolved != null && resolved.price > 0)
        ? resolved.price
        : ((focusedPrice != null && focusedPrice > 0) ? focusedPrice : null);

    if (resolved == null) {
      // For the plan text only.
      final price = realPrice ?? 1.0;
      resolved = MarketAsset(
        id: 'dummy-${symbol.toLowerCase()}',
        symbol: symbol,
        name: symbol,
        imageUrl: '',
        price: price,
        change24h: 0.0,
        marketCap: 0.0,
        volume: 0.0,
        rank: 999,
        sparkline: const [],
        high24h: price,
        low24h: price,
        change7d: 0.0,
        change30d: 0.0,
        networkGroup: 'Ethereum',
        sourceId: 'coingecko',
        sourcePair: '',
        sourceUpdatedAt: DateTime.now(),
      );
    }

    final aiSettings = AiControlService.instance.settings;
    final direction = intent.type == IntentType.sellAsset
        ? TradingDirection.sell
        : TradingDirection.buy;
    final isBuy = direction == TradingDirection.buy;

    final plan = TradingPlanBuilder.build(
      asset: resolved,
      direction: direction,
      settings: aiSettings,
    );

    final fullPlan = _buildTradingPlanBriefing(plan, lang, short: false);
    final voicePlan = _buildTradingPlanBriefing(plan, lang, short: true);

    if (aiSettings.mode == AiMode.manual) {
      return AssistantResponse.info(fullPlan + _advisorPlanNote(lang),
          speechText: voicePlan);
    }

    final amount = intent.amount;
    // «всё» / «половину» come as -1 / -0.5 (MarketVoiceBrain).
    final sellsShare = !isBuy && amount != null && amount < 0;
    String note = '';

    if (aiSettings.mode == AiMode.fullAutonomy &&
        source != AssistantInputSource.automated) {
      AutomationIntentBlocked? blocked;
      if (amount != null && amount > 0) {
        final built = AutomationIntentBuilder.buildTrade(
          symbol: symbol,
          isBuy: isBuy,
          amountUsd: intent.isQuantity ? null : amount,
          quantity: intent.isQuantity ? amount : null,
          priceUsd: realPrice,
        );
        if (built is AutomationIntentReady) {
          final preview = await _controller.requestSwapPreview(built.intent);
          if (source == AssistantInputSource.generalChat) {
            // The chat shows the preview card and carries it out through
            // the gate; a refusal is said with its reason.
            if (preview.type == ResponseType.preview &&
                preview.swapPlan != null) {
              // No USD value: the user confirms it in the prefilled window
              // (D17).
              final window = _chatUnknownValueWindow(
                  preview, built.intent, lang,
                  preface: fullPlan);
              if (window != null) return window;
              return _enhanceForVoice(preview,
                  languageCode: lang, displayPreface: fullPlan);
            }
            return _refusalFrom(preview, lang, preface: fullPlan);
          }
          return _headlessFromPreview(preview,
              source: source,
              lang: lang,
              preface: fullPlan,
              intent: built.intent);
        }
        if (built is AutomationIntentBlocked) blocked = built;
      }

      // The AI does not carry it out itself; its prefilled window is the
      // user's own. So the window opens only for what the AI cannot do
      // reliably (D17: the coin cannot be resolved reliably, no price, no
      // stablecoin or balance) and for selling all / a share (C13) — never
      // around «AI Мандат» or a limit (D6): those are refused with the
      // reason and the «Политика» hint, and nothing opens. The AI
      // permissions off or a paused EPK open nothing either; the answer
      // says the user can do it in the wallet window ([_aiWindowRefusal]).
      // A sold quantity without a market price is valued at the coin's
      // portfolio price, as the controller does (the window fills that
      // quantity below). A bought quantity without one fills no amount.
      final double? valueUsd;
      if (amount == null || amount <= 0) {
        valueUsd = null;
      } else if (intent.isQuantity) {
        valueUsd = realPrice != null
            ? amount * realPrice
            : (isBuy ? null : _payingValueUsd(symbol, amount));
      } else {
        valueUsd = amount;
      }
      final refusal = _aiWindowRefusal(
        kind: isBuy ? AiActionKind.onChainBuy : AiActionKind.onChainSell,
        asset: isBuy ? null : symbol,
        target: isBuy ? symbol : null,
        valueUsd: valueUsd,
        source: source,
        lang: lang,
      );
      final refusedWhy = refusal != null
          ? refusal.speechText
          : (blocked != null && blocked.outsideMandate
              ? _withRaiseHint(blocked.reason)
              : null);
      if (refusedWhy != null) {
        MarketMemoryService.instance.record(
          action: isBuy ? 'buy' : 'sell',
          symbol: symbol,
          source: source.name,
          aiMode: aiSettings.mode.name,
          result: 'blocked',
          amount: amount,
          priceThen: realPrice,
          reason: refusedWhy,
          rawInput: intent.rawInput,
        );
        return AssistantResponse.info(_withPreface(fullPlan, refusedWhy),
            speechText: refusedWhy);
      }

      if (blocked != null) {
        final why = blocked.reason;
        final cannot = _tr(
            lang,
            _vk('asstCannotDoSelfOpening', 'asstCannotDoSelfOpeningF'),
            "I can't carry this out myself ({why}). Opening the filled-in "
            'window: confirm it with your PIN.',
            {'why': why});
        note = '\n\n$cannot';
      } else if (sellsShare) {
        note = '\n\n${_sellShareInWindow(lang)}';
      }
    } else if (sellsShare) {
      note = '\n\n${_sellShareInWindow(lang)}';
    }

    // «Ручной» (and the fallbacks above): the prefilled window + quote.
    final commands = <UICommand>[
      UICommand(
        type: UICommandType.showTradingPlan,
        payload: {'plan': plan},
      ),
      UICommand(
        type: UICommandType.openModal,
        target: isBuy ? 'wallet_buy' : 'wallet_sell',
      ),
    ];

    if (!isBuy) {
      commands.add(UICommand(
        type: UICommandType.selectToken,
        target: 'swap_from_token',
        payload: {'symbol': symbol},
      ));
      commands.add(const UICommand(
        type: UICommandType.selectToken,
        target: 'swap_to_token',
        payload: {'symbol': 'USDT'},
      ));
    } else {
      commands.add(const UICommand(
        type: UICommandType.selectToken,
        target: 'swap_from_token',
        payload: {'symbol': 'USDT'},
      ));
      commands.add(UICommand(
        type: UICommandType.selectToken,
        target: 'swap_to_token',
        payload: {'symbol': symbol},
      ));
    }

    // The amount field is in the FROM token: USDT for a buy, the coin for
    // a sell. Dollars and coins are converted with a real price only.
    double? fill;
    if (amount != null && amount > 0) {
      if (isBuy) {
        fill = intent.isQuantity
            ? (realPrice != null ? amount * realPrice : null)
            : amount;
      } else {
        fill = intent.isQuantity
            ? amount
            : (realPrice != null ? amount / realPrice : null);
      }
    }
    if (fill != null && fill > 0 && fill.isFinite) {
      commands.add(UICommand(
        type: UICommandType.fillField,
        target: 'swap_amount',
        payload: {'value': _fmtAmount(fill)},
      ));
      // «Ручной» prepares everything: the quote is requested too.
      commands.add(const UICommand(
        type: UICommandType.executeAction,
        target: 'wallet_swap_quote',
      ));
    }

    final permCmds = _windowBundle(commands);
    if (permCmds.isNotEmpty) {
      UICommandBus.instance.dispatchAll(permCmds);
      MarketMemoryService.instance.record(
        action: isBuy ? 'buy' : 'sell',
        symbol: symbol,
        source: source.name,
        aiMode: aiSettings.mode.name,
        result: 'opened_form',
        amount: amount,
        priceThen: realPrice,
        rawInput: intent.rawInput,
      );
    }
    final opened = permCmds.any((c) => c.type == UICommandType.openModal);
    if (!opened) {
      final blocked = _tr(
          lang,
          _vk('asstTradeWindowBlocked', 'asstTradeWindowBlockedF'),
          'I cannot open the window myself: "Open windows" is off in AI '
          'Center. Open the buy or sell window in the wallet yourself.');
      note = '\n\n$blocked';
    } else if (note.isEmpty) {
      final opening = _tr(lang, 'asstOpeningFilledWindowPin',
          'Opening the filled-in window. Confirm it with your PIN.');
      note = '\n\n🛡️ $opening';
    }

    return AssistantResponse.info(
      fullPlan + note,
      speechText: voicePlan,
      commands: permCmds,
    );
  }
}

/// Per-turn trace for [GuardianAssistantService.process]: whether the LLM
/// was asked (it keeps its own history of that turn).
/// What the model read from a turn ([GuardianAssistantService._understandFirst]).
/// Nothing set: a question (or nothing to act on) — the rules answer as
/// before, without asking the trade resolver again.
class _Understood {
  /// Said at once: a question back, or why an amount could not be worked out.
  final AssistantResponse? response;

  /// A transfer or a swap, in place of the rules' reading.
  final IntentData? intent;

  /// A buy or a sell.
  final IntentData? trade;

  /// Another request in plain words: the turn runs again on it.
  final String? command;

  /// Only fill the open window, do not carry the operation out.
  final bool fillWindow;

  /// Said before the result («Чтобы получить не меньше 1 USDC, …»).
  final String? preface;

  const _Understood({
    this.response,
    this.intent,
    this.trade,
    this.command,
    this.fillWindow = false,
    this.preface,
  });
}

class _TurnTrace {
  static const Symbol zoneKey = #guardianAssistantTurn;

  bool askedLlm = false;

  /// Started when [GuardianAssistantService.process] was called.
  final Stopwatch clock = Stopwatch()..start();

  /// The turn of the [GuardianAssistantService.process] call running now,
  /// or null outside one.
  static _TurnTrace? get current => Zone.current[zoneKey] as _TurnTrace?;
}

enum _FollowUpKind { balance, network, recipient, exchange }

/// A connected exchange that trades a coin, and the coin's price there.
class _ExchangeQuote {
  const _ExchangeQuote(this.exchangeId, this.quoteAsset, this.price);
  final String exchangeId;
  final String quoteAsset;
  final double price;
}

/// The one question the assistant asked last turn, waiting for its answer.
class _PendingFollowUp {
  _PendingFollowUp.balance({required this.ru})
      : kind = _FollowUpKind.balance,
        input = '',
        networks = const [],
        contacts = const [],
        exchanges = const [];

  _PendingFollowUp.network({
    required this.input,
    required this.networks,
    required this.ru,
  })  : kind = _FollowUpKind.network,
        contacts = const [],
        exchanges = const [];

  _PendingFollowUp.recipient({
    required this.input,
    required this.contacts,
    required this.ru,
  })  : kind = _FollowUpKind.recipient,
        networks = const [],
        exchanges = const [];

  _PendingFollowUp.exchange({
    required this.input,
    required this.exchanges,
    required this.ru,
  })  : kind = _FollowUpKind.exchange,
        networks = const [],
        contacts = const [];

  final _FollowUpKind kind;

  /// The request that continues once the answer arrives.
  final String input;

  /// Network choices (chain keys), in the order they were offered.
  final List<String> networks;

  /// Contact choices, in the order they were offered.
  final List<AddressEntry> contacts;

  /// Exchange ids, in the order they were offered.
  final List<String> exchanges;

  final bool ru;
  final DateTime at = DateTime.now();

  bool get expired =>
      DateTime.now().difference(at) > const Duration(minutes: 3);
}
