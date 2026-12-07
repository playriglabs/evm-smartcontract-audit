# Mayarin smart contract audit

Audit snapshot of the Mayarin EVM contracts. It is a standalone Foundry
project and needs no monorepo checkout.

- **Source commit:** `playriglabs/mayarin@261743a17cc2a4967c55f84e9c1f68b36cc493ba`
  (`main`, 7 Dec 2026)
- **Scope, deployed addresses and accepted design decisions:** [SCOPE.md](SCOPE.md)

## Build and test

```bash
git clone --recurse-submodules https://github.com/playriglabs/smartcontract-audit.git
cd smartcontract-audit
forge build
forge test
```

Expected result: 150 passed, 1 skipped. The skipped test,
`RealPermit2.t.sol`, is a fork test and runs only with `BASE_SEPOLIA_RPC_URL`
set.

The compiler settings are the ones the deployed contracts used: solc `0.8.37`,
`evm_version = cancun`, optimizer 200 runs, `via_ir = true`. Dependencies:
OpenZeppelin Contracts `v5.6.1`, forge-std pinned to `1eea5ba`.

Static analysis configs (`slither.config.json`, `echidna.yaml`) are
included. Earlier Slither results are in
[docs/contract-review.md](docs/contract-review.md).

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
