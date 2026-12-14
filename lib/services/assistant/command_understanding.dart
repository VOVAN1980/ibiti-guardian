// «Обменяй USDT на USDC, но чтобы в итоге я получил 1 USDC» (2026-12-14, on
// the phone, «Автономный»): hand-written rules read the message before the
// model did. With the swap window open, one rule saw «поставь» and a coin
// and put 1 USDC on the paying side; the general chat understood the wish
// but had no way to carry it out and sent the owner to do it himself.
//
// Now the model reads the WHOLE message first, with what is on the screen,
// the wallet's coins, the contacts and the last turns, and returns one
// command. The app checks it and carries it out the same way as before
// («AI Мандат», limits, the AI card, the PIN). The rules stay for when the
// model is not reachable.

/// What the owner asked for, as the model read it.
enum UnderstoodAction { swap, send, buy, sell, app, question, unclear }

/// What an amount counts.
enum UnderstoodAmount { pay, receive, usd, quantity, all, half }

/// One command the model read from a message. Only the fields of its
/// [action] are set; everything is checked again by the app.
class UnderstoodCommand {
  final UnderstoodAction action;

  /// Swap: the coin given away and the coin received.
  final String? pay;
  final String? receive;

  /// Send: the coin sent. Buy / sell: the coin bought or sold.
  final String? token;

  final double? amount;
  final UnderstoodAmount? amountIs;

  /// Send: a contact's name as the model matched it, or an address.
  final String? recipient;

  /// Buy / sell: the exchange named, lower case.
  final String? exchange;

  /// A swap / send window is open and the owner only asks to put values
  /// into it, not to carry the operation out.
  final bool fillWindow;

  /// [UnderstoodAction.app]: the request as one plain Russian command.
  final String? command;

  /// [UnderstoodAction.unclear]: the one question to ask.
  final String? ask;

  const UnderstoodCommand({
    required this.action,
    this.pay,
    this.receive,
    this.token,
    this.amount,
    this.amountIs,
    this.recipient,
    this.exchange,
    this.fillWindow = false,
    this.command,
    this.ask,
  });

  /// A coin as the app names it: «USDT», «BNB». Anything else is dropped.
  static String? _ticker(Object? raw) {
    if (raw is! String) return null;
    final t = raw.trim().toUpperCase();
    return RegExp(r'^[A-Z0-9]{2,10}$').hasMatch(t) ? t : null;
  }

  static String? _text(Object? raw, {int max = 160}) {
    if (raw is! String) return null;
    final t = raw.trim();
    if (t.isEmpty || t.length > max) return null;
    return t;
  }

  static double? _amount(Object? raw) {
    final v = raw is num
        ? raw.toDouble()
        : (raw is String ? double.tryParse(raw.replaceAll(',', '.')) : null);
    if (v == null || !v.isFinite || v <= 0) return null;
    return v;
  }

  /// Null when [json] is not a command of this shape (another reply, a
  /// mocked answer of a different request): the rules decide then.
  static UnderstoodCommand? fromJson(Map<String, dynamic> json) {
    final name = json['action'];
    if (name is! String) return null;
    final action =
        UnderstoodAction.values.where((a) => a.name == name.trim()).firstOrNull;
    if (action == null) return null;
    final amountIsName = json['amountIs'];
    final amountIs = amountIsName is String
        ? UnderstoodAmount.values
            .where((a) => a.name == amountIsName.trim())
            .firstOrNull
        : null;
    final exchange = _text(json['exchange'], max: 20)?.toLowerCase();
    return UnderstoodCommand(
      action: action,
      pay: _ticker(json['pay']),
      receive: _ticker(json['receive']),
      token: _ticker(json['token'] ?? json['symbol']),
      amount: _amount(json['amount']),
      amountIs: amountIs,
      recipient: _text(json['recipient'], max: 80),
      exchange: const ['mexc', 'binance', 'gateio', 'okx'].contains(exchange)
          ? exchange
          : null,
      fillWindow: json['fillWindow'] == true,
      command: _text(json['command']),
      ask: _text(json['ask'], max: 240),
    );
  }

