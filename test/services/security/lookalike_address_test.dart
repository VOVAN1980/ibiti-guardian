import 'package:flutter_test/flutter_test.dart';
import 'package:ibiti_guardian/models/execution_path.dart';
import 'package:ibiti_guardian/models/intent_data.dart';
import 'package:ibiti_guardian/models/policy_profile.dart';
import 'package:ibiti_guardian/models/rpc_simulation_result.dart';
import 'package:ibiti_guardian/models/simulation_result.dart';
import 'package:ibiti_guardian/models/transaction_request.dart';
import 'package:ibiti_guardian/services/execution/transaction_explainer.dart';
import 'package:ibiti_guardian/services/execution/transaction_simulator.dart';
import 'package:ibiti_guardian/services/policy/guardian_policy_engine.dart';
import 'package:ibiti_guardian/services/security/ai_control_service.dart';
import 'package:ibiti_guardian/services/security/lookalike_address.dart';

// Synthetic addresses: no user's account belongs in a committed fixture.
// The exchange the owner pays, and a planted copy with its start and end.
const _exchange = '0xAbC1111111111111111111111111111111111DeF';
const _planted = '0xabc2222222222222222222222222222222222def';
const _me = '0x5550000000000000000000000000000000000777';
const _copyOfMe = '0x5559999999999999999999999999999999999777';
const _stranger = '0x1234567890123456789012345678901234567890';
const _usdt = '0x55d398326f99059ff775485246999027b3197955';

const _known = [
  KnownAddress(_exchange, label: 'MEX'),
  KnownAddress(_me, own: true),
];

TransactionRequest _send(String to, {bool ownWindow = true}) =>
    TransactionRequest(
      type: TransactionType.send,
      fromAddress: _me,
      toAddress: to,
      tokenSymbol: 'USDT',
      tokenContract: _usdt,
      amount: 10,
      chainId: 56,
      chainKey: 'bsc',
      sourceIntent: IntentData(
        type: IntentType.sendAsset,
        rawInput: 'send',
        origin: ownWindow ? IntentOrigin.wallet : IntentOrigin.market,
      ),
    );

void main() {
  setUp(() {
    LookalikeAddress.knownSource = () => _known;
    AiControlService.instance.setSettingsForTest(const AiControlSettings(
      mode: AiMode.fullAutonomy,
      allowedActions: [AiAction.send],
    ));
  });

  group('LookalikeAddress.find', () {
    test('a planted copy of a contact is caught, whatever the letter case', () {
      final hit = LookalikeAddress.find(_planted);
      expect(hit?.label, 'MEX');
      expect(
          LookalikeAddress.find(_planted.toUpperCase().replaceFirst('X', 'x'))
              ?.label,
          'MEX');
    });

    test('the contact itself and unrelated addresses pass', () {
      expect(LookalikeAddress.find(_exchange.toLowerCase()), isNull);
      expect(LookalikeAddress.find(_stranger), isNull);
    });

    test('an address the owner also saved is not a copy', () {
      expect(
          LookalikeAddress.find(
              _planted, [..._known, const KnownAddress(_planted)]),
          isNull);
    });

    test('a copy of the wallet\'s own address is caught', () {
      expect(LookalikeAddress.find(_copyOfMe)?.own, isTrue);
    });

    test('Tron addresses compare case-sensitively, past the leading T', () {
      const tron = 'TAbcQ2vX8m5pLz9rT1wK7nY3hJ6dF4sAqz';
      const tronCopy = 'TAbcR7kP2nW9xC5vB8mL3tY6gH1jD4sAqz';
      const known = [KnownAddress(tron, label: 'Friend')];
      expect(LookalikeAddress.find(tronCopy, known)?.label, 'Friend');
      expect(LookalikeAddress.find('TaBCR7kP2nW9xC5vB8mL3tY6gH1jD4sAqz', known),
          isNull);
    });
  });

  group('every send is checked', () {
    test('the static check flags a planted recipient as a warning', () {
      final sim = TransactionSimulator.analyze(_send(_planted));
      expect(sim.flags, contains(SimulationFlag.lookalikeRecipient));
      expect(sim.risk, SimulationRisk.warning);
      expect(TransactionSimulator.analyze(_send(_exchange)).flags,
          isNot(contains(SimulationFlag.lookalikeRecipient)));
    });

    test(
        'the owner\'s own Send window warns in red and needs "I checked"; '
        'the card says which contact is copied, in full', () {
      final tx = _send(_planted);
      final sim = TransactionSimulator.analyze(tx);
      final policy = GuardianPolicyEngine.checkV3(
          tx,
          sim,
          RpcSimulationResult.ok(),
          PolicyProfile.safe(),
          ExecutionPath.fallback);
      expect(policy.blocked, isFalse);
      expect(policy.severity, PolicySeverity.danger);

      final explanation = TransactionExplainer.explainV3(
          tx,
          sim,
          RpcSimulationResult.ok(),
          policy,
          PolicyProfile.safe(),
          ExecutionPath.fallback);
      expect(explanation.alert, contains('«MEX»'));
      expect(explanation.alert, contains(_exchange));
      expect(explanation.warnings, contains(explanation.alert));
    });

    test('the AI never sends to a planted address', () {
      final tx = _send(_planted, ownWindow: false);
      final policy = GuardianPolicyEngine.checkV3(
          tx,
          TransactionSimulator.analyze(tx),
          RpcSimulationResult.ok(),
          PolicyProfile.safe(),
          ExecutionPath.fallback);
      expect(policy.blocked, isTrue);
      expect(policy.appliedRules, contains('LOOKALIKE_RECIPIENT_BLOCK'));
      expect(policy.reason, contains('«MEX»'));

      final ok = _send(_exchange, ownWindow: false);
      expect(
          GuardianPolicyEngine.checkV3(
                  ok,
                  TransactionSimulator.analyze(ok),
                  RpcSimulationResult.ok(),
                  PolicyProfile.safe(),
                  ExecutionPath.fallback)
              .appliedRules,
          isNot(contains('LOOKALIKE_RECIPIENT_BLOCK')));
    });
  });
}
