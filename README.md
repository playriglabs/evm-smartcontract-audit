# Mayarin smart contract audit

Audit snapshot of the Mayarin EVM contracts. It is a standalone Foundry
project and needs no monorepo checkout.

- **Source commit:** `playriglabs/mayarin@e51494ce61873358eaf6fa520fde1da5f3c9a8e5`
  (`main`, 10 Dec 2026): PaymentRouter 2.0.0, the fixes for this audit's findings.
  The audited snapshot was `261743a17cc2a4967c55f84e9c1f68b36cc493ba` (7 Dec 2026).
- **Scope, deployed addresses and accepted design decisions:** [SCOPE.md](SCOPE.md)

## Build and test

```bash
git clone --recurse-submodules https://github.com/playriglabs/smartcontract-audit.git
cd smartcontract-audit
forge build
forge test
```

Expected result: 181 passed, 1 skipped. The skipped test,
`RealPermit2.t.sol`, is a fork test and runs only with `BASE_SEPOLIA_RPC_URL`
set.

The compiler settings are the ones the deployed contracts used: solc `0.8.37`,
`evm_version = cancun`, optimizer 200 runs, `via_ir = true`. Dependencies:
OpenZeppelin Contracts `v5.6.1`, forge-std pinned to `1eea5ba`.

Static analysis configs (`slither.config.json`, `echidna.yaml`) are
included. Earlier Slither results are in
[docs/contract-review.md](docs/contract-review.md).

## Fix review (PaymentRouter 2.0.0)

Only `PaymentRouter` changes; the deposit forwarder factory is not redeployed
(#3 is mitigated off-chain). Regressions for every finding are in
`test/AuditFixes.t.sol`, one section per audit ID.

| Finding | Issue | Fix |
| --- | --- | --- |
| M-01 | #1 | `payEth` reverts `NativeLeftInRouter` if the DEX router's native balance grew during the swap |
| M-02 | #2 | A revoked merchant Safe is refused whether or not the registry is enforced; revoking `address(0)` is refused |
| L-02 | #4 | A failed `permit()` is tolerated; `transferFrom` enforces the allowance and pulls only from `msg.sender` |
| L-03 | #5 | The fee transfer is skipped when `order.fee == 0` |
| I-01 | #7 | `renounceRole(GUARDIAN_ROLE)` reverts; revoking a never-registered Safe is refused while the registry is enforced |
| I-02 | #8 | `refundTo`/`merchantSafe` equal to the router are refused; `payERC20` spends the input actually received |
| I-03 | #9 | The guardian can remove a router, input asset or settlement asset at once; adds stay behind the timelock |
| M-03 | #10 | New unsigned last argument `residueTokens` on `payEth`/`payERC20`; growth in those tokens is sent to the signed `refundTo` |
| — | #3, #6 | Not changed on-chain (#3 mitigated off-chain, #6 acknowledged) |

Also changed: the constructor takes `routers[]` and `inputAssets[]` so a
redeploy has its whitelist at once, and `DeployPaymentRouter` can reuse an
existing timelock (`REUSE_TIMELOCK`). The EIP-712 `Order` type is unchanged.

## Layout

| Path                    | What                                                                      |
| ----------------------- | ------------------------------------------------------------------------- |
| `src/`                  | Contracts under review                                                    |
| `test/`                 | Unit, fuzz, adversarial and invariant tests (`Invariants.t.sol`)          |
| `script/`               | Deploy and configure scripts, which show the exact constructor arguments  |
| `vectors/`              | EIP-712 order-hash vectors shared with the off-chain signer               |
| `docs/payment-router.md` | Design record: architecture, invariants, decisions #1–#12, admin model   |
| `docs/threat-model.md`  | Accepted and bounded risks                                                |
| `docs/quote-signing.md` | Who signs `Order`s and how the key is held                                |
| `docs/escrow.md`        | Escrow design (v1 and v2)                                                 |
| `docs/contract-review.md` | Prior internal review notes and Slither triage                          |

The docs are copied from the monorepo unchanged, so links that point to paths
outside this repo will not resolve here.
