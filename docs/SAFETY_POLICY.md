# Safety Policy & Shield Parameters

Safety is the primary value proposition of **IBITI Guardian**. Unlike traditional wallets or AI assistants that blindly sign user or agent requests, Guardian acts as a protective shield checking every parameter.

---

## 🧠 AI Autonomy Modes

| Autonomy Mode | Execution Behavior | Verification Requirement | Best For |
|---------------|-------------------|--------------------------|----------|
| **Manual** | AI only provides explanations and checks prices. Cannot prepare or execute transactions. | N/A (Blocked) | Reviewing code and learning |
| **Guarded** | AI drafts the transaction, but the user must explicitly sign via biometrics/PIN on screen. | PIN or Biometric Unlock | Standard daily trading |
| **Full Autonomy** | AI automatically executes trades when conditions are met. | Zero-click (auto-signing within limits) | Automated algorithmic radar trading |

---

## 📊 Execution Limits (Shield Constraints)

The Policy Engine checks every transaction against these strict, user-defined thresholds:

* **Per-Transaction Limit**: Prevents the AI from accidentally placing a massive order (e.g. $10,000 instead of $10).
* **Daily Budget Limit**: Restricts the maximum cumulative dollar volume allowed in a 24-hour period.
* **Minimum Order Size**: Blocks orders below exchange minimums (e.g., MEXC's $5 minimum) to prevent wasting funds on incomplete executions.
* **Allowed Networks & Assets**: Limits execution to pre-approved networks (e.g., BSC, Polygon) and tokens (e.g., SOL, USDT) to block rugpulls or spam coins.
* **Allowed Platform Status**: Only allows actions on active, connected CEXs or verified Web3 RPC endpoints.

---

## 🚨 Safety Gates & Guards

### 1. Pre-flight simulation and SandboxGuard
* **Simulation**: before signing, every EVM transaction is simulated over RPC (`eth_call` / gas estimate). A predicted revert is shown to the user before any gas is spent. Solana gets a balance check before signing; Tron a transfer-build check.
* **SandboxGuard**: decides whether an AI-prepared action may run on its own (only in the Autonomous mode, only for allowed actions, never on a fallback execution path); otherwise it goes to the user for confirmation.
* Not implemented yet (planned): comparing simulated balances before/after a call, and proxy / self-destruct detection of the target contract.

### 2. Slippage & Price Impact Caps
* **Price Impact**: a price impact above **1%** is flagged as a warning; above **5%** the app shows a red danger warning and the swap needs the user's explicit confirmation (it is not executed silently).
* **Slippage Cap**: User-defined slippage tolerance (max Bps) is checked against the swap provider routing.

### 3. Unlimited Approval Protection
Web3 apps commonly request "unlimited approvals" to spend tokens, leaving users vulnerable. IBITI Guardian:
* Restricts unlimited approvals by default.
* Automatically limits approvals to the exact amount required for the specific transaction, unless overridden by explicit policies.

### 4. High-Risk Wallet Downgrade Heuristic
If a static check flags an address as high-risk (untrusted contract, young age), the transaction is blocked. However, if the address is added to the user's **Trusted Address Book**, the policy engine automatically downgrades the risk rating to a warning confirmation, allowing the trade to proceed under manual supervision.

### 5. CEX Withdrawal Keys Safety
Create exchange API keys **without withdrawal rights**. When a new key is connected, the app reads its permissions on Binance, OKX and Gate.io and refuses a key that can withdraw. For MEXC the app does not check the key's permissions yet; it shows a warning to disable withdrawals in the MEXC API settings.

### 6. Scam-address check
Before signing a send, swap, approval or dApp request, the recipient, spender or contract address is checked against the GoPlus Security feed (reports from SlowMist, BlockSec and others). A reported address is blocked. Answers are cached on the device for a day; if the feed does not answer, nothing is blocked and the other checks still run. Covered: EVM networks and Tron (GoPlus does not cover Solana).
