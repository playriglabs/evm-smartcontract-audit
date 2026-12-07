# Scope

Source commit: `playriglabs/mayarin@261743a17cc2a4967c55f84e9c1f68b36cc493ba`.

## Tier 1: live on mainnet

Priority. These contracts hold or move funds today.

| Contract                                  | Lines | Notes                                                    |
| ----------------------------------------- | ----: | -------------------------------------------------------- |
| `src/PaymentRouter.sol`                   |   560 | Atomic receive, swap and settle with a signed EIP-712 order |
| `src/libraries/OrderHash.sol`             |    36 | EIP-712 struct hash; must match the off-chain signer     |
| `src/DepositForwarderFactory.sol`         |    83 | CREATE2 deposit addresses                                |
| `src/DepositForwarder.sol`                |    87 | Sweeps a deposit to an immutable destination             |
| `src/interfaces/IPermit2.sol`             |    38 | Only check that it matches canonical Permit2             |

### Deployed addresses

Each address is the same on Base (8453), Polygon (137), Arbitrum One (42161),
OP Mainnet (10), Celo (42220) and BNB Chain (56). The source is verified on
each chain's explorer.

| Contract                  | Address                                      |
| ------------------------- | -------------------------------------------- |
| `PaymentRouter`           | `0x8f90e9ad0120dd03352a2bc01bdf302447fb2537` |
| `TimelockController` (OZ) | `0xbfc95af1706aa271f0207575cff31cc32ad7656f` |
| `DepositForwarderFactory` | `0x0dc52ff8d7d82d1c43827640de024da88c14224b` |

Roles and parameters, read from Base on 7 Dec 2026:

| Role                                                    | Holder                                         |
| ------------------------------------------------------- | ---------------------------------------------- |
| `DEFAULT_ADMIN_ROLE`, `CONFIG_ROLE` on the router       | Timelock (48h delay, `172800`)                 |
| Timelock proposer, executor and admin                   | Multisig Safe `0x42c0c7817B3597838318693A1dA85A54C6877067` |
| `GUARDIAN_ROLE` (instant pause; unpause goes through the timelock) | EOA `0x62C36870525AEf8eA7b2FF0B5624f1cf9F65f93a` |
| `feeRecipient`                                          | Treasury Safe `0x6e97f117D9f34A6711Bd70940f9D165bD8C389d3` |
| Order `signer`                                          | `0x781bcBF9ea3D278c0FC0f088213B60b2969DE40F` (AWS KMS key, see `docs/quote-signing.md`) |
| Forwarder `destination`                                 | Operator `0x3Fd1D43bFEfFf717A064FebBD7c0bD370f09c2F6` |
| Permit2                                                 | Canonical `0x000000000022D473030F116dDEE9F6B43aC78BA3` |

Bootstrap settlement asset per chain is native USDC, or USDC on BNB Chain.
Further routers and assets were added through the timelock with
`script/ConfigurePaymentRouter.s.sol`.

## Tier 2: testnet only, planned for mainnet

| Contract                  | Lines | Notes                                                         |
| ------------------------- | ----: | ------------------------------------------------------------- |
| `src/EscrowFactoryV2.sol` |   197 | Escrow with a dispute bond, arbiter split and timed release   |
| `src/EscrowVaultV2.sol`   |    31 | Per-escrow CREATE2 vault                                      |
| `src/PayoutBatcher.sol`   |    49 | Batch `transferFrom` from the caller                          |

## Out of scope

- `src/EscrowFactory.sol` and `src/EscrowVault.sol`. These are v1, replaced by
  v2, and never deployed to mainnet.
- OpenZeppelin and forge-std library code. This includes `TimelockController`;
  only its configuration above is in scope.
- `test/` and `script/`. They are reference material only.
- Off-chain components: quote engine, executor, API.

## Accepted by design (not findings)

These come from [docs/payment-router.md](docs/payment-router.md) and
[docs/threat-model.md](docs/threat-model.md).

1. **The merchant receives `minOut − fee`, and the slippage check runs on
   `minOut` before the fee.** `fee` is a signed absolute amount, not a
   percentage of output, so `output >= minOut` is the same as the merchant's net
   being at least `minOut − fee`. Any excess `output − minOut` is refunded to
   `refundTo` in the settlement asset. The payer bears the slippage, because the
   quote is grossed up by `slippageBps`. See decision #8.
2. **Route and calldata are unsigned and supplied by the caller.** They are
   bounded by the router whitelist, an exact approval that is reset to 0, and a
   hard revert on `minOut` (decision #3).
3. **The guardian can pause instantly; only the timelock can unpause.** A
   compromised guardian can cause a denial of service but cannot move funds.
4. **Tokens donated to the router are stuck and cannot be swept.** This is
   intentional: there is no sweep path, and balances are checked against a
   baseline taken at the start of the call.
5. **No on-chain oracle.** `minOut` is priced off-chain and signed.
6. **The forwarder sweep has no access control.** The destination is immutable,
   so any caller can only move funds to where they were already going.
7. **On the deposit path, funds pass through the operator key's custody.** See
   the threat model section "Operator custody on the deposit path".

## Severity

Use the Immunefi Vulnerability Severity Classification System v2.3. Tier 1
findings are rated against the live mainnet deployment.
