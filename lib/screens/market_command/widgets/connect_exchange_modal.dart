import 'package:flutter/material.dart';
import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/exchanges/exchange_account_store.dart';
import 'package:ibiti_guardian/screens/market_command/widgets/exchange_region_warning.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/theme/guardian_text_styles.dart';

class ConnectExchangeModal extends StatefulWidget {
  final String exchangeId;
  final VoidCallback? onConnected;

  const ConnectExchangeModal({
    super.key,
    required this.exchangeId,
    this.onConnected,
  });

  static void show(
    BuildContext context, {
    required String exchangeId,
    VoidCallback? onConnected,
  }) {
    showDialog(
      context: context,
      useSafeArea: true,
      barrierDismissible: false,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: SingleChildScrollView(
          child: ConnectExchangeModal(
            exchangeId: exchangeId,
            onConnected: onConnected,
          ),
        ),
      ),
    );
  }

  @override
  State<ConnectExchangeModal> createState() => _ConnectExchangeModalState();
}

class _ConnectExchangeModalState extends State<ConnectExchangeModal> {
  final _keyController = TextEditingController();
  final _secretController = TextEditingController();
  final _passphraseController = TextEditingController();
  final _formKey = GlobalKey<FormState>();

  bool _isLoading = false;
  String? _errorMessage;
  String? _warningMessage;
  double? _verifiedBalance;
  String? _detectedRegion;
  bool _showSecret = false;

  String get _exchangeName {
    var id = widget.exchangeId.toLowerCase();
    if (id == 'gate.io') id = 'gateio';
    if (id == 'gateio') return 'Gate.io';
    if (id == 'mexc') return 'MEXC';
    if (id == 'binance') return 'Binance';
    if (id == 'okx') {
      if (_detectedRegion != null) {
        return 'OKX (${_detectedRegion!.toUpperCase()})';
      }
      return 'OKX';
    }
    return widget.exchangeId.toUpperCase();
  }

  @override
  void dispose() {
    _keyController.dispose();
    _secretController.dispose();
    _passphraseController.dispose();
    super.dispose();
  }

