import 'package:flutter/material.dart';
import 'package:ibiti_guardian/theme/guardian_colors.dart';
import 'package:ibiti_guardian/theme/guardian_text_styles.dart';
import 'package:ibiti_guardian/services/audit_log_service.dart';
import 'package:ibiti_guardian/services/localization_service.dart';

class AuditHistoryScreen extends StatefulWidget {
  const AuditHistoryScreen({super.key});

  @override
  State<AuditHistoryScreen> createState() => _AuditHistoryScreenState();
}

class _AuditHistoryScreenState extends State<AuditHistoryScreen> {
  final _service = AuditLogService.instance;

  @override
  Widget build(BuildContext context) {
    final entries = _service.entries;

    return Scaffold(
      backgroundColor: GuardianColors.background,
      appBar: AppBar(
        title: Text(LocalizationService.instance.t('auditHistoryTitle'),
            style: GuardianTextStyles.headline.copyWith(fontSize: 20)),
        backgroundColor: GuardianColors.background,
        elevation: 0,
        centerTitle: true,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new,
              color: GuardianColors.textPrimary, size: 24),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: entries.isEmpty
          ? Center(
              child: Text(
                LocalizationService.instance.t('auditEmpty', {
                  'default':
                      'The log is empty.\nNo actions have been carried out yet.',
                }),
                textAlign: TextAlign.center,
                style: GuardianTextStyles.bodySecondary,
              ),
            )
          : ListView.separated(
              // Edge-to-edge: the last entry scrolls clear of the system
              // navigation bar.
              padding: EdgeInsets.fromLTRB(
                  16, 24, 16, 24 + MediaQuery.paddingOf(context).bottom),
              itemCount: entries.length,
              separatorBuilder: (_, __) => const SizedBox(height: 16),
              itemBuilder: (context, index) {
                final e = entries[index];
                final isSuccess = e.result.success;
                final isBlock = !isSuccess;

                return Container(
                  decoration: BoxDecoration(
                    color: GuardianColors.surfaceElevated,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isBlock
                          ? GuardianColors.danger.withOpacity(0.5)
                          : GuardianColors.success.withOpacity(0.3),
                    ),
                  ),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          // A long label («ОТЗЫВ РАЗРЕШЕНИЯ») wraps beside
                          // the date instead of pushing it off the card.
                          Flexible(
                            child: Row(
                              children: [
                                Icon(
                                  isBlock
                                      ? Icons.block
                                      : Icons.check_circle_outline,
                                  color: isBlock
                                      ? GuardianColors.danger
                                      : GuardianColors.success,
                                  size: 18,
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    _auditLabel(e.actionLabel),
                                    style:
                                        GuardianTextStyles.titleMedium.copyWith(
                                      color: isBlock
                                          ? GuardianColors.danger
                                          : GuardianColors.textPrimary,
                                      fontWeight: FontWeight.bold,
                                      letterSpacing: 1.1,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _formatDate(e.initiatedAt),
                            style: GuardianTextStyles.caption
                                .copyWith(color: GuardianColors.textSecondary),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.info_outline,
                              color: GuardianColors.info, size: 16),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _auditSummary(e.summary),
                              style: GuardianTextStyles.bodyPrimary
                                  .copyWith(fontSize: 14),
                            ),
                          ),
                        ],
                      ),
                      if (isBlock && e.result.message.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: GuardianColors.danger.withOpacity(0.1),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Icon(Icons.warning_amber,
                                  color: GuardianColors.danger, size: 16),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  LocalizationService.instance
                                      .t('auditBlocked', {
                                    'msg': e.result.message,
                                    'default': 'Blocked: ${e.result.message}',
                                  }),
                                  style: GuardianTextStyles.caption
                                      .copyWith(color: GuardianColors.danger),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      if (isSuccess && e.result.txHash != null) ...[
                        const SizedBox(height: 12),
                        Text(
                          'Tx: ${e.result.txHash}',
                          style: GuardianTextStyles.caption.copyWith(
                              color: GuardianColors.textSecondary,
                              fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
    );
  }

  String _formatDate(DateTime at) {
    final t = LocalizationService.instance;
    final date = at.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final aDate = DateTime(date.year, date.month, date.day);
    final timeStr =
        '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';

    if (aDate == today) {
      return t.t('auditToday', {'time': timeStr, 'default': 'Today, $timeStr'});
    } else if (aDate == DateTime(now.year, now.month, now.day - 1)) {
      return t.t('auditYesterday',
          {'time': timeStr, 'default': 'Yesterday, $timeStr'});
    }
    return '${date.day.toString().padLeft(2, '0')}.${date.month.toString().padLeft(2, '0')}.${date.year} $timeStr';
  }
}

/// The entry kind in the app language. Entries are stored with English
/// codes; the common ones are shown translated, the rest as they are.
String _auditLabel(String code) {
  const keys = {
    'NETWORK': 'auditLabelNetwork',
    'COPY': 'auditLabelCopy',
    'SEND': 'auditLabelSend',
    'SWAP': 'auditLabelSwap',
    'APPROVE': 'auditLabelApprove',
    'REVOKE': 'auditLabelRevoke',
    'MARKET_SWAP_ALLOWED': 'auditLabelSwapAllowed',
    'MARKET_SWAP_BLOCKED': 'auditLabelSwapBlocked',
    'AUTOMATION_SYSTEM': 'auditLabelAutomation',
    'RECONCILIATION_CORRECTION': 'auditLabelReconcile',
    'AI WHITELIST': 'auditLabelWhitelist',
  };
  final key = keys[code.toUpperCase()];
  return key == null
      ? code.toUpperCase()
      : LocalizationService.instance.t(key).toUpperCase();
}

/// The two most frequent summaries, translated; others as stored.
String _auditSummary(String summary) {
  final l = LocalizationService.instance;
  final network =
      RegExp(r'^Switched network (.+) -> (.+)$').firstMatch(summary);
  if (network != null) {
    return l.t('auditSummaryNetwork',
        {'from': network.group(1)!, 'to': network.group(2)!});
  }
  final copy = RegExp(r'^Copied (.+) address (.+)$').firstMatch(summary);
  if (copy != null) {
    return l.t('auditSummaryCopy',
        {'network': copy.group(1)!, 'address': copy.group(2)!});
  }
  return summary;
}
