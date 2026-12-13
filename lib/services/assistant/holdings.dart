import 'dart:math' as math;

import 'package:ibiti_guardian/config/privy_chain_registry.dart';
import 'package:ibiti_guardian/models/wallet_asset.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

/// One coin held in one network.
class NetworkHolding {
  const NetworkHolding({
    required this.chainKey,
    required this.balance,
    required this.usd,
  });

  final String chainKey;
  final double balance;
  final double usd;

  String get networkName => Holdings.networkName(chainKey);
}

/// One coin across every network of the wallet.
class TokenHolding {
  const TokenHolding({required this.symbol, required this.networks});

  final String symbol;

  /// Largest first.
  final List<NetworkHolding> networks;

  double get total => networks.fold(0, (s, n) => s + n.balance);
  double get usd => networks.fold(0, (s, n) => s + n.usd);
}

/// What the wallet holds, coin by coin and network by network, and the
/// assistant's answers about it: one exact answer, or one precise question
/// when the request is vague. Pure logic; the data comes from the unified
/// portfolio (every network of the vault).
class Holdings {
  Holdings._();

  /// Up to this many coins a vague question names them; above it the
  /// assistant asks which coin instead of reading the whole portfolio.
  static const listUpTo = 4;

  static const _aliases = <String, String>{
    'юсдт': 'USDT', 'тезер': 'USDT', 'tether': 'USDT',
    'юсдс': 'USDC', 'юсдц': 'USDC',
    'биток': 'BTC', 'биткоин': 'BTC', 'биткоина': 'BTC', 'биткоинов': 'BTC',
    'bitcoin': 'BTC', 'втц': 'BTC',
    'эфир': 'ETH', 'эфира': 'ETH', 'эфириум': 'ETH', 'эфириума': 'ETH',
    'ethereum': 'ETH', 'ether': 'ETH',
    'бнб': 'BNB',
    'солана': 'SOL', 'соланы': 'SOL', 'solana': 'SOL',
    'трон': 'TRX', 'трона': 'TRX', 'tron': 'TRX',
    'матик': 'POL', 'полигон': 'POL',
  };

  /// Words that name a network, by chain key.
  static const networkWords = <String, List<String>>{
    'bsc': ['bnb', 'бнб', 'bsc', 'бсц', 'бэп20', 'bep20', 'bep-20', 'бинанс'],
    'eth': ['eth', 'ethereum', 'эфир', 'эфире', 'эфириум', 'эфириуме',
        'erc20', 'erc-20', 'ерц20', 'мейннет', 'mainnet'],
    'polygon': ['polygon', 'полигон', 'полигоне', 'matic', 'матик', 'pol'],
    'arbitrum': ['arbitrum', 'арбитрум', 'арбитруме', 'arb'],
    'base': ['base', 'бейс', 'бэйс', 'бейсе', 'бэйсе'],
    'solana': ['solana', 'солана', 'солане', 'sol'],
    'tron': ['tron', 'трон', 'троне', 'trc20', 'trc-20', 'трц20'],
  };

  static String networkName(String chainKey) {
    for (final chain in PrivyChainRegistry.supportedChains) {
      if (chain.chainKey == chainKey) return chain.displayName;
    }
    return chainKey.toUpperCase();
  }

  /// Coins with a balance, merged across networks, largest value first.
  static List<TokenHolding> fromAssets(Iterable<WalletAsset> assets) {
    final bySymbol = <String, Map<String, NetworkHolding>>{};
    for (final a in assets) {
      if (a.balance <= 0) continue;
      final symbol = a.symbol.trim().toUpperCase();
      if (symbol.isEmpty) continue;
      final chain = a.chainKey.isNotEmpty ? a.chainKey : _chainOf(a.chainId);
      final perChain = bySymbol.putIfAbsent(symbol, () => {});
      final prev = perChain[chain];
      perChain[chain] = NetworkHolding(
        chainKey: chain,
        balance: (prev?.balance ?? 0) + a.balance,
        usd: (prev?.usd ?? 0) + a.valueUsd,
      );
    }
    final out = bySymbol.entries.map((e) {
      final nets = e.value.values.toList()
        ..sort((a, b) => b.usd != a.usd
            ? b.usd.compareTo(a.usd)
            : b.balance.compareTo(a.balance));
      return TokenHolding(symbol: e.key, networks: nets);
    }).toList()
      ..sort((a, b) => b.usd.compareTo(a.usd));
    return out;
  }

  static String _chainOf(int chainId) {
    for (final chain in PrivyChainRegistry.supportedChains) {
      if (chain.evmChainId == chainId) return chain.chainKey;
    }
    return 'unknown';
  }

  static TokenHolding? find(List<TokenHolding> holdings, String symbol) {
    final s = symbol.toUpperCase();
    for (final h in holdings) {
      if (h.symbol == s) return h;
    }
    return null;
  }

