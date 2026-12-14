import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/services/region/exchange_region_rules.dart';
import 'package:ibiti_guardian/services/region/region_service.dart';
import 'package:ibiti_guardian/services/region/region_signals.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';

/// A strip like the one MEXC and Binance show in their own apps when they
/// do not serve the user's country: red when the exchange's terms list the
/// country as not served, amber when it is served only in part.
///
/// Only a warning: nothing is hidden or switched off. Shows nothing until
/// the country is known, when the exchange serves it, or when detection
/// fails (see [RegionService]).
class ExchangeRegionWarning extends StatefulWidget {
  /// Exchange ids ('mexc', 'binance', 'okx', 'gateio'; 'Gate.io' is fine).
  /// With several, one strip names all the restricted ones.
  final List<String> exchangeIds;
  final EdgeInsetsGeometry padding;

  /// Tests pass their own; the app uses [RegionService.instance].
  final RegionService? service;

  const ExchangeRegionWarning({
    super.key,
    required this.exchangeIds,
    this.padding = EdgeInsets.zero,
    this.service,
  });

  ExchangeRegionWarning.single(
    String exchangeId, {
    Key? key,
    EdgeInsetsGeometry padding = EdgeInsets.zero,
    RegionService? service,
  }) : this(
          key: key,
          exchangeIds: [exchangeId],
          padding: padding,
          service: service,
        );

  @override
  State<ExchangeRegionWarning> createState() => _ExchangeRegionWarningState();
}

class _ExchangeRegionWarningState extends State<ExchangeRegionWarning> {
  RegionService get _service => widget.service ?? RegionService.instance;

  @override
  void initState() {
    super.initState();
    unawaited(_service.ensureLoaded());
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _service,
      builder: (context, _) {
        final ids = [
          for (final id in widget.exchangeIds)
            ExchangeRegionRules.normalizeExchangeId(id),
        ];
        final warnings = _service.warningsFor(ids);
        if (warnings.isEmpty) return const SizedBox.shrink();
        return Padding(
          padding: widget.padding,
          child: _RegionStrip(warnings: warnings),
        );
      },
    );
  }
}

/// Translated name of a country code; the code itself when there is none.
String regionCountryName(String code) =>
    LocalizationService.instance.t('countryName$code', {'default': code});

/// The strip's text for [warnings] (at least one).
String regionWarningText(List<RegionVerdict> warnings) {
  final l = LocalizationService.instance;
  String name(RegionVerdict v) =>
      ExchangeRegionRules.ruleFor(v.exchangeId)?.displayName ?? v.exchangeId;

  if (warnings.length == 1) {
    final v = warnings.first;
    final args = {
      'exchange': name(v),
      'country': regionCountryName(v.country!),
    };
    return v.restriction == RegionRestriction.prohibited
        ? l.t('regionWarnProhibited', {
            ...args,
            'default': "{exchange} does not serve users in your country "
                "({country}). Trading may be unavailable or against the "
                "exchange's terms in your region.",
          })
        : l.t('regionWarnLimited', {
            ...args,
            'default': '{exchange} serves your country ({country}) only in '
                'part. Trading may be unavailable or against the '
                "exchange's terms in your region.",
          });
  }
  final countries = <String>{
    for (final v in warnings) regionCountryName(v.country!),
  };
  return l.t('regionWarnMany', {
    'country': countries.join(', '),
    'exchanges': warnings.map(name).join(', '),
    'default': 'Not available or limited in your country ({country}): '
        "{exchanges}. Trading there may be unavailable or against the "
        "exchange's terms.",
  });
}

class _RegionStrip extends StatelessWidget {
  final List<RegionVerdict> warnings;

  const _RegionStrip({required this.warnings});

