import 'package:flutter/material.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

/// A well-known site on the browser's start page.
class PopularDapp {
  final String name;
  final String url;
  final String descKey;
  final String descFallback;
  final Color color;
  final String mark;

  const PopularDapp(this.name, this.url, this.descKey, this.descFallback,
      this.color, this.mark);

  String get host => Uri.parse(url).host;
}

/// Official addresses only (checked live 2026-12-12). Opening a site from
/// here avoids a mistyped or look-alike address.
const kPopularDapps = <PopularDapp>[
  PopularDapp('Uniswap', 'https://app.uniswap.org', 'dappDescSwap',
      'Token swaps', Color(0xFFFF007A), 'U'),
  PopularDapp('PancakeSwap', 'https://pancakeswap.finance', 'dappDescSwapBnb',
      'Token swaps on BNB Chain', Color(0xFF1FC7D4), 'P'),
  PopularDapp('1inch', 'https://app.1inch.io', 'dappDescAggregator',
      'Best swap price across exchanges', Color(0xFF2F8AF5), '1'),
  PopularDapp('Aave', 'https://app.aave.com', 'dappDescLending',
      'Lending and deposits', Color(0xFFB6509E), 'A'),
  PopularDapp('Lido', 'https://stake.lido.fi', 'dappDescStaking',
      'ETH staking', Color(0xFF00A3FF), 'L'),
  PopularDapp('Jumper', 'https://jumper.xyz', 'dappDescBridge',
      'Transfers between networks', Color(0xFF8C4CF4), 'J'),
  PopularDapp('Revoke.cash', 'https://revoke.cash', 'dappDescRevoke',
      'Check and revoke token approvals', Color(0xFFF2B33D), 'R'),
  PopularDapp('OpenSea', 'https://opensea.io', 'dappDescNft',
      'NFT marketplace', Color(0xFF2081E2), 'O'),
];

/// What the wallet browser shows before any site is open: popular sites to
/// open with one tap, each with its address in view.
class DappStartPage extends StatelessWidget {
  final void Function(String url) onOpen;

  const DappStartPage({super.key, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final l = LocalizationService.instance;
    final grey = Colors.white.withOpacity(0.5);
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          Text(
            l.t('dappHomeTitle', {'default': 'Popular sites'}),
            style: const TextStyle(
              color: Colors.white,
              fontSize: 20,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            l.t('dappHomeHint',
                {'default': 'Tap a site or type an address above.'}),
            style: TextStyle(color: grey, fontSize: 13),
          ),
          const SizedBox(height: 14),
          for (final site in kPopularDapps) ...[
            _SiteTile(
              site: site,
              description: l.t(site.descKey, {'default': site.descFallback}),
              onTap: () => onOpen(site.url),
            ),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.verified_user_outlined, size: 16, color: grey),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  l.t('dappHomeSafety', {
                    'default':
                        'Always check the address before connecting your wallet.',
                  }),
                  style: TextStyle(color: grey, fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SiteTile extends StatelessWidget {
  final PopularDapp site;
  final String description;
  final VoidCallback onTap;

  const _SiteTile({
    required this.site,
    required this.description,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withOpacity(0.06),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: site.color,
                  shape: BoxShape.circle,
                ),
                child: Text(
                  site.mark,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      site.name,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    // Two lines on a small phone / with a large font
                    // instead of «Лучшая цена обмена среди…».
                    Text(
                      description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.6),
                        fontSize: 13,
                      ),
                    ),
                    Text(
                      site.host,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.38),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right,
                  color: Colors.white.withOpacity(0.4)),
            ],
          ),
        ),
      ),
    );
  }
}