  /// The coin named in [input] — a ticker the wallet holds or a common name
  /// («юсдт», «эфир», «биток») — or null.
  static String? mentionedSymbol(String input, Iterable<String> heldSymbols) {
    final held = heldSymbols.map((s) => s.toUpperCase()).toSet();
    final words = RegExp(r'[\p{L}\p{N}]+', unicode: true)
        .allMatches(input.toLowerCase())
        .map((m) => m.group(0)!)
        .toList();
    for (final w in words) {
      final alias = _aliases[w];
      if (alias != null) return alias;
      final upper = w.toUpperCase();
      if (upper.length >= 2 && held.contains(upper)) return upper;
      if (const {'USDT', 'USDC', 'BTC', 'ETH', 'BNB', 'SOL', 'TRX', 'DAI'}
          .contains(upper)) {
        return upper;
      }
    }
    return null;
  }

  /// The network named in [input], among [options] (chain keys), or null.
  /// «первая» / «вторая» pick by position.
  static String? mentionedNetwork(String input, List<String> options) {
    final lower = input.toLowerCase();
    final words = RegExp(r'[\p{L}\p{N}-]+', unicode: true)
        .allMatches(lower)
        .map((m) => m.group(0)!)
        .toSet();
    final hits = <String>{};
    for (final key in options) {
      final names = [
        ...?networkWords[key],
        networkName(key).toLowerCase(),
      ];
      if (names.any((n) => n.contains(' ') ? lower.contains(n) : words.contains(n))) {
        hits.add(key);
      }
    }
    if (hits.length == 1) return hits.single;
    if (hits.isEmpty) {
      const ordinals = [
        ['первая', 'первой', 'первую', 'first', '1'],
        ['вторая', 'второй', 'вторую', 'second', '2'],
        ['третья', 'третьей', 'третью', 'third', '3'],
      ];
      for (var i = 0; i < ordinals.length && i < options.length; i++) {
        if (ordinals[i].any(words.contains)) return options[i];
      }
    }
    return null;
  }

  // ── Wording ──────────────────────────────────────────────────────────────

  /// 35 → «35», 15.08 → «15,08» (ru) / «15.08», 0.00972158 → «0,0097216».
  static String amount(double v, bool ru) {
    String s;
    if (v == v.roundToDouble()) {
      s = v.toStringAsFixed(0);
    } else if (v.abs() >= 1) {
      s = _trim(v.toStringAsFixed(4));
    } else {
      // Small amounts: up to 5 significant digits.
      final digits = (-_log10(v.abs())).floor() + 5;
      s = _trim(v.toStringAsFixed(digits.clamp(2, 10)));
    }
    return ru ? s.replaceAll('.', ',') : s;
  }

  static String usd(double v, bool ru) {
    final s = v.toStringAsFixed(2);
    return '\$${ru ? s.replaceAll('.', ',') : s}';
  }

  static double _log10(double v) => v <= 0 ? 0 : math.log(v) / math.ln10;

  static String _trim(String s) {
    if (!s.contains('.')) return s;
    s = s.replaceFirst(RegExp(r'0+$'), '');
    return s.endsWith('.') ? s.substring(0, s.length - 1) : s;
  }

  /// A reply text in the user's language: [ru] = the user wrote in Cyrillic
  /// (see [LocalizationService.tIn]); [english] is the fallback text.
  static String _say(bool ru, String key, String english,
          [Map<String, Object> args = const {}]) =>
      LocalizationService.instance
          .tIn(ru ? 'ru' : 'en', key, {...args, 'default': english});

  static String _join(List<String> parts, bool ru) {
    if (parts.length <= 1) return parts.join();
    return _say(ru, 'spkListAnd', '{items} and {last}', {
      'items': parts.sublist(0, parts.length - 1).join(', '),
      'last': parts.last,
    });
  }

  /// One network's part: «20 в BNB Chain» / «20 on BNB Chain».
  static String _onNetwork(bool ru, String amount, String network) => _say(
      ru,
      'spkHoldingNetworkPart',
      '{amount} on {network}',
      {'amount': amount, 'network': network});

  /// «35 USDT: 20 в BNB Chain и 15 в Ethereum» / «35 USDT in BNB Chain».
  static String describe(TokenHolding h, bool ru) {
    final total = '${amount(h.total, ru)} ${h.symbol}';
    final value = h.usd > 0 ? ' (≈ ${usd(h.usd, ru)})' : '';
    if (h.networks.length == 1) {
      final net = h.networks.single.networkName;
      return _say(ru, 'spkHoldingOneNetwork', '{amount}{value} on {network}',
          {'amount': total, 'value': value, 'network': net});
    }
    final parts = h.networks
        .map((n) => _onNetwork(ru, amount(n.balance, ru), n.networkName))
        .toList();
    return '$total$value: ${_join(parts, ru)}';
  }

  static String _youHave(TokenHolding h, bool ru) => _say(
      ru, 'spkHoldingsYouHave', 'You have {holding}.',
      {'holding': describe(h, ru)});