  Future<void> _handleConnect() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _warningMessage = null;
      _verifiedBalance = null;
    });

    final apiKey = _keyController.text.trim();
    final secret = _secretController.text.trim();
    final passphrase = _passphraseController.text.trim();

    final result = await ExchangeAccountStore.instance.verifyAndConnect(
      widget.exchangeId,
      apiKey,
      secret,
      passphrase: passphrase.isNotEmpty ? passphrase : null,
    );

    if (!mounted) return;

    if (result.isValid) {
      await ExchangeAccountStore.instance.saveCredentials(
        widget.exchangeId,
        apiKey,
        secret,
        passphrase: passphrase.isNotEmpty ? passphrase : null,
        region: result.detectedRegion,
      );

      setState(() {
        _isLoading = false;
        _verifiedBalance = result.usdtBalance;
        _warningMessage = result.warningMessage;
        _detectedRegion = result.detectedRegion;
      });

      // Show success animation/state briefly, then close
      final delay = result.warningMessage != null ? 3500 : 1200;
      await Future.delayed(Duration(milliseconds: delay));
      if (!mounted) return;

      Navigator.of(context).pop(); // Close dialog
      if (widget.onConnected != null) {
        widget.onConnected!();
      }
    } else {
      setState(() {
        _isLoading = false;
        _errorMessage = result.errorMessage ??
            LocalizationService.instance
                .t('mktVerificationFailed', {'default': 'Verification failed'});
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = LocalizationService.instance;

    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0F17),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: GuardianColors.glassBorder,
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: GuardianColors.accentGlow.withOpacity(0.06),
            blurRadius: 40,
            spreadRadius: 2,
          ),
          const BoxShadow(color: Colors.black54, blurRadius: 30),
        ],
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // ── Header ───────────────────────────────────────────────────
            Row(
              children: [
                // Shrinks to fit a narrow phone / large font instead of
                // «Подключение MEXC…».
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      t.t('mktConnectTitle', {
                        'exchange': _exchangeName,
                        'default': 'Connect {exchange} Spot',
                      }),
                      maxLines: 1,
                      style: GuardianTextStyles.headline.copyWith(fontSize: 20),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),

            // ── Exchange does not serve the user's country (warning only)
            ExchangeRegionWarning.single(
              widget.exchangeId,
              padding: const EdgeInsets.only(bottom: 12),
            ),

            // ── Security Warning Card ─────────────────────────────────────
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFF9100).withOpacity(0.08),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: const Color(0xFFFF9100).withOpacity(0.2),
                ),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(
                    Icons.shield_outlined,
                    color: Color(0xFFFF9100),
                    size: 18,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      t.t('mktConnectSecurityNote', {
                        'default': 'Secure Spot Connection:\n'
                            '• Make sure withdrawal permission is disabled in '
                            'your API key settings.\n'
                            '• Spot trading only (no futures/margin allowed).',
                      }),
                      style: GuardianTextStyles.caption.copyWith(
                        color: const Color(0xFFE0E0E0),
                        height: 1.4,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),

            if (_verifiedBalance != null) ...[
              // ── Success State ───────────────────────────────────────────
              Container(
                padding:
                    const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                decoration: BoxDecoration(
                  color: GuardianColors.success.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    const Icon(
                      Icons.check_circle_rounded,
                      color: GuardianColors.success,
                      size: 48,
                    ),
                    const SizedBox(height: 12),
                    Text(
                      t.t('mktConnectSuccess',
                          {'default': 'Successfully Connected!'}),
                      style: GuardianTextStyles.bodyPrimary.copyWith(
                        fontWeight: FontWeight.bold,
                        color: GuardianColors.success,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      t.t('mktBalanceAmount', {
                        'amount': _verifiedBalance!.toStringAsFixed(2),
                        'asset': 'USDT',
                        'default': 'Balance: {amount} {asset}',
                      }),
                      style: GuardianTextStyles.caption.copyWith(
                        color: Colors.white70,
                      ),
                    ),
                    if (_warningMessage != null) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFFF9100).withOpacity(0.1),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: const Color(0xFFFF9100).withOpacity(0.3),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(
                              Icons.warning_amber_rounded,
                              color: Color(0xFFFF9100),
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                t.t('mktConnectWithdrawWarning', {
                                  'exchange': _exchangeName,
                                  'default': 'Withdraw must be disabled in '
                                      '{exchange} API settings.',
                                }),
                                style: GuardianTextStyles.caption.copyWith(
                                  color: const Color(0xFFFFCC80),
                                  fontSize: 11,
                                  height: 1.3,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ] else ...[
              // ── Fields ───────────────────────────────────────────────────
              Text(
                'API KEY',
                style: GuardianTextStyles.caption.copyWith(
                  color: GuardianColors.textSecondary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              TextFormField(
                controller: _keyController,
                enabled: !_isLoading,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: InputDecoration(
                  hintText:
                      LocalizationService.instance.t('exchangeEnterApiKey'),
                  hintStyle:
                      const TextStyle(color: Colors.white30, fontSize: 14),
                  filled: true,
                  fillColor: GuardianColors.surfaceElevated,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                        color: GuardianColors.accent, width: 1),
                  ),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return t.t('mktApiKeyRequired',
                        {'default': 'API Key is required'});
                  }
                  return null;
                },
              ),
              const SizedBox(height: 16),

              Text(
                'API SECRET',
                style: GuardianTextStyles.caption.copyWith(
                  color: GuardianColors.textSecondary,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 6),
              TextFormField(
                controller: _secretController,
                enabled: !_isLoading,
                obscureText: !_showSecret,
                style: const TextStyle(color: Colors.white, fontSize: 14),
                decoration: InputDecoration(
                  hintText:
                      LocalizationService.instance.t('exchangeEnterApiSecret'),
                  hintStyle:
                      const TextStyle(color: Colors.white30, fontSize: 14),
                  filled: true,
                  fillColor: GuardianColors.surfaceElevated,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: const BorderSide(
                        color: GuardianColors.accent, width: 1),
                  ),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _showSecret ? Icons.visibility_off : Icons.visibility,
                      color: Colors.white60,
                      size: 18,
                    ),
                    onPressed: () => setState(() => _showSecret = !_showSecret),
                  ),
                ),
                validator: (val) {
                  if (val == null || val.trim().isEmpty) {
                    return t.t('mktApiSecretRequired',
                        {'default': 'API Secret is required'});
                  }
                  return null;
                },
              ),

              if (widget.exchangeId.toLowerCase() == 'okx') ...[
                const SizedBox(height: 16),
                Text(
                  'API PASSPHRASE',
                  style: GuardianTextStyles.caption.copyWith(
                    color: GuardianColors.textSecondary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 6),
                TextFormField(
                  controller: _passphraseController,
                  enabled: !_isLoading,
                  obscureText: !_showSecret,
                  style: const TextStyle(color: Colors.white, fontSize: 14),
                  decoration: InputDecoration(
                    hintText: LocalizationService.instance
                        .t('exchangeEnterPassphrase'),
                    hintStyle:
                        const TextStyle(color: Colors.white30, fontSize: 14),
                    filled: true,
                    fillColor: GuardianColors.surfaceElevated,
                    contentPadding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(
                          color: GuardianColors.accent, width: 1),
                    ),
                  ),
                  validator: (val) {
                    if (val == null || val.trim().isEmpty) {
                      return t.t('mktPassphraseRequired',
                          {'default': 'Passphrase is required'});
                    }
                    return null;
                  },
                ),
              ],

              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: const TextStyle(
                      color: GuardianColors.danger, fontSize: 12, height: 1.3),
                ),
              ],
              const SizedBox(height: 24),

              // ── Action Buttons ───────────────────────────────────────────
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed:
                          _isLoading ? null : () => Navigator.of(context).pop(),
                      style: OutlinedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        side:
                            const BorderSide(color: GuardianColors.glassBorder),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(
                        t.t('cancel', {'default': 'Cancel'}),
                        style: const TextStyle(color: Colors.white70),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _handleConnect,
                      style: ElevatedButton.styleFrom(
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        backgroundColor: GuardianColors.accent,
                        foregroundColor: GuardianColors.background,
                        disabledBackgroundColor:
                            GuardianColors.accent.withOpacity(0.3),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: GuardianColors.background,
                              ),
                            )
                          : Text(
                              t.t('mktConnect', {'default': 'Connect'}),
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}