  /// The instructions for the model. [context] is [contextBlock]'s text.
  static String systemPrompt(String context) => '''
You read ONE message from the owner of the IBITI Guardian crypto wallet app
and turn it into ONE app command. You do not chat: you only return JSON.

Read the WHOLE message and its meaning, the way a person would: slang,
Russian coin names (юсдт = USDT, юсдс / юсдиси = USDC, бнб = BNB, эфир = ETH,
биток / биткоин = BTC, солана = SOL, трон = TRX, тезер = USDT), typos, voice
recognition errors, any word order. Words like "чтобы получить 1 USDC",
"чтобы в итоге было 1 USDC", "so I get exactly 1 USDC" make the amount the
coin the owner RECEIVES.

ACTIONS
- "swap": exchange one coin for another in the wallet (обменяй, поменяй,
  свапни, конвертируй, "сделай так, чтобы у меня было N X"). pay = the coin
  given, receive = the coin received, amount with amountIs: "pay" (amount of
  the pay coin), "receive" (amount of the receive coin to get) or "usd"
  (a dollar value).
- "send": a transfer to someone (отправь, переведи, скинь, перекинь, закинь,
  кинь, send). token, amount with amountIs "pay" (coins) or "usd" (dollars,
  баксы), recipient = the contact's name exactly as written in CONTACTS when
  one matches (any case, Russian or Latin letters, with or without «мой»), or
  the address when the owner typed one.
- "buy" / "sell": buy or sell a coin (купи, продай, слей). token; amount with
  amountIs "usd" ("купи BTC на 10 долларов"), "quantity" ("купи 2 SOL"),
  "all" (всё) or "half" (половину) with amount null; exchange when named
  (mexc, binance, gateio, okx).
- "app": any other request to the app: open a screen or a window, show the
  balance, the address, the history, the risks, Safe Scan, Panic, revoke,
  stop-loss, take-profit, a price alert, trusted addresses, the watchlist,
  settings, the AI mode, limits. command = the same request as one short,
  plain Russian command, keeping coins, numbers and names, e.g. "открой
  рынок", "покажи баланс", "покажи баланс USDT", "покажи мой адрес", "покажи
  историю", "сканируй кошелёк", "паника", "открой адресную книгу", "открой
  политику", "открой ИИ-центр", "покажи доверенные адреса", "открой окно
  отправки", "открой обмен", "поставь стоп-лосс BTC 60000", "поставь алерт
  ETH 3000".
- "question": a question, advice, an opinion, small talk, feelings or a story
  about the past ("я вчера отправил…", "стоит ли покупать?", "что такое Safe
  Scan?", "сколько стоит BTC?"). Nothing is done.
- "unclear": you cannot tell what is wanted. ask = one short question in the
  language of the message.

RULES
- Use the context: the open window and the coins selected in it, the coin on
  the screen, the last turns ("сделай это", "давай", "ещё раз", "нет, в
  USDC" refer to them). A coin left out while a swap window is open is the
  one selected there.
- fillWindow = true only when a swap or send window is open and the owner
  only asks to put values into it (поставь, вставь, укажи, введи, выбери)
  rather than to do the operation.
- Never invent a coin, an amount or a recipient: what was not said and is
  not in the context is null. A recipient is only a contact from CONTACTS or
  an address typed in the message.
- Coins are tickers in upper case (USDT, USDC, BNB). Amounts are numbers:
  "пять" = 5, "полтинник" = 50, "сотка" = 100, "косарь" = 1000, "1,5" = 1.5.

Return ONLY this JSON object, no other text:
{"action":"swap|send|buy|sell|app|question|unclear","pay":null,"receive":null,"token":null,"amount":null,"amountIs":null,"recipient":null,"exchange":null,"fillWindow":false,"command":null,"ask":null}

CONTEXT
$context''';

  /// The context lines for [systemPrompt].
  static String contextBlock({
    required String aiMode,
    required String network,
    required String screen,
    String? openWindow,
    String? windowPay,
    String? windowReceive,
    String? coinOnScreen,
    required List<String> walletCoins,
    required List<String> contacts,
    required List<String> lastTurns,
  }) {
    final window = openWindow == null
        ? 'none'
        : '$openWindow (pay: ${windowPay ?? 'none'}, '
            'receive: ${windowReceive ?? 'none'})';
    return '''
- AI mode: $aiMode
- wallet network: $network
- screen: $screen
- open window: $window
- coin on the screen: ${coinOnScreen ?? 'none'}
- wallet coins: ${walletCoins.isEmpty ? 'none' : walletCoins.join(', ')}
- CONTACTS: ${contacts.isEmpty ? 'none' : contacts.join(' | ')}
- last turns:
${lastTurns.isEmpty ? '  none' : lastTurns.map((t) => '  $t').join('\n')}''';
  }
}