  static String _empty(bool ru) =>
      _say(ru, 'spkHoldingsEmpty', 'The wallet holds no coins yet.');

  /// The answer to a balance question. [symbol] = the coin the user named;
  /// null = a vague question ("сколько у меня на счету?").
  /// [missingNetworks]: networks that did not load — a coin not found is
  /// then "not seen in the loaded networks", never "not in the wallet".
  static String balanceAnswer(
    List<TokenHolding> holdings, {
    String? symbol,
    required bool ru,
    List<String> missingNetworks = const [],
  }) {
    if (symbol != null) {
      final h = find(holdings, symbol);
      if (h == null) {
        if (missingNetworks.isNotEmpty) {
          final nets = _join(missingNetworks, ru);
          return _say(
              ru,
              'spkHoldingsNotLoaded',
              'No {symbol} in the networks that loaded, but these did not '
                  'load: {networks}. Ask again in a minute.',
              {'symbol': symbol, 'networks': nets});
        }
        final noCoin = _say(ru, 'spkHoldingsNoCoin',
            'There is no {symbol} in the wallet.', {'symbol': symbol});
        final hint = _heldHint(holdings, ru);
        return hint.isEmpty ? noCoin : '$noCoin $hint';
      }
      return _youHave(h, ru);
    }
    if (holdings.isEmpty) return _empty(ru);
    if (holdings.length == 1) return _youHave(holdings.single, ru);
    final totalUsd = holdings.fold<double>(0, (s, h) => s + h.usd);
    final args = <String, Object>{
      'names': _join(holdings.map((h) => h.symbol).toList(), ru),
      'count': holdings.length,
      'usd': usd(totalUsd, ru),
    };
    if (holdings.length <= listUpTo) {
      return totalUsd > 0
          ? _say(ru, 'spkHoldingsAskWhichTotal',
              'You have {names}, {usd} in total. Which coin should I show?',
              args)
          : _say(ru, 'spkHoldingsAskWhich',
              'You have {names}. Which coin should I show?', args);
    }
    return totalUsd > 0
        ? _say(
            ru,
            'spkHoldingsAskWhichManyTotal',
            'Coins in the wallet: {count}, {usd} in total. Which coin should '
                'I show?',
            args)
        : _say(ru, 'spkHoldingsAskWhichMany',
            'Coins in the wallet: {count}. Which coin should I show?', args);
  }

  /// «Всего на кошельке ≈ $123,45. Монет: 6.»
  static String totalAnswer(List<TokenHolding> holdings, {required bool ru}) {
    if (holdings.isEmpty) return _empty(ru);
    final totalUsd = holdings.fold<double>(0, (s, h) => s + h.usd);
    return _say(ru, 'spkHoldingsTotal', 'In total ≈ {usd}. Coins: {count}.',
        {'usd': usd(totalUsd, ru), 'count': holdings.length});
  }

  static String _heldHint(List<TokenHolding> holdings, bool ru) {
    if (holdings.isEmpty || holdings.length > listUpTo) return '';
    final names = _join(holdings.map((h) => h.symbol).toList(), ru);
    return _say(ru, 'spkHoldingsHeldHint', 'You have {names}.',
        {'names': names});
  }

  /// Networks a coin can be sent from to [recipient]: the coin's networks
  /// whose address type fits the recipient (0x… → EVM networks, T… → Tron,
  /// base58 → Solana).
  static List<NetworkHolding> sendableNetworks(
      TokenHolding h, String recipient) {
    final r = recipient.trim();
    bool fits(String chainKey) {
      if (r.startsWith('0x')) {
        return PrivyChainRegistry.supportedChains
            .any((c) => c.chainKey == chainKey && c.isEvm);
      }
      if (RegExp(r'^T[1-9A-HJ-NP-Za-km-z]{33}$').hasMatch(r)) {
        return chainKey == 'tron';
      }
      if (RegExp(r'^[1-9A-HJ-NP-Za-km-z]{32,44}$').hasMatch(r)) {
        return chainKey == 'solana';
      }
      return true;
    }

    return h.networks.where((n) => fits(n.chainKey)).toList();
  }

  /// The one question when a coin to send sits in several networks.
  static String networkQuestion({
    required String recipientLabel,
    required double amountToSend,
    required TokenHolding holding,
    required List<NetworkHolding> options,
    required bool ru,
  }) {
    final parts = options
        .map((n) => _onNetwork(ru, '${amount(n.balance, ru)} ${holding.symbol}',
            n.networkName))
        .toList();
    final send = '${amount(amountToSend, ru)} ${holding.symbol}';
    final question = _say(
        ru,
        'spkHoldingsWhichNetwork',
        'You have {parts}. Which network should I send {amount} from?',
        {'parts': _join(parts, ru), 'amount': send});
    if (recipientLabel.isEmpty) return question;
    final recipient = _say(ru, 'spkHoldingsRecipient', 'Recipient: {label}.',
        {'label': recipientLabel});
    return '$recipient $question';
  }
}
