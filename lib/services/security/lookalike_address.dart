import 'package:ibiti_guardian/services/policy/policy_profile_store.dart';
import 'package:ibiti_guardian/services/vault/ibiti_vault_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';

/// An address the owner already knows: a contact, a trusted address or one
/// of the wallet's own addresses.
class KnownAddress {
  const KnownAddress(this.address, {this.label, this.own = false});

  final String address;

  /// The address-book name, if any.
  final String? label;

  /// One of this wallet's own addresses.
  final bool own;
}

/// Finds "address poisoning": a recipient that starts and ends like an
/// address the owner knows but is another address.
///
/// Scammers plant transfers from such look-alikes in a wallet's history
/// (0x1958adc3…97441383 next to the owner's exchange 0x19589837…ff701383);
/// wallets show addresses shortened to their start and end, so the owner may
/// copy the planted one next time. Checked on every send: the owner gets a
/// warning they must acknowledge, the AI never sends to such an address.
class LookalikeAddress {
  LookalikeAddress._();

  /// Characters compared at each end, after "0x" for EVM addresses. Planted
  /// addresses copy at least what wallets display (4 + 4); 3 + 3 also
  /// catches near copies, while two random addresses match by chance about
  /// once in 16 million.
  static const head = 3;
  static const tail = 3;

  /// Where the known addresses come from (replaceable in tests).
  static Iterable<KnownAddress> Function() knownSource = _knownAddresses;

  /// The known address [recipient] imitates, or null when [recipient] is
  /// itself known or resembles none of them.
  static KnownAddress? find(String recipient, [Iterable<KnownAddress>? known]) {
    final r = _normalized(recipient);
    if (r.length < head + tail + 2) return null;
    KnownAddress? imitated;
    for (final k in known ?? knownSource()) {
      final n = _normalized(k.address);
      if (n.isEmpty) continue;
      if (n == r) return null; // the owner's own contact, not a copy
      if (imitated == null &&
          n.length == r.length &&
          n.startsWith(r.substring(0, head)) &&
          n.endsWith(r.substring(r.length - tail))) {
        imitated = k;
      }
    }
    return imitated;
  }

  /// EVM addresses compare without "0x" and case; Tron and Solana
  /// addresses are case-sensitive, and Tron's leading "T" says nothing.
  static String _normalized(String address) {
    final a = address.trim();
    if (a.length > 2 && a.substring(0, 2).toLowerCase() == '0x') {
      return a.substring(2).toLowerCase();
    }
    if (a.startsWith('T') && a.length == 34) return a.substring(1);
    return a;
  }

  static Iterable<KnownAddress> _knownAddresses() sync* {
    for (final e in AddressBookService.instance.entries) {
      yield KnownAddress(e.address, label: e.label);
    }
    for (final a in PolicyProfileStore.instance.current.trustedAddresses) {
      yield KnownAddress(a);
    }
    final vault = IBITIVaultService.instance;
    for (final a in [
      vault.evmAddress,
      ...vault.evmCardAddresses,
      vault.solanaAddress,
      vault.tronAddress,
    ]) {
      if (a != null && a.isNotEmpty) yield KnownAddress(a, own: true);
    }
  }
}
