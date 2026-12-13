import 'package:ibiti_guardian/services/localization_service.dart';
import 'package:ibiti_guardian/models/transaction_request.dart';
import 'package:ibiti_guardian/services/policy/validators/epk_validator.dart';
import 'package:ibiti_guardian/services/policy/validators/epk_validator_result.dart';
import 'package:ibiti_guardian/services/vault/epk_policy_manager.dart';
import 'package:ibiti_guardian/services/threat_intelligence_service.dart';

/// Rejects a recipient, spender or contract that the threat feed (GoPlus:
/// SlowMist, BlockSec, ...) reports as a scam, drainer or sanctioned address.
/// A feed outage passes: other Guardian checks still run.
class ThreatFeedBlocklistValidator extends EPKValidator {
  const ThreatFeedBlocklistValidator() : super('ThreatFeedBlocklistValidator');

  @override
  Future<EpkValidatorResult> validate(
      TransactionRequest tx, EpkState state) async {
    if (!state.hasThreatFeedBlocklistValidator) {
      return EpkValidatorResult.pass();
    }

    final toAddress = tx.spenderAddress ?? tx.toAddress;

    final threatService = ThreatIntelligenceService.instance;
    final threatRecord = await threatService.check(
        chainId: tx.chainId, address: toAddress, chainKey: tx.chainKey);

    if (threatRecord != null) {
      return EpkValidatorResult.reject(
        reason: 'THREAT_FEED_MATCH',
        severity: 'danger',
        userMessage: LocalizationService.instance.t('threatAddressFlagged', {
          'default':
              'Blocked: this address is reported as a scam or theft address by security databases. Do not send funds there.',
        }),
        debugDetails:
            'Matched blocklist record: ${threatRecord.label} (Base Risk ${threatRecord.baseRiskWeight})',
      );
    }

    return EpkValidatorResult.pass();
  }
}
