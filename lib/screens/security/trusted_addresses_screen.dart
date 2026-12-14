import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ibiti_guardian/screens/security/ai_trust_actions.dart';
import 'package:ibiti_guardian/services/assistant/screen_context_service.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/policy/policy_profile_store.dart';
import 'package:ibiti_guardian/services/policy/trusted_address_directory.dart';
import 'package:ibiti_guardian/services/threat_intelligence_service.dart';
import 'package:ibiti_guardian/services/wallet/address_book_service.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/theme/guardian_text_styles.dart';
import 'package:ibiti_guardian/widgets/address_qr_scanner.dart';

/// The AI whitelist: the only addresses the AI may send to. Opened from the
/// Command Center ("Trusted addresses") or by asking the assistant.
class TrustedAddressesScreen extends StatefulWidget {
  const TrustedAddressesScreen({super.key});

  /// How many copies are open; the assistant opens it only when none is.
  static int openCount = 0;

  static String _short(String a) => a.length > 18
      ? '${a.substring(0, 10)}...${a.substring(a.length - 6)}'
      : a;

  /// Scam-list check for a typed address: Tron on Tron, an 0x address on
  /// BNB Chain and Ethereum (the feed keeps reports per network). Solana is
  /// not in the feed. A feed that does not answer flags nothing. Tests swap
  /// it out.
  static Future<ThreatRecord?> Function(String address) threatCheck =
      _feedCheck;

  static Future<ThreatRecord?> _feedCheck(String address) async {
    final feed = ThreatIntelligenceService.instance;
    // A Solana address may start with T too; Tron is T + 33 characters.
    if (RegExp(r'^T[1-9A-HJ-NP-Za-km-z]{33}$').hasMatch(address)) {
      return feed.check(chainId: 0, chainKey: 'tron', address: address);
    }
    if (!address.startsWith('0x')) return null;
    final hits = await Future.wait([
      feed.check(chainId: 56, address: address),
      feed.check(chainId: 1, address: address),
    ]);
    return hits.firstWhere((h) => h != null, orElse: () => null);
  }

  @override
  State<TrustedAddressesScreen> createState() => _TrustedAddressesScreenState();
}

class _TrustedAddressesScreenState extends State<TrustedAddressesScreen> {
  static const _subScreen = 'trusted_addresses';

  @override
  void initState() {
    super.initState();
    TrustedAddressesScreen.openCount++;
    // Lets the assistant know what the owner is looking at.
    ScreenContextService.instance.setSubScreen(_subScreen);
  }

  @override
  void dispose() {
    TrustedAddressesScreen.openCount--;
    ScreenContextService.instance.clearSubScreen(_subScreen);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalizationProvider.of(context);
    return Scaffold(
      backgroundColor: GuardianColors.background,
      appBar: AppBar(
        backgroundColor: GuardianColors.background,
        elevation: 0,
        // Shrinks to fit a small phone / large font instead of «…».
        title: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            t.t('trustedAddressesTitle', {'default': 'Trusted addresses'}),
            style: GuardianTextStyles.headline,
          ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: GuardianColors.accent,
        foregroundColor: Colors.white,
        onPressed: () => _add(context, t),
        icon: const Icon(Icons.add_rounded),
        label: Text(t.t('trustedAddressesAdd', {'default': 'Add'})),
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge(
            [PolicyProfileStore.instance, AddressBookService.instance]),
        builder: (context, _) {
          final items = TrustedAddressDirectory.current();
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 96),
            children: [
              Text(
                t.t('trustedAddressesHint', {
                  'default':
                      'AI can send only to these addresses. Your own transfers are not limited.',
                }),
                style: GuardianTextStyles.bodySecondary,
              ),
              const SizedBox(height: 16),
              if (items.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 40),
                  child: Column(
                    children: [
                      const Icon(Icons.verified_user_outlined,
                          color: GuardianColors.success, size: 40),
                      const SizedBox(height: 12),
                      Text(
                        t.t('trustedAddressesEmpty',
                            {'default': 'No trusted addresses yet'}),
                        style: GuardianTextStyles.titleMedium,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                )
              else
                for (final item in items) ...[
                  _TrustedCard(item: item, t: t),
                  const SizedBox(height: 12),
                ],
            ],
          );
        },
      ),
    );
  }

