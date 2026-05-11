# Roulette on-chain gaming (Foundry)

Foundry Solidity project showcasing a **gaming-style PLAY token**, **custodial vault** (stablecoin-backed mint/redeem), and **European roulette** resolved with **Chainlink VRF**.

## Contracts

| Contract       | Role |
|----------------|------|
| `PlayToken`    | ERC-20 PLAY (Solady); mint/burn only by roles; pausable transfers. |
| `Vault`        | Whitelisted stablecoins → PLAY 1:1; redemption; house profit withdrawal (PLAY burns for stablecoins). |
| `Roulette`     | VRF-backed bets; escrowed PLAY; house wallet funds win **profit** (no inflationary wins). |

Libraries: OpenZeppelin access control/pausable, Solady ERC20/transfers, Chainlink `VRFConsumerBaseV2Plus`.

## Prerequisites

- [Foundry](https://book.getfoundry.sh/getting-started/installation)
- Dependencies: run `forge install` as needed (`lib/` tracks submodules).

## Commands

```bash
forge build
forge test -vvv
forge fmt --check
```

## Deploy

`script/Deploy.s.sol` broadcasts `Deploy.run()`.

If `VRF_COORDINATOR`, `VRF_SUBSCRIPTION_ID`, or `VRF_KEY_HASH` is unset/zero, Roulette deployment is skipped and only PlayToken + Vault are deployed.

Relevant optional environment variables:

- `HOUSE_RESERVE_WALLET`, `VAULT_INITIAL_ADMIN` (defaults: deployer broadcast account)
- `VRF_COORDINATOR`, `VRF_SUBSCRIPTION_ID`, `VRF_KEY_HASH`
- `VRF_CALLBACK_GAS_LIMIT`, `VRF_REQUEST_CONFIRMATIONS`, `VRF_NATIVE_PAYMENT`
- `ROULETTE_MIN_BET`, `ROULETTE_RECOVERY_TIMEOUT_SECONDS`

Example (fill RPC and key/material as you normally would for Forge):

```bash
export VRF_COORDINATOR=0x...
export VRF_SUBSCRIPTION_ID=1
export VRF_KEY_HASH=0x...
forge script script/Deploy.s.sol:Deploy --rpc-url "$RPC_URL" --broadcast
```

After deploy you still run **`PlayToken`** `grantRole(MINTER_ROLE, vault)`, register **accepted stablecoins** on Vault, assign **HOUSE_ROLE**, and set house PLAY allowance for Roulette as needed—the script only deploys constructors and grants Vault **`ROULETTE_ROLE`** to Roulette when it is deployed.

## Repository layout

- `src/` — contracts and interfaces  
- `test/` — unit + integration tests (VRF mocks)  
- `script/` — deployment and network structs  
- `lib/` — Foundry dependencies  

`cache/` and `out/` are build outputs (ignored by git).