  @override
  Widget build(BuildContext context) {
    final l = LocalizationService.instance;
    final severe =
        warnings.any((v) => v.restriction == RegionRestriction.prohibited);
    final color = severe ? GuardianColors.danger : GuardianColors.warning;

    final buttonTextStyle = TextStyle(
      // The app's font, as the warning text beside it (a button's own
      // textStyle replaces the theme's instead of merging).
      fontFamily: DefaultTextStyle.of(context).style.fontFamily,
      fontSize: 12.5,
      fontWeight: FontWeight.w700,
    );
    final whyLabel = l.t('regionWarnWhy', {'default': 'Why?'});
    final icon = Padding(
      padding: const EdgeInsets.only(top: 1),
      child: Icon(Icons.public_off_rounded, size: 18, color: color),
    );
    final text = Text(
      regionWarningText(warnings),
      style: const TextStyle(
        fontSize: 12.5,
        height: 1.35,
        color: GuardianColors.textPrimary,
      ),
    );
    final why = TextButton(
      onPressed: () => showRegionWhySheet(context, warnings),
      style: TextButton.styleFrom(
        foregroundColor: color,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(44, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: buttonTextStyle,
      ),
      child: Text(whyLabel),
    );

    return Container(
      key: const ValueKey('exchange_region_warning'),
      padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: LayoutBuilder(builder: (context, box) {
        // "Why?" beside the text, as before; under it when that would leave
        // the text a column narrower than 180 px (a small phone, a window,
        // a large system font), where the long text ran to 12+ lines.
        final painter = TextPainter(
          text: TextSpan(text: whyLabel, style: buttonTextStyle),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
        )..layout();
        final buttonWidth = math.max(44.0, painter.width + 16);
        painter.dispose();
        final besideWidth = box.maxWidth - 18 - 10 - buttonWidth;
        if (!box.maxWidth.isFinite || besideWidth >= 180) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              icon,
              const SizedBox(width: 10),
              Expanded(child: text),
              why,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  icon,
                  const SizedBox(width: 10),
                  Expanded(child: text)
                ],
              ),
            ),
            Align(alignment: Alignment.centerRight, child: why),
          ],
        );
      }),
    );
  }
}

/// "Why?": how the country was found, a link to each exchange's terms, and
/// that nothing is blocked.
Future<void> showRegionWhySheet(
    BuildContext context, List<RegionVerdict> warnings) {
  return showModalBottomSheet<void>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: GuardianColors.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => _RegionWhySheet(warnings: warnings),
  );
}

class _RegionWhySheet extends StatelessWidget {
  final List<RegionVerdict> warnings;

  const _RegionWhySheet({required this.warnings});

  Future<void> _open(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (_) {
      // No browser: the sheet stays open, nothing else to do.
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = LocalizationService.instance;
    const body = TextStyle(
      fontSize: 13.5,
      height: 1.4,
      color: GuardianColors.textSecondary,
    );
    // The sheet reaches under the navigation bar: keep the last line above it.
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(20, 16, 20, 20 + bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            l.t('regionWhyTitle', {'default': 'Exchanges in your region'}),
            style: const TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: GuardianColors.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          Text(regionWarningText(warnings), style: body),
          const SizedBox(height: 10),
          Text(
            l.t('regionWhyBody', {
              'default': "Your country is taken from your internet address "
                  "and from your phone's mobile network and SIM. If they "
                  'differ (for example, with a VPN), the stricter one '
                  'counts. Each exchange lists the countries it does not '
                  'serve in its terms:',
            }),
            style: body,
          ),
          const SizedBox(height: 6),
          for (final v in warnings)
            if (ExchangeRegionRules.ruleFor(v.exchangeId) case final rule?)
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(Icons.open_in_new_rounded,
                    size: 18, color: GuardianColors.accent),
                title: Text(
                  l.t('regionWhyTerms', {
                    'exchange': rule.displayName,
                    'default': '{exchange} terms',
                  }),
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: GuardianColors.accent,
                  ),
                ),
                subtitle: Text(
                  Uri.parse(rule.termsUrl).host,
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: GuardianColors.textTertiary,
                  ),
                ),
                onTap: () => _open(rule.termsUrl),
              ),
          const SizedBox(height: 6),
          Text(
            l.t('regionWhyNote', {
              'default': 'This is only a warning: nothing in the app is '
                  "blocked. Whether you may trade is decided by the "
                  "exchange's terms and your country's laws.",
            }),
            style: body.copyWith(fontSize: 12.5),
          ),
        ],
      ),
    );
  }
}