  static Future<T?> _sheet<T>(BuildContext context, WidgetBuilder builder) =>
      showModalBottomSheet<T>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        backgroundColor: GuardianColors.surface,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: builder,
      );

  /// "Add": two choices — create a new one (type the address and a name)
  /// or choose from the address book.
  Future<void> _add(BuildContext context, LocalizationService t) async {
    final choice = await _sheet<String>(
      context,
      (sheetContext) => ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(
            8, 16, 8, 16 + MediaQuery.viewPaddingOf(sheetContext).bottom),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(
              t.t('trustedAddressesAddTitle',
                  {'default': 'Add a trusted address'}),
              style: GuardianTextStyles.titleMedium,
            ),
          ),
          _choiceTile(
            icon: Icons.add_circle_outline_rounded,
            title: t.t('trustedAddressesManual', {'default': 'Create new'}),
            hint: t.t('trustedAddressesManualHint',
                {'default': 'Type or paste the address and name it'}),
            onTap: () => Navigator.of(sheetContext).pop('new'),
          ),
          _choiceTile(
            icon: Icons.contacts_rounded,
            title: t.t('trustedAddressesFromBook',
                {'default': 'Choose from the address book'}),
            hint: t.t('trustedAddressesFromBookHint',
                {'default': 'Contacts you saved and named'}),
            onTap: () => Navigator.of(sheetContext).pop('book'),
          ),
        ],
      ),
    );
    if (!context.mounted) return;
    if (choice == 'new') await _addManually(context, t);
    if (choice == 'book') await _pickFromAddressBook(context, t);
  }

  static Widget _choiceTile({
    required IconData icon,
    required String title,
    required String hint,
    required VoidCallback onTap,
  }) =>
      ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        leading: Icon(icon, color: GuardianColors.accent, size: 28),
        title: Text(
          title,
          style: GuardianTextStyles.bodyPrimary
              .copyWith(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(hint, style: GuardianTextStyles.caption),
        trailing:
            const Icon(Icons.chevron_right_rounded, color: Colors.white54),
        onTap: onTap,
      );

  /// The address book's contacts that can still be trusted.
  Future<void> _pickFromAddressBook(
      BuildContext context, LocalizationService t) async {
    // Only contacts the owner saved and named. A «Recent 0x…» entry is just
    // someone the wallet once sent to; letting the AI send there must be a
    // choice the owner makes by typing the address and a name.
    final candidates = AddressBookService.instance.entries
        .where((e) =>
            !e.isAutoRecent &&
            AiTrustActions.canTrust(e.address) &&
            !AiTrustActions.isTrusted(e.address))
        .toList();

    final picked = await _sheet<AddressEntry>(
      context,
      (sheetContext) => ListView(
        shrinkWrap: true,
        // The last contact clears the navigation bar.
        padding: EdgeInsets.fromLTRB(
            8, 16, 8, 16 + MediaQuery.viewPaddingOf(sheetContext).bottom),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Text(
              t.t('trustedAddressesFromBook',
                  {'default': 'Choose from the address book'}),
              style: GuardianTextStyles.titleMedium,
            ),
          ),
          if (candidates.isEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
              child: Text(
                t.t('trustedAddressesBookEmpty', {
                  'default': 'No contacts to add: all of them are already '
                      'trusted, or the address book is empty.',
                }),
                style: GuardianTextStyles.bodySecondary,
              ),
            ),
          for (final e in candidates)
            ListTile(
              leading:
                  const Icon(Icons.person_outline_rounded, color: Colors.white),
              title:
                  Text(e.displayLabel, style: GuardianTextStyles.bodyPrimary),
              subtitle: Text(TrustedAddressesScreen._short(e.address),
                  style: GuardianTextStyles.caption),
              onTap: () => Navigator.of(sheetContext).pop(e),
            ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return;
    await AiTrustActions.trust(context,
        label: picked.displayLabel, address: picked.address);
  }

  /// The owner types (or pastes / scans) an address and names it. After
  /// the PIN it is trusted and saved in the address book under that name.
  Future<void> _addManually(BuildContext context, LocalizationService t) async {
    final entry = await _sheet<AddressEntry>(
        context, (_) => const ManualTrustedAddressSheet());
    if (entry == null || !context.mounted) return;
    final ok = await AiTrustActions.trust(context,
        label: entry.label, address: entry.address);
    // The name lives in the address book; nothing is saved without the PIN.
    if (ok) await AddressBookService.instance.add(entry.label, entry.address);
  }
}

/// Name + address form for a new trusted address. Returns the entry only
/// when the address is a real wallet address, not trusted yet and not on
/// the scam list; the PIN is asked by the caller.
class ManualTrustedAddressSheet extends StatefulWidget {
  const ManualTrustedAddressSheet({super.key});

  @override
  State<ManualTrustedAddressSheet> createState() =>
      _ManualTrustedAddressSheetState();
}

class _ManualTrustedAddressSheetState extends State<ManualTrustedAddressSheet> {
  final _name = TextEditingController();
  final _address = TextEditingController();
  String? _nameError;
  String? _addressError;
  bool _checking = false;

  @override
  void dispose() {
    _name.dispose();
    _address.dispose();
    super.dispose();
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = addressFromScan(data?.text ?? '');
    if (!mounted || text.isEmpty) return;
    setState(() {
      _address.text = text;
      _addressError = null;
    });
  }

  Future<void> _scan() async {
    final scanned = await scanAddressQr(context);
    if (!mounted || scanned == null || scanned.isEmpty) return;
    setState(() {
      _address.text = scanned;
      _addressError = null;
    });
  }

  Future<void> _save() async {
    final t = LocalizationService.instance;
    final name = _name.text.trim();
    final address = addressFromScan(_address.text);
    String? nameError;
    String? addressError;
    if (name.isEmpty) {
      nameError = t.t('trustedAddressesNameRequired',
          {'default': 'Give the address a name'});
    }
    if (!AiTrustActions.canTrust(address)) {
      addressError = t.t('trustedAddressesBadAddress', {
        'default': 'This is not a wallet address. BNB Chain and Ethereum '
            'addresses start with 0x, Tron addresses with T.',
      });
    } else if (AiTrustActions.isTrusted(address)) {
      addressError = t.t('trustedAddressesAlready',
          {'default': 'This address is already trusted'});
    }
    setState(() {
      _nameError = nameError;
      _addressError = addressError;
    });
    if (nameError != null || addressError != null) return;

    setState(() => _checking = true);
    final threat = await TrustedAddressesScreen.threatCheck(address);
    if (!mounted) return;
    setState(() => _checking = false);
    if (threat != null) {
      setState(() => _addressError = t.t('trustedAddressesScam', {
            'default': 'This address is on the scam list (GoPlus Security). '
                'It cannot be trusted.',
          }));
      return;
    }
    Navigator.of(context).pop(AddressEntry(label: name, address: address));
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalizationProvider.of(context);
    final media = MediaQuery.of(context);
    // Above the keyboard when it is open, above the navigation bar if not.
    final bottom = media.viewInsets.bottom > 0
        ? media.viewInsets.bottom
        : media.viewPadding.bottom;
    InputDecoration field(String label, String hint, String? error,
            {Widget? suffix}) =>
        InputDecoration(
          labelText: label,
          hintText: hint,
          errorText: error,
          // The whole explanation, even on a small phone with large text.
          errorMaxLines: 8,
          suffixIcon: suffix,
          filled: true,
          fillColor: Colors.white.withOpacity(0.04),
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
        );

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 20, 20, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            t.t('trustedAddressesManualTitle',
                {'default': 'New trusted address'}),
            style: GuardianTextStyles.titleMedium,
          ),
          const SizedBox(height: 6),
          Text(
            t.t('trustedAddressesHint', {
              'default':
                  'AI can send only to these addresses. Your own transfers are not limited.',
            }),
            style: GuardianTextStyles.caption,
          ),
          const SizedBox(height: 18),
          TextField(
            controller: _name,
            textCapitalization: TextCapitalization.sentences,
            textInputAction: TextInputAction.next,
            onChanged: (_) {
              if (_nameError != null) setState(() => _nameError = null);
            },
            decoration: field(
              t.t('trustedAddressesNameLabel', {'default': 'Name'}),
              t.t('trustedAddressesNameHint', {'default': 'e.g. My MetaMask'}),
              _nameError,
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _address,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            minLines: 1,
            maxLines: 2,
            onChanged: (_) {
              if (_addressError != null) setState(() => _addressError = null);
            },
            decoration: field(
              t.t('trustedAddressesAddressLabel', {'default': 'Address'}),
              '0x… / T…',
              _addressError,
              suffix: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: t.t('trustedAddressesPaste', {'default': 'Paste'}),
                    icon: const Icon(Icons.content_paste_rounded),
                    onPressed: _paste,
                  ),
                  IconButton(
                    tooltip: t.t('walletScanQr', {'default': 'Scan QR'}),
                    icon: const Icon(Icons.qr_code_scanner_rounded),
                    onPressed: _scan,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          ElevatedButton(
            onPressed: _checking ? null : _save,
            style: ElevatedButton.styleFrom(
              backgroundColor: GuardianColors.accent,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(vertical: 16),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            child: _checking
                ? Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                            strokeWidth: 2, color: Colors.white),
                      ),
                      const SizedBox(width: 10),
                      Flexible(
                        child: Text(t.t('trustedAddressesChecking',
                            {'default': 'Checking the address…'})),
                      ),
                    ],
                  )
                : Text(t.t('trustedAddressesSaveWithPin',
                    {'default': 'Save with PIN'})),
          ),
        ],
      ),
    );
  }
}

