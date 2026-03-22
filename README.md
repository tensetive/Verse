# Verse

Music composition ownership and royalty engine — splits, streams, and sync licenses governed by on-chain rights metadata.

Verse is a Clarity smart contract deployed on the Stacks blockchain that enables music rights holders to register compositions, encode royalty splits on-chain, issue sync and mechanical licenses, manage streaming royalty agreements, and distribute earnings to collaborators without intermediaries.

---

## Table of Contents

- [Overview](#overview)
- [Features](#features)
- [Architecture](#architecture)
- [Contract Reference](#contract-reference)
  - [Composition Management](#composition-management)
  - [Licensing](#licensing)
  - [Streaming Royalties](#streaming-royalties)
  - [Royalty Distribution and Claiming](#royalty-distribution-and-claiming)
  - [Read-Only Functions](#read-only-functions)
  - [Admin Functions](#admin-functions)
  - [Constant Accessors](#constant-accessors)
- [Error Codes](#error-codes)
- [Constants and Configuration](#constants-and-configuration)
- [Installation](#installation)
- [Testing](#testing)
- [Deployment](#deployment)
- [Security Considerations](#security-considerations)
- [License](#license)

---

## Overview

Verse replaces opaque music publishing intermediaries with transparent, auditable on-chain logic. Rights holders register compositions with ISWC codes, assign percentage splits to collaborators, and accept royalty payments directly into the contract. License fees, streaming prepayments, and lump-sum deposits all flow through the same royalty pool, which is then allocated proportionally to every collaborator. Each collaborator withdraws their own balance independently.

All monetary values are denominated in microSTX (1 STX = 1,000,000 microSTX). Percentage splits are expressed in basis points (10,000 = 100%).

---

## Features

- **On-chain composition registry** — Store title, ISWC, metadata URI, and status for any musical work.
- **Flexible royalty splits** — Assign basis-point splits across up to ten collaborators. Splits are enforced to sum to exactly 10,000 at all times.
- **Five license types** — Sync, mechanical, master use, print/sheet music, and public performance licenses with optional expiry, territory, and sublicensing flags.
- **Streaming royalty agreements** — Payers open per-block-rate streams with upfront prepayment and can top up or close them at any time.
- **Non-custodial claiming** — Each collaborator claims their own balance directly; the contract never pushes funds unsolicited.
- **Platform fee** — A 2.5% platform fee is deducted from every inflow and forwarded to a configurable treasury address.
- **Open royalty deposits** — Any external party (PRO, DSP, aggregator) can deposit a lump-sum into any composition's pool.
- **License verification** — On-chain read-only check returns live validity status (active flag plus expiry).
- **Event logging** — Every state-changing action emits a structured print event for off-chain indexers.

---

## Architecture

```
                        ┌─────────────────────────────────┐
                        │          Verse Contract          │
                        │                                  │
  Register / Manage ───>│  compositions map                │
  Collaborators     ───>│  collaborator-splits map         │
                        │  composition-collaborators map   │
                        │                                  │
  Grant / Revoke    ───>│  licenses map                    │
  Licenses          ───>│  licensee-licenses index         │
                        │                                  │
  Open / Top-up /   ───>│  streams map                     │
  Close Streams          │                                  │
                        │  ┌───────────────────────────┐  │
  deposit-royalty   ───>│  │      royalty-pool (STX)   │  │
  grant-license     ───>│  │  2.5% fee -> treasury     │  │
  open-stream       ───>│  │  97.5% net -> pool        │  │
                        │  └───────────┬───────────────┘  │
                        │             │ allocate-pool      │
                        │  ┌──────────▼───────────────┐  │
                        │  │  claimable-balance per    │  │
                        │  │  collaborator             │  │
                        │  └──────────┬───────────────┘  │
                        │             │ claim-royalties    │
                        └─────────────┼───────────────────┘
                                      │
                              STX to collaborator
```

The royalty pool is a two-step model: funds accumulate in the pool, then `allocate-pool` distributes them proportionally to individual claimable balances, after which each collaborator calls `claim-royalties` independently.

---

## Contract Reference

### Composition Management

---

#### `register-composition`

Registers a new musical composition on-chain with exactly two initial collaborators. The caller must be one of the two collaborators. Splits must sum to 10,000 basis points.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `title` | `string-utf8 128` | Human-readable composition title |
| `iswc` | `string-ascii 32` | International Standard Musical Work Code |
| `metadata-uri` | `string-ascii 256` | IPFS or Arweave URI pointing to extended metadata |
| `collab-1` | `principal` | First collaborator's Stacks address |
| `split-1` | `uint` | Basis points allocated to `collab-1` |
| `role-1` | `string-ascii 64` | Role descriptor for `collab-1` (e.g. "composer") |
| `collab-2` | `principal` | Second collaborator's Stacks address |
| `split-2` | `uint` | Basis points allocated to `collab-2` |
| `role-2` | `string-ascii 64` | Role descriptor for `collab-2` |

**Returns** `(ok uint)` — the new composition ID.

---

#### `add-collaborator`

Adds a new collaborator to an existing composition. Only the primary owner may call this. The new collaborator's split is carved directly from the caller's existing share, ensuring the total always remains 10,000 basis points. Maximum ten collaborators per composition.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition to update |
| `new-collaborator` | `principal` | Stacks address of the new collaborator |
| `new-split-bps` | `uint` | Basis points to assign to the new collaborator |
| `role` | `string-ascii 64` | Role descriptor for the new collaborator |

**Returns** `(ok true)`

---

#### `update-metadata-uri`

Updates the off-chain metadata URI (IPFS or Arweave) for a composition. Only the primary owner may call this.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition |
| `new-uri` | `string-ascii 256` | New metadata URI |

**Returns** `(ok true)`

---

#### `set-composition-status`

Sets the operational status of a composition. Only the primary owner may call this. Valid values are `1` (active), `2` (inactive), and `3` (disputed). Most write operations require status to be active.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition |
| `new-status` | `uint` | Target status value (1, 2, or 3) |

**Returns** `(ok true)`

---

### Licensing

---

#### `grant-license`

Issues a sync, mechanical, master, print, or performance license to a licensee. The primary owner initiates the call; the licensee must have approved the STX transfer. The fee is pulled from the licensee, the platform fee is forwarded to the treasury, and the net amount enters the royalty pool.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition being licensed |
| `licensee` | `principal` | Stacks address receiving the license |
| `license-type` | `uint` | License category: 1=sync, 2=mechanical, 3=master, 4=print, 5=performance |
| `fee-amount` | `uint` | License fee in microSTX |
| `duration-blocks` | `uint` | License duration in Stacks blocks; `0` = perpetual |
| `territory` | `string-ascii 64` | Geographic or jurisdictional scope |
| `usage-notes` | `string-ascii 256` | Descriptive terms or restrictions |
| `sublicensable` | `bool` | Whether the licensee may grant sublicenses |

**Returns** `(ok uint)` — the new license ID.

---

#### `revoke-license`

Deactivates an existing license (e.g. due to terms breach). Only the primary owner of the underlying composition may call this. No refund is issued on revocation.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `license-id` | `uint` | ID of the license to revoke |

**Returns** `(ok true)`

---

#### `verify-license`

Read-only check that returns whether a license is currently valid. A license is valid when its `is-active` flag is `true` and either it has no expiry (`expires-at = 0`) or the expiry block has not yet passed.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `license-id` | `uint` | ID of the license to verify |

**Returns** `(ok { valid: bool, license: <license-record> })`

---

### Streaming Royalties

---

#### `open-stream`

Opens a per-block streaming royalty agreement. The payer specifies a rate in microSTX per Stacks block and prepays a number of blocks upfront. The prepayment flows through the royalty pool immediately. The stream remains active until explicitly closed.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition being streamed |
| `rate-per-block` | `uint` | microSTX charged per Stacks block |
| `prepay-blocks` | `uint` | Number of blocks to prepay at open |

**Returns** `(ok uint)` — the new stream ID.

---

#### `topup-stream`

Adds additional prepaid blocks to an active stream. Only the original payer may call this. The top-up amount flows through the royalty pool in the same way as the initial prepayment.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `stream-id` | `uint` | ID of the stream to top up |
| `additional-blocks` | `uint` | Number of additional blocks to prepay |

**Returns** `(ok true)`

---

#### `close-stream`

Closes an active streaming agreement. Only the payer may call this. Any unallocated prepaid balance already in the royalty pool remains and will be distributed in the next `allocate-pool` call.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `stream-id` | `uint` | ID of the stream to close |

**Returns** `(ok true)`

---

### Royalty Distribution and Claiming

---

#### `deposit-royalty`

Deposits a lump-sum royalty payment into a composition's pool. Any external principal may call this — for example, a performing rights organization, digital service provider, or aggregator settling collected royalties. The platform fee is deducted and the net enters the pool.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition receiving royalties |
| `amount` | `uint` | Gross deposit amount in microSTX |

**Returns** `(ok true)`

---

#### `allocate-pool`

Distributes the accumulated royalty pool across individual collaborator claimable balances in proportion to each collaborator's split. Drains the pool to zero. Must be called before any collaborator can claim. Any collaborator or the primary owner may trigger allocation.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition whose pool to allocate |

**Returns** `(ok uint)` — total amount allocated.

---

#### `claim-royalties`

Allows a collaborator to withdraw their entire claimable balance to their own address. The balance is zeroed before the transfer to prevent reentrancy.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `composition-id` | `uint` | ID of the composition from which to claim |

**Returns** `(ok uint)` — amount transferred in microSTX.

---

### Read-Only Functions

| Function | Parameters | Returns | Description |
|---|---|---|---|
| `get-composition` | `composition-id uint` | `(optional composition)` | Full composition record |
| `get-collaborator-split` | `composition-id uint`, `collaborator principal` | `(optional split-record)` | Split and balance record for one collaborator |
| `get-license` | `license-id uint` | `(optional license)` | Full license record |
| `get-stream` | `stream-id uint` | `(optional stream)` | Full stream record |
| `get-claimable-balance` | `composition-id uint`, `collaborator principal` | `(ok uint)` | Current claimable balance in microSTX |
| `get-royalty-pool` | `composition-id uint` | `(ok uint)` | Unallocated pool balance in microSTX |
| `get-composition-license-count` | `composition-id uint` | `uint` | Number of licenses issued for a composition |
| `get-composition-stream-count` | `composition-id uint` | `uint` | Number of streams opened for a composition |
| `get-licensee-license-count` | `licensee principal` | `uint` | Total licenses held by an address |
| `get-licensee-license-at` | `licensee principal`, `index uint` | `(ok uint)` | License ID at a given index for a licensee |
| `get-collaborator-at` | `composition-id uint`, `index uint` | `(ok principal)` | Collaborator address at a given index |
| `get-next-composition-id` | — | `uint` | Next composition ID to be assigned |
| `get-next-license-id` | — | `uint` | Next license ID to be assigned |
| `get-next-stream-id` | — | `uint` | Next stream ID to be assigned |
| `get-total-royalties-paid` | — | `uint` | Cumulative royalties allocated across all compositions |
| `get-platform-treasury` | — | `principal` | Current platform treasury address |
| `estimate-stream-accrual` | `stream-id uint` | `(ok uint)` | Estimated unsettled accrual for an active stream up to the current block |
| `verify-license` | `license-id uint` | `(ok { valid: bool, license: record })` | Live license validity check |

---

### Admin Functions

---

#### `set-platform-treasury`

Updates the address that receives the 2.5% platform fee on all inflows. Only the deploying principal (`CONTRACT-OWNER`) may call this.

**Parameters**

| Name | Type | Description |
|---|---|---|
| `new-treasury` | `principal` | New treasury Stacks address |

**Returns** `(ok true)`

---

### Constant Accessors

These read-only functions re-export named constants for external callers that need to reference status or license-type values without hard-coding integers.

| Function | Returns |
|---|---|
| `composition-status-active` | `u1` |
| `composition-status-inactive` | `u2` |
| `composition-status-disputed` | `u3` |
| `license-type-sync` | `u1` |
| `license-type-mechanical` | `u2` |
| `license-type-master` | `u3` |
| `license-type-print` | `u4` |
| `license-type-performance` | `u5` |

---

## Error Codes

| Code | Constant | Meaning |
|---|---|---|
| `u100` | `ERR-NOT-AUTHORIZED` | Caller does not have permission for this action |
| `u101` | `ERR-COMPOSITION-NOT-FOUND` | No composition exists with the given ID |
| `u102` | `ERR-ALREADY-EXISTS` | Collaborator or record already registered |
| `u103` | `ERR-INVALID-SPLITS` | Splits do not sum to 10,000 or a split is zero |
| `u104` | `ERR-ZERO-AMOUNT` | Amount or rate must be greater than zero |
| `u105` | `ERR-COLLABORATOR-NOT-FOUND` | No collaborator record found |
| `u106` | `ERR-LICENSE-NOT-FOUND` | No license exists with the given ID |
| `u107` | `ERR-LICENSE-INACTIVE` | License has been revoked or is not active |
| `u108` | `ERR-INSUFFICIENT-FUNDS` | Payer does not hold enough STX |
| `u109` | `ERR-ALREADY-CLAIMED` | Balance has already been claimed |
| `u110` | `ERR-INVALID-PARAMS` | One or more parameters failed validation |
| `u111` | `ERR-NOT-LICENSE-HOLDER` | Caller does not hold this license |
| `u112` | `ERR-LICENSE-EXPIRED` | License duration has elapsed |
| `u113` | `ERR-MAX-COLLABORATORS` | Composition already has ten collaborators |
| `u114` | `ERR-STREAM-NOT-FOUND` | No stream exists with the given ID |
| `u115` | `ERR-STREAM-INACTIVE` | Stream has been closed |
| `u116` | `ERR-NOT-OWNER` | Caller is not the primary owner |
| `u117` | `ERR-INVALID-ROYALTY-RATE` | Royalty rate value is invalid |
| `u118` | `ERR-INACTIVE` | Composition is not in active status |

---

## Constants and Configuration

| Constant | Value | Description |
|---|---|---|
| `BASIS-POINTS` | `10000` | Denominator for all percentage calculations |
| `PLATFORM-FEE-BPS` | `250` | Platform fee in basis points (2.5%) |
| `MAX-COLLABORATORS` | `10` | Maximum collaborators per composition |
| `STATUS-ACTIVE` | `1` | Composition accepting all operations |
| `STATUS-INACTIVE` | `2` | Composition suspended from new activity |
| `STATUS-DISPUTED` | `3` | Composition flagged under rights dispute |
| `LICENSE-SYNC` | `1` | Sync license for film, TV, and media |
| `LICENSE-MECHANICAL` | `2` | Mechanical license for recordings |
| `LICENSE-MASTER` | `3` | Master use license |
| `LICENSE-PRINT` | `4` | Print and sheet music license |
| `LICENSE-PERFORMANCE` | `5` | Public performance license |

---

## Installation

### Prerequisites

- [Clarinet](https://docs.hiro.so/clarinet/getting-started) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (for integration tests)
- A Stacks wallet funded with STX for deployment (mainnet or testnet)

### Clone and Initialize

```bash
git clone https://github.com/your-org/verse.git
cd verse
clarinet check
```

### Project Structure

```
verse/
├── contracts/
│   └── verse.clar          # Main contract
├── tests/
│   └── verse.test.ts       # Clarinet test suite
├── settings/
│   ├── Devnet.toml
│   ├── Testnet.toml
│   └── Mainnet.toml
└── Clarinet.toml
```

### Clarinet.toml

Ensure your `Clarinet.toml` includes the contract entry:

```toml
[contracts.verse]
path = "contracts/verse.clar"
clarity_version = 2
epoch = "2.5"
```

---

## Testing

Run the full test suite against a local simulated blockchain:

```bash
clarinet test
```

Run a single test file:

```bash
clarinet test tests/verse.test.ts
```

Launch the interactive REPL to experiment with contract calls manually:

```bash
clarinet console
```

Example REPL session:

```clarity
;; Register a composition
(contract-call? .verse register-composition
  u"My Song" "T-123.456.789-0" "ipfs://Qm..."
  'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5 u6000 "composer"
  'ST2CY5V39NHDPWSXMW9QDT3HC3GD6Q6XX4CFRK9AG u4000 "lyricist"
)

;; Check the composition
(contract-call? .verse get-composition u1)

;; Deposit royalties
(contract-call? .verse deposit-royalty u1 u1000000)

;; Allocate the pool
(contract-call? .verse allocate-pool u1)

;; Check claimable balance
(contract-call? .verse get-claimable-balance u1
  'ST1SJ3DTE5DN7X54YDH5D64R3BCB6A2AG2ZQ8YPD5)
```

---

## Deployment

### Testnet

1. Configure your deployer key in `settings/Testnet.toml`.
2. Fund the deployer address with testnet STX from the [Stacks faucet](https://explorer.hiro.so/sandbox/faucet?chain=testnet).
3. Deploy:

```bash
clarinet deployments apply --testnet
```

4. Confirm the contract appears on the [Stacks Testnet Explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Configure your deployer key in `settings/Mainnet.toml`. Use a hardware wallet or secure key management solution — never commit private keys.
2. Generate the deployment plan:

```bash
clarinet deployments generate --mainnet
```

3. Review the generated plan in `deployments/` to verify all contract addresses and fees.
4. Apply the deployment:

```bash
clarinet deployments apply --mainnet
```

5. After deployment, call `set-platform-treasury` to configure the address that receives the 2.5% platform fee if it differs from the deployer address:

```bash
# Using Stacks CLI
stx call_contract \
  <your-address>.verse \
  set-platform-treasury \
  -a <treasury-address> \
  --network mainnet
```

6. Verify the deployed contract on the [Stacks Explorer](https://explorer.hiro.so/).

### Post-Deployment Checklist

- Confirm `get-platform-treasury` returns the intended treasury address.
- Confirm `get-next-composition-id` returns `u1` (no compositions pre-registered).
- Run a smoke test by registering a test composition and verifying the record with `get-composition`.
- Set up an indexer or event listener for the `print` events emitted by each function to keep off-chain databases in sync.

---

## Security Considerations

- **Split invariant** — The contract enforces that splits sum to exactly 10,000 basis points at registration. When adding a collaborator, the primary owner's share is reduced by the exact amount assigned to the new collaborator, preserving the invariant.
- **Reentrancy guard** — `claim-royalties` zeroes the claimable balance before issuing the STX transfer, preventing reentrancy attacks.
- **Checks-effects-interactions** — All state mutations precede external calls throughout the contract.
- **Authorization layering** — License issuance and composition management are gated to the primary owner. Royalty claiming is gated to the individual collaborator. Pool allocation is open to any collaborator or the primary owner.
- **No upgrade path** — The contract is immutable once deployed. Carefully audit all parameters before mainnet deployment.
- **Platform fee cap** — The 2.5% platform fee is a compile-time constant (`PLATFORM-FEE-BPS`) and cannot be modified post-deployment.
- **Maximum collaborator ceiling** — Capped at ten collaborators to bound the computational cost of `allocate-pool`, which iterates all slots via `fold`.

---

## License

This project is released under the MIT License. See `LICENSE` for full terms.