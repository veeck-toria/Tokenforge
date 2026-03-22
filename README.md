# Tokenforge

**Bitcoin Asset Tokenization Bridge on Stacks**

Tokenforge is a Clarity smart contract that enables the fractionalization of Bitcoin-denominated assets — both real-world and digital — into transferable Stacks tokens. Asset issuers register BTC-collateralized assets, custodians manage pricing and compliance, and holders can mint, transfer, and redeem fractions back to native Bitcoin.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
  - [Asset Types](#asset-types)
  - [Roles](#roles)
  - [Fee Model](#fee-model)
  - [Redemption Lifecycle](#redemption-lifecycle)
- [Contract Functions](#contract-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Asset Registration](#asset-registration)
  - [Oracle / Price Updates](#oracle--price-updates)
  - [Minting](#minting)
  - [Burning](#burning)
  - [Transfers](#transfers)
  - [Redemptions](#redemptions)
  - [KYC Management](#kyc-management)
  - [Operator Management](#operator-management)
  - [Asset Freeze / Unfreeze](#asset-freeze--unfreeze)
  - [Admin Functions](#admin-functions)
- [Error Codes](#error-codes)
- [Installation](#installation)
- [Deployment](#deployment)
- [Testing](#testing)
- [Security Considerations](#security-considerations)

---

## Overview

Tokenforge acts as a bridge between Bitcoin-denominated value and the Stacks ecosystem. An issuer registers an asset with a defined BTC collateral value and a maximum supply of fractional tokens. A custodian maintains the on-chain oracle price and manages KYC approvals. Token holders can transfer fractions peer-to-peer or submit redemption requests to receive BTC back to a native Bitcoin address.

All operations are subject to bridge-level controls: fees collected on minting, transfers, and redemptions flow to a configurable treasury address, and the entire bridge can be paused by the contract owner in an emergency.

---

## Features

- **Multi-type asset tokenization** — supports real-world assets, digital assets, and BTC fund/index tokens
- **Fractional token model** — each registered asset has a configurable decimal precision and maximum supply cap
- **BTC-denominated oracle pricing** — custodians push per-fraction prices in satoshis; staleness is enforced at 144 blocks (~24 hours)
- **Permissioned minting** — only the asset custodian or contract owner can mint fractions
- **ERC-20-style allowances and operator delegation** — holders approve spenders or authorize operators per asset
- **KYC gating** — assets can require whitelist approval before minting, transferring, or redeeming
- **Redemption pipeline** — holders submit BTC destination addresses; custodians approve or reject; fractions are burned on completion or refunded on rejection/cancellation
- **Asset freeze controls** — custodian or owner can freeze individual assets to halt all transfers and mints
- **Global bridge pause** — owner can halt all operations across every asset simultaneously
- **On-chain fee accounting** — mint, redeem, and transfer fees tracked per asset; all capped at 5% (500 bps)
- **Total Value Locked tracking** — global TVL in satoshis updated on asset registration and custodian TVL updates

---

## Architecture

### Asset Types

| Constant | Value | Description |
|---|---|---|
| `ASSET-TYPE-REAL-WORLD` | `1` | Tokenized physical or off-chain BTC-denominated assets |
| `ASSET-TYPE-DIGITAL` | `2` | Tokenized on-chain or digital BTC-denominated assets |
| `ASSET-TYPE-FUND` | `3` | BTC fund or index basket tokens |

### Roles

| Role | Description |
|---|---|
| **Contract Owner** | The `tx-sender` at deployment. Has global administrative power: pause bridge, set fees, set treasury, update max supply, and override any asset action. |
| **Issuer** | The principal that registers an asset. Can update asset metadata URI and toggle KYC requirements. |
| **Custodian** | Per-asset trusted party. Pushes oracle prices, mints fractions, manages KYC approvals, freezes/unfreezes the asset, processes redemptions, and updates TVL. |
| **Operator** | A principal authorized by the contract owner or custodian to transfer fractions on behalf of any holder for a specific asset, without an explicit per-user allowance. |
| **Holder** | Any principal holding fractions of a registered asset. Can transfer (subject to KYC), approve spenders, request redemptions, and burn their own tokens. |

### Fee Model

Fees are expressed in basis points (bps) where 10,000 = 100%.

| Fee Type | Default | Maximum | Applied To |
|---|---|---|---|
| Mint fee | 50 bps (0.5%) | 500 bps (5%) | Gross amount minted |
| Redeem fee | 75 bps (0.75%) | 500 bps (5%) | Fraction amount submitted for redemption |
| Transfer fee | 10 bps (0.1%) | 500 bps (5%) | Gross amount transferred |

Fees are deducted from the gross amount and credited as fractions to the treasury address. The net amount (gross minus fee) is delivered to the recipient.

### Redemption Lifecycle

```
Holder calls request-redemption
        |
        v
Status: PENDING  (fractions locked, fee sent to treasury)
        |
        +---> Custodian/owner calls process-redemption (approved=true)
        |             --> Status: COMPLETED, fractions burned, BTC tx ID recorded
        |
        +---> Custodian/owner calls process-redemption (approved=false)
        |             --> Status: REJECTED, net fractions refunded to requester
        |
        +---> Requester or owner calls cancel-redemption
                      --> Status: REJECTED, net fractions refunded to requester
```

Each user may have at most one pending redemption per asset at any time.

---

## Contract Functions

### Read-Only Functions

#### `get-asset`

```clarity
(get-asset (asset-id uint))
```

Returns the full asset record for a given `asset-id`, or `none` if not found. Includes name, symbol, type, supply, BTC value, custodian, freeze status, and metadata URI.

---

#### `get-token-balance`

```clarity
(get-token-balance (asset-id uint) (holder principal))
```

Returns the fractional token balance of `holder` for the specified asset. Returns `u0` if no balance exists.

---

#### `get-allowance`

```clarity
(get-allowance (asset-id uint) (owner principal) (spender principal))
```

Returns the amount `spender` is approved to transfer on behalf of `owner` for the given asset.

---

#### `get-redemption`

```clarity
(get-redemption (redemption-id uint))
```

Returns the full redemption record for the given ID, including requester, fraction amount, BTC destination, status, timestamps, BTC tx ID, and fee paid.

---

#### `get-pending-redemption`

```clarity
(get-pending-redemption (asset-id uint) (requester principal))
```

Returns the redemption ID of the active pending redemption for a user on a specific asset, or `none` if none exists.

---

#### `get-oracle-price`

```clarity
(get-oracle-price (asset-id uint))
```

Returns the current oracle entry for an asset: price per fraction in satoshis, the block height it was last updated, and the updater principal.

---

#### `is-price-fresh`

```clarity
(is-price-fresh (asset-id uint))
```

Returns `true` if the oracle price for the asset was updated within the last 144 blocks (~24 hours). Returns `false` if stale or no oracle entry exists.

---

#### `get-fees-collected`

```clarity
(get-fees-collected (asset-id uint))
```

Returns the cumulative fees collected for an asset broken down into `mint-fees`, `redeem-fees`, and `transfer-fees` (all in fraction units).

---

#### `get-kyc-status`

```clarity
(get-kyc-status (asset-id uint) (user principal))
```

Returns `true` if the user passes KYC for the given asset (either KYC is not required, or the user is whitelisted). Returns `false` otherwise.

---

#### `is-operator-authorized`

```clarity
(is-operator-authorized (asset-id uint) (operator principal))
```

Returns `true` if `operator` has been granted global operator status for the asset.

---

#### `get-bridge-status`

```clarity
(get-bridge-status)
```

Returns a summary of the entire bridge state: pause status, total registered assets, total value locked in satoshis, current fee rates, and the treasury address.

---

#### `estimate-mint-fee`

```clarity
(estimate-mint-fee (amount uint))
```

Returns the mint fee in fractions for a given gross amount using the current `mint-fee-bps` rate.

---

#### `estimate-redeem-fee`

```clarity
(estimate-redeem-fee (amount uint))
```

Returns the redeem fee in fractions for a given gross amount using the current `redeem-fee-bps` rate.

---

#### `estimate-transfer-fee`

```clarity
(estimate-transfer-fee (amount uint))
```

Returns the transfer fee in fractions for a given gross amount using the current `transfer-fee-bps` rate.

---

#### `get-fraction-value-sats`

```clarity
(get-fraction-value-sats (asset-id uint) (fraction-amount uint))
```

Returns `(some uint)` with the total satoshi value of `fraction-amount` fractions based on the current oracle price, or `none` if no oracle price exists.

---

#### `get-next-asset-id`

```clarity
(get-next-asset-id)
```

Returns the next asset ID that will be assigned on the next `register-asset` call.

---

#### `get-next-redemption-id`

```clarity
(get-next-redemption-id)
```

Returns the next redemption ID that will be assigned on the next `request-redemption` call.

---

### Asset Registration

#### `register-asset`

```clarity
(register-asset
  (name (string-ascii 64))
  (symbol (string-ascii 16))
  (asset-type uint)
  (max-supply uint)
  (btc-value-sats uint)
  (fraction-decimals uint)
  (custodian principal)
  (is-redeemable bool)
  (metadata-uri (string-ascii 256))
)
```

Registers a new tokenized asset on the bridge. The calling principal becomes the issuer. Assigns an auto-incremented `asset-id`, initializes the asset with zero supply, and increments the global TVL by `btc-value-sats`.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | Human-readable asset name |
| `symbol` | `string-ascii 16` | Short ticker symbol |
| `asset-type` | `uint` | `1` (real-world), `2` (digital), or `3` (fund) |
| `max-supply` | `uint` | Maximum number of fractions that can ever be minted |
| `btc-value-sats` | `uint` | Total BTC collateral value of the asset in satoshis |
| `fraction-decimals` | `uint` | Decimal precision for fractional display |
| `custodian` | `principal` | Address responsible for oracle updates and KYC |
| `is-redeemable` | `bool` | Whether holders may submit redemption requests |
| `metadata-uri` | `string-ascii 256` | Off-chain metadata link (IPFS, HTTPS, etc.) |

**Returns** `(ok uint)` with the newly assigned `asset-id`.

---

#### `update-asset-metadata`

```clarity
(update-asset-metadata (asset-id uint) (metadata-uri (string-ascii 256)))
```

Updates the metadata URI for an existing asset. Callable by the contract owner or the original issuer.

---

#### `update-max-supply`

```clarity
(update-max-supply (asset-id uint) (new-max-supply uint))
```

Updates the maximum fraction supply for an asset. The new value must exceed the current total supply. Callable by the contract owner only.

---

### Oracle / Price Updates

#### `update-oracle-price`

```clarity
(update-oracle-price (asset-id uint) (price-per-fraction-sats uint))
```

Sets the per-fraction BTC price in satoshis for an asset. Records the block height of the update. Callable by the asset custodian or contract owner. The bridge must not be paused.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `asset-id` | `uint` | Target asset |
| `price-per-fraction-sats` | `uint` | Price of one fraction in satoshis (must be > 0) |

**Returns** `(ok true)` on success.

---

### Minting

#### `mint-fractions`

```clarity
(mint-fractions (asset-id uint) (recipient principal) (amount uint))
```

Mints `amount` fractions of the specified asset. The mint fee is deducted from `amount` and credited to the treasury; the net amount is credited to `recipient`. The asset's `total-supply` is increased by the full `amount`. Callable by the asset custodian or contract owner.

**Requirements**
- Bridge must not be paused
- Asset must not be frozen
- `amount` must be greater than zero
- `total-supply + amount` must not exceed `max-supply`
- `recipient` must pass KYC if the asset requires it
- `recipient` must not be the contract address

**Returns** `(ok uint)` with the net amount received by `recipient`.

---

### Burning

#### `burn-fractions`

```clarity
(burn-fractions (asset-id uint) (from principal) (amount uint))
```

Burns `amount` fractions from `from`'s balance and reduces the asset's `total-supply`. A holder can burn their own tokens. The custodian or contract owner can burn from any holder.

**Requirements**
- Bridge must not be paused
- Asset must not be frozen
- `amount` must be greater than zero
- `from` must hold at least `amount` fractions

**Returns** `(ok true)` on success.

---

### Transfers

#### `transfer-fractions`

```clarity
(transfer-fractions (asset-id uint) (from principal) (to principal) (amount uint))
```

Transfers `amount` fractions from `from` to `to`. A transfer fee is deducted from `amount` and sent to the treasury. The net amount is credited to `to`.

**Authorization** — the caller must be one of:
- `from` themselves (direct transfer)
- A principal with sufficient allowance granted by `from`
- An authorized asset operator

When using an allowance, the consumed allowance is decremented automatically.

**Requirements**
- Bridge must not be paused
- Asset must not be frozen
- `to` must pass KYC if required
- `to` must not be the contract address

**Returns** `(ok uint)` with the net amount received by `to`.

---

#### `approve-spender`

```clarity
(approve-spender (asset-id uint) (spender principal) (amount uint))
```

Grants `spender` permission to transfer up to `amount` fractions from the caller's balance for the given asset. Setting `amount` to `u0` effectively revokes the allowance.

**Returns** `(ok true)` on success.

---

#### `revoke-spender`

```clarity
(revoke-spender (asset-id uint) (spender principal))
```

Sets the allowance for `spender` to `u0`, removing their ability to spend the caller's fractions.

**Returns** `(ok true)` on success.

---

### Redemptions

#### `request-redemption`

```clarity
(request-redemption
  (asset-id uint)
  (fraction-amount uint)
  (btc-destination (string-ascii 90))
)
```

Submits a request to redeem `fraction-amount` fractions back to BTC. The full `fraction-amount` is debited immediately from the caller's balance. The redeem fee is sent to the treasury; the net fractions are held in the redemption record pending custodian action.

**Requirements**
- Bridge must not be paused
- Asset must be redeemable and not frozen
- No other pending redemption may exist for the caller on this asset
- Caller must pass KYC if required

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `asset-id` | `uint` | Asset to redeem fractions of |
| `fraction-amount` | `uint` | Total fractions to submit (fee deducted from this) |
| `btc-destination` | `string-ascii 90` | Native Bitcoin address to receive the redemption |

**Returns** `(ok uint)` with the assigned `redemption-id`.

---

#### `process-redemption`

```clarity
(process-redemption (redemption-id uint) (btc-tx-id (string-ascii 64)) (approved bool))
```

Processes a pending redemption. Callable by the asset custodian or contract owner.

- If `approved` is `true`: marks the redemption as `COMPLETED`, records the `btc-tx-id`, and burns the net fraction amount from the asset's total supply.
- If `approved` is `false`: marks the redemption as `REJECTED` and refunds the net fraction amount to the requester.

In both cases the pending redemption entry for the requester is cleared.

**Returns** `(ok bool)` reflecting the `approved` value.

---

#### `cancel-redemption`

```clarity
(cancel-redemption (redemption-id uint))
```

Cancels a pending redemption. Callable by the original requester or the contract owner. Refunds the net fraction amount to the requester. Note: the fee already credited to the treasury is not refunded.

**Returns** `(ok true)` on success.

---

### KYC Management

#### `set-asset-kyc-required`

```clarity
(set-asset-kyc-required (asset-id uint) (required bool))
```

Enables or disables the KYC requirement for an asset. When enabled, all mint, transfer, and redemption operations check the whitelist for involved principals. Callable by the contract owner or the asset issuer.

**Returns** `(ok true)` on success.

---

#### `approve-kyc`

```clarity
(approve-kyc (asset-id uint) (user principal))
```

Adds `user` to the KYC whitelist for the given asset. Records the approval block height. Callable by the asset custodian or contract owner.

**Returns** `(ok true)` on success.

---

#### `revoke-kyc`

```clarity
(revoke-kyc (asset-id uint) (user principal))
```

Removes `user` from the KYC whitelist for the given asset. The user will no longer be able to mint, receive transfers, or redeem fractions on that asset. Callable by the asset custodian or contract owner.

**Returns** `(ok true)` on success.

---

### Operator Management

#### `set-asset-operator`

```clarity
(set-asset-operator (asset-id uint) (operator principal) (authorized bool))
```

Grants or revokes global operator status for `operator` on a specific asset. Authorized operators can call `transfer-fractions` on behalf of any holder without a per-user allowance. Callable by the contract owner or the asset custodian.

**Returns** `(ok true)` on success.

---

### Asset Freeze / Unfreeze

#### `freeze-asset`

```clarity
(freeze-asset (asset-id uint))
```

Freezes the asset, immediately halting all minting, burning, and transfers for that asset. Redemption requests are also blocked while frozen. Callable by the contract owner or asset custodian. Fails if the asset is already frozen.

**Returns** `(ok true)` on success.

---

#### `unfreeze-asset`

```clarity
(unfreeze-asset (asset-id uint))
```

Removes the freeze on an asset, restoring normal operations. Callable by the contract owner or asset custodian. Fails if the asset is not currently frozen.

**Returns** `(ok true)` on success.

---

### Admin Functions

#### `pause-bridge`

```clarity
(pause-bridge)
```

Pauses the entire bridge. While paused, all state-changing operations — registration, minting, burning, transfers, and redemptions — are blocked for every asset. Callable by the contract owner only.

**Returns** `(ok true)` on success.

---

#### `resume-bridge`

```clarity
(resume-bridge)
```

Resumes bridge operations after a pause. Callable by the contract owner only.

**Returns** `(ok true)` on success.

---

#### `set-treasury`

```clarity
(set-treasury (new-treasury principal))
```

Updates the treasury address where all collected fees are directed. Callable by the contract owner only. The treasury cannot be set to the contract's own address.

**Returns** `(ok true)` on success.

---

#### `set-fees`

```clarity
(set-fees
  (new-mint-fee-bps uint)
  (new-redeem-fee-bps uint)
  (new-transfer-fee-bps uint)
)
```

Updates the protocol fee rates. All three values must be provided and each must not exceed 500 bps (5%). Callable by the contract owner only. Changes take effect immediately on the next applicable operation.

**Parameters**

| Parameter | Type | Description |
|---|---|---|
| `new-mint-fee-bps` | `uint` | New mint fee in basis points (max 500) |
| `new-redeem-fee-bps` | `uint` | New redeem fee in basis points (max 500) |
| `new-transfer-fee-bps` | `uint` | New transfer fee in basis points (max 500) |

**Returns** `(ok true)` on success.

---

#### `update-tvl`

```clarity
(update-tvl (asset-id uint) (new-btc-value-sats uint))
```

Updates the BTC collateral value of a registered asset and adjusts the global TVL accordingly. Callable by the asset custodian or contract owner. Used when the underlying collateral value changes (e.g., after an off-chain valuation update).

**Returns** `(ok true)` on success.

---

## Error Codes

| Code | Constant | Description |
|---|---|---|
| `u100` | `ERR-NOT-OWNER` | Caller is not the contract owner |
| `u101` | `ERR-NOT-AUTHORIZED` | Caller lacks permission for this action |
| `u102` | `ERR-ASSET-NOT-FOUND` | No asset registered with the given ID |
| `u103` | `ERR-ASSET-ALREADY-EXISTS` | Asset already registered (reserved) |
| `u104` | `ERR-INSUFFICIENT-BALANCE` | Holder balance too low for the requested amount |
| `u105` | `ERR-INVALID-AMOUNT` | Amount is zero, negative, or exceeds supply cap |
| `u106` | `ERR-ASSET-FROZEN` | Asset is currently frozen |
| `u107` | `ERR-ASSET-NOT-FROZEN` | Asset is not frozen (unfreeze called unnecessarily) |
| `u108` | `ERR-BRIDGE-PAUSED` | The bridge is globally paused |
| `u109` | `ERR-INVALID-PRICE` | Price value is zero or otherwise invalid |
| `u110` | `ERR-EXCEEDS-SUPPLY` | Mint would exceed the asset's maximum supply |
| `u111` | `ERR-ALREADY-REDEEMED` | Redemption is not in PENDING status |
| `u112` | `ERR-REDEMPTION-NOT-FOUND` | No redemption record found for the given ID |
| `u113` | `ERR-REDEMPTION-PENDING` | User already has a pending redemption for this asset |
| `u114` | `ERR-ORACLE-STALE` | Oracle price data exceeds maximum age (reserved) |
| `u115` | `ERR-INVALID-METADATA` | Empty or invalid metadata string |
| `u116` | `ERR-TRANSFER-BLOCKED` | Transfer blocked by compliance rules (reserved) |
| `u117` | `ERR-ZERO-ADDRESS` | Principal resolves to the contract address |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for integration tests)
- [Deno](https://deno.land/) (bundled with Clarinet for unit tests)

### Clone and Set Up

```bash
git clone https://github.com/your-org/tokenforge.git
cd tokenforge
```

### Initialize a Clarinet Project (if starting fresh)

```bash
clarinet new tokenforge
cd tokenforge
```

### Add the Contract

Place `tokenforge.clar` in the `contracts/` directory, then register it in `Clarinet.toml`:

```toml
[contracts.tokenforge]
path = "contracts/tokenforge.clar"
clarity_version = 2
epoch = "2.5"
```

### Verify the Contract

```bash
clarinet check
```

This runs the Clarity type checker and reports any syntax or semantic errors.

---

## Deployment

### Local Development (Devnet)

Start a local Stacks devnet:

```bash
clarinet devnet start
```

Deploy the contract to the devnet:

```bash
clarinet deployments apply --devnet
```

### Testnet Deployment

Generate a deployment plan:

```bash
clarinet deployments generate --testnet --manual
```

Review the generated plan in `deployments/`, then apply it:

```bash
clarinet deployments apply --testnet
```

You will need a funded testnet account. Configure your deployer key in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your testnet mnemonic phrase here"
```

### Mainnet Deployment

Generate a mainnet deployment plan:

```bash
clarinet deployments generate --mainnet --manual
```

Review the plan carefully, then apply:

```bash
clarinet deployments apply --mainnet
```

Ensure your mainnet account holds sufficient STX to cover deployment fees. After deployment, call `set-treasury` to configure the protocol treasury address if it differs from the deployer address.

### Post-Deployment Setup

After deployment, perform the following initialization steps via contract calls:

1. Set the treasury address if needed:
   ```clarity
   (contract-call? .tokenforge set-treasury 'SP_TREASURY_ADDRESS)
   ```

2. Optionally adjust protocol fees:
   ```clarity
   (contract-call? .tokenforge set-fees u50 u75 u10)
   ```

3. Register the first asset:
   ```clarity
   (contract-call? .tokenforge register-asset
     "My BTC Asset" "MBTCA" u1 u1000000 u10000000 u8
     'SP_CUSTODIAN_ADDRESS true "ipfs://bafybei...")
   ```

4. Push an initial oracle price (as custodian):
   ```clarity
   (contract-call? .tokenforge update-oracle-price u1 u10000)
   ```

---

## Testing

### Run Unit Tests

```bash
clarinet test
```

Unit tests are located in the `tests/` directory and use the Clarinet SDK with Deno.

### Run a Specific Test File

```bash
clarinet test tests/tokenforge_test.ts
```

### Console REPL

Interact with the contract directly in the Clarinet REPL for exploratory testing:

```bash
clarinet console
```

Example REPL session:

```clarity
;; Register an asset
(contract-call? .tokenforge register-asset
  "Test Property" "TPROP" u1 u100000 u5000000000 u8
  'ST1PQHQKV0RJXZFY1DGX8MNSNYVE3VGZJSRTPGZGM true "https://example.com/asset/1")

;; Check the result
(contract-call? .tokenforge get-asset u1)

;; Update oracle price
(contract-call? .tokenforge update-oracle-price u1 u50000)

;; Check bridge status
(contract-call? .tokenforge get-bridge-status)
```

---

## Security Considerations

**Access Control**
All mutating functions are gated behind role checks. The contract owner key should be a multi-sig or time-locked principal in production. Custodian keys should be treated as high-value credentials given their ability to mint tokens and manage KYC.

**Oracle Staleness**
The `is-price-fresh` function enforces a maximum oracle age of 144 blocks. Integrators that rely on accurate pricing should check freshness before using `get-fraction-value-sats`.

**Fee Deduction from Gross Amount**
Fees are deducted from the gross `amount` parameter, not added on top. Callers should account for the fee when specifying amounts; use the `estimate-*-fee` read-only functions to pre-calculate net receipts.

**Single Pending Redemption Per User Per Asset**
Only one redemption may be pending per user per asset at a time. Callers should wait for processing or cancel before submitting a new request.

**KYC and Compliance**
When KYC is enabled on an asset, the recipient of a transfer must be whitelisted in addition to the sender holding a sufficient balance. Custodians are responsible for ensuring that whitelist entries reflect current off-chain compliance status.

**Integer Arithmetic**
Clarity uses unsigned 128-bit integers with no overflow protection beyond natural bounds. Fee calculations use integer division, which rounds down. Dust amounts below the fee precision are transferred without fee deduction.

**Bridge Pause vs. Asset Freeze**
A bridge pause is global and immediate. An asset freeze is scoped to a single asset. Both are reversible by the contract owner. Neither mechanism burns or modifies existing balances.