class _TrustedCard extends StatelessWidget {
  final TrustedAddressItem item;
  final LocalizationService t;
  const _TrustedCard({required this.item, required this.t});

  @override
  Widget build(BuildContext context) {
    final title = item.label ?? TrustedAddressesScreen._short(item.address);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.04),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: GuardianColors.success.withOpacity(0.25)),
      ),
      child: Row(
        children: [
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: GuardianColors.success.withOpacity(0.16),
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Icon(Icons.verified_user_rounded,
                color: GuardianColors.success, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: GuardianTextStyles.bodyPrimary
                      .copyWith(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 2),
                SelectableText(
                  item.address,
                  style: GuardianTextStyles.caption,
                ),
                if (item.isContract)
                  Text(
                    t.t('securityTrustTypeContract', {'default': 'Contract'}),
                    style: GuardianTextStyles.caption,
                  ),
              ],
            ),
          ),
          PopupMenuButton<String>(
            color: GuardianColors.surfaceElevated,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            icon: const Icon(Icons.more_horiz_rounded, color: Colors.white),
            onSelected: (value) async {
              if (value == 'copy') {
                await Clipboard.setData(ClipboardData(text: item.address));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                    content: Text(t.t(
                        'walletAddressCopied', {'default': 'Address copied'})),
                  ));
                }
              } else if (value == 'untrust') {
                await AiTrustActions.untrust(context,
                    label: title, address: item.address);
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'copy',
                child: Text(t.t('copyAddress', {'default': 'Copy address'})),
              ),
              PopupMenuItem(
                value: 'untrust',
                child: Text(t.t('addressBookUntrustAi',
                    {'default': 'Remove from trusted'})),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
