# LogisticTrace

Tokenizes consignment data for real-time on-chain logistics tracking, delivering end-to-end shipping transparency as a composable primitive built on the Stacks blockchain.

---

## Features

- On-chain consignment lifecycle management from creation to delivery or cancellation
- Immutable, append-only checkpoint log per consignment (up to 50 events)
- Approved carrier registry with operator key rotation support
- Shipper and recipient reverse indexes for paginated consignment queries
- Overdue detection based on estimated delivery block height
- Composable read-only interface for off-chain integrations and downstream contracts
- Terminal state enforcement preventing mutation of delivered or cancelled consignments

---

## Contract Overview

### Status Codes

| Code | Value | Label |
|------|-------|-------|
| Created | 0 | `created` |
| Picked Up | 1 | `picked-up` |
| In Transit | 2 | `in-transit` |
| Out for Delivery | 3 | `out-for-delivery` |
| Delivered | 4 | `delivered` |
| Exception | 5 | `exception` |
| Cancelled | 6 | `cancelled` |

Delivered and Cancelled are terminal states. No further state transitions or checkpoint appends are permitted once either is reached.

---

## Contract Functions

### Carrier Management

These functions are restricted to the contract owner.

#### `register-carrier`

Registers a new shipping carrier in the approved carrier registry.

| Parameter | Type | Description |
|-----------|------|-------------|
| `name` | `string-ascii 64` | Human-readable carrier name |
| `operator` | `principal` | Stacks address that will operate this carrier |

Returns the new `carrier-id` as `(ok uint)`. Fails if the operator principal is already registered.

---

#### `set-carrier-approval`

Enables or disables a carrier's ability to accept and process consignments.

| Parameter | Type | Description |
|-----------|------|-------------|
| `carrier-id` | `uint` | Target carrier |
| `approved` | `bool` | `true` to approve, `false` to suspend |

Returns `(ok true)`.

---

#### `transfer-carrier-operator`

Rotates the operator key for a carrier, for example after a key compromise or organizational change.

| Parameter | Type | Description |
|-----------|------|-------------|
| `carrier-id` | `uint` | Target carrier |
| `new-operator` | `principal` | Replacement operator principal |

Returns `(ok true)`. Fails if `new-operator` is already registered to another carrier.

---

### Consignment Lifecycle

#### `create-consignment`

Creates a new consignment token and records a genesis checkpoint. Called by the shipper.

| Parameter | Type | Description |
|-----------|------|-------------|
| `recipient` | `principal` | Consignment recipient address |
| `carrier-id` | `uint` | Approved carrier to assign |
| `origin` | `string-ascii 128` | Shipment origin location |
| `destination` | `string-ascii 128` | Shipment destination location |
| `description` | `string-ascii 256` | Package or cargo description |
| `weight-grams` | `uint` | Weight in grams, must be greater than zero |
| `declared-value` | `uint` | Declared value in micro-STX |
| `estimated-delivery` | `uint` | Target delivery block height, or `u0` if unset |
| `tracking-ref` | `string-ascii 64` | External tracking reference number or code |

Returns the new `consignment-id` as `(ok uint)`.

---

#### `pickup-consignment`

Confirms the carrier has physically collected the shipment. Transitions status from `created` to `picked-up`. Callable only by the assigned carrier.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `location` | `string-ascii 128` | Pickup location |
| `notes` | `string-ascii 256` | Additional pickup notes |

Returns `(ok true)`.

---

#### `record-transit-update`

Records an in-transit waypoint or scan event. Status is set to `in-transit`. Callable only by the assigned carrier on non-terminal consignments.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `location` | `string-ascii 128` | Current waypoint location |
| `notes` | `string-ascii 256` | Scan or routing notes |

Returns `(ok true)`.

---

#### `mark-out-for-delivery`

Signals the shipment has entered final-mile delivery. Status is set to `out-for-delivery`. Callable only by the assigned carrier on non-terminal consignments.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `location` | `string-ascii 128` | Local delivery hub or area |
| `notes` | `string-ascii 256` | Delivery notes |

Returns `(ok true)`.

---

#### `confirm-delivery`

Records successful delivery and moves the consignment to the terminal `delivered` state. Callable only by the assigned carrier.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `location` | `string-ascii 128` | Delivery location |
| `notes` | `string-ascii 256` | Proof of delivery notes |

Returns `(ok true)`.

---

#### `record-exception`

Logs a delivery exception or problem event without closing the consignment. Status is set to `exception`. Callable only by the assigned carrier on non-terminal consignments.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `location` | `string-ascii 128` | Location where exception occurred |
| `notes` | `string-ascii 256` | Description of the exception |

Returns `(ok true)`.

---

#### `cancel-consignment`

Cancels a consignment and moves it to the terminal `cancelled` state. Callable by the shipper or contract owner on consignments that have not yet been delivered.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `notes` | `string-ascii 256` | Cancellation reason |

Returns `(ok true)`.

---

#### `update-estimated-delivery`

Revises the estimated delivery block height for an active consignment. Callable by the shipper or contract owner.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `new-estimated-delivery` | `uint` | Updated target block height |

Returns `(ok true)`.

---

#### `reassign-carrier`

Reassigns a consignment to a different approved carrier. Only permitted while the consignment is in `created` status. Callable by the shipper or contract owner.

| Parameter | Type | Description |
|-----------|------|-------------|
| `consignment-id` | `uint` | Target consignment |
| `new-carrier-id` | `uint` | Replacement carrier ID |

Returns `(ok true)`.

---

### Read-Only Queries

| Function | Parameters | Returns |
|----------|------------|---------|
| `get-consignment` | `consignment-id: uint` | Full consignment record or `none` |
| `get-checkpoint` | `consignment-id: uint`, `index: uint` | Checkpoint record at the given index or `none` |
| `get-latest-checkpoint` | `consignment-id: uint` | Most recent checkpoint or `none` |
| `get-carrier` | `carrier-id: uint` | Carrier record or `none` |
| `get-carrier-by-operator` | `operator: principal` | Carrier ID lookup or `none` |
| `get-consignment-status` | `consignment-id: uint` | `(ok uint)` status code or `ERR-NOT-FOUND` |
| `get-consignment-checkpoint-count` | `consignment-id: uint` | `(ok uint)` count or `ERR-NOT-FOUND` |
| `get-total-consignments` | — | `uint` total consignments created |
| `get-total-carriers` | — | `uint` total carriers registered |
| `get-shipper-consignment-count` | `shipper: principal` | `uint` number of consignments for shipper |
| `get-recipient-consignment-count` | `recipient: principal` | `uint` number of consignments for recipient |
| `get-shipper-consignment-at` | `shipper: principal`, `index: uint` | Consignment ID at index or `none` |
| `get-recipient-consignment-at` | `recipient: principal`, `index: uint` | Consignment ID at index or `none` |
| `is-consignment-overdue` | `consignment-id: uint` | `(ok bool)` true if past estimated delivery block and not terminal |
| `status-label` | `status: uint` | ASCII string label for a status code |

---

## Error Codes

| Constant | Code | Description |
|----------|------|-------------|
| `ERR-NOT-AUTHORIZED` | u100 | Caller does not have permission |
| `ERR-NOT-FOUND` | u101 | Record does not exist |
| `ERR-ALREADY-EXISTS` | u102 | Duplicate registration attempt |
| `ERR-INVALID-STATUS` | u103 | Operation not valid for current status |
| `ERR-INVALID-PARAMS` | u104 | One or more parameters failed validation |
| `ERR-CONSIGNMENT-CLOSED` | u105 | Consignment is in a terminal state |
| `ERR-CARRIER-NOT-APPROVED` | u106 | Carrier exists but is not approved |
| `ERR-CHECKPOINT-LIMIT` | u107 | Consignment has reached the 50-checkpoint limit |
| `ERR-ALREADY-DELIVERED` | u108 | Consignment has already been delivered |
| `ERR-ALREADY-CANCELLED` | u109 | Consignment has already been cancelled |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.x or later
- [Node.js](https://nodejs.org) v18 or later (optional, for off-chain scripts)

### Setup

Clone the repository and install Clarinet if not already present.

```bash
git clone https://github.com/your-org/logistic-trace.git
cd logistic-trace
```

Install Clarinet via the official installer:

```bash
curl -L https://install.clarinet.sh | sh
```

Verify the installation:

```bash
clarinet --version
```

### Project Initialization

If starting from scratch, initialize a new Clarinet project and add the contract:

```bash
clarinet new logistic-trace
cd logistic-trace
```

Place `logistic-trace.clar` in the `contracts/` directory and register it in `Clarinet.toml`:

```toml
[contracts.logistic-trace]
path = "contracts/logistic-trace.clar"
clarity_version = 2
epoch = "2.5"
```

### Run Tests

```bash
clarinet test
```

### Open the REPL

```bash
clarinet console
```

---

## Deployment

### Testnet

Configure your deployer account in `settings/Testnet.toml` with a funded Stacks testnet address. Then deploy using the Clarinet CLI:

```bash
clarinet deployments generate --testnet
clarinet deployments apply --testnet
```

Alternatively, deploy directly with the Stacks CLI:

```bash
stx deploy_contract logistic-trace.clar logistic-trace 2000 0 \
  --testnet \
  --privateKey <YOUR_PRIVATE_KEY>
```

### Mainnet

Generate and review the deployment plan before applying:

```bash
clarinet deployments generate --mainnet
```

Inspect the generated plan in `deployments/`, then apply:

```bash
clarinet deployments apply --mainnet
```

Ensure the deploying address holds sufficient STX to cover transaction fees and any contract storage costs before executing a mainnet deployment.

---

## Usage Example

The following sequence demonstrates a typical consignment flow using the Clarinet console or a Stacks.js integration.

**1. Register a carrier (contract owner)**

```clarity
(contract-call? .logistic-trace register-carrier "FastFreight LLC" 'SP2J6ZY48GV1EZ5V2V5RB9MP66SW86PYKKNRV9EJ7)
```

**2. Create a consignment (shipper)**

```clarity
(contract-call? .logistic-trace create-consignment
  'SP3FGQ8Z7JY9BWYZ5WM53E0M9NK7WHJF0691NZ159  ;; recipient
  u1                                             ;; carrier-id
  "Chicago, IL"                                  ;; origin
  "Austin, TX"                                   ;; destination
  "Industrial equipment parts"                   ;; description
  u4500                                          ;; weight-grams
  u5000000                                       ;; declared-value in micro-STX
  u150000                                        ;; estimated-delivery block
  "FFR-20260224-001"                             ;; tracking-ref
)
```

**3. Carrier picks up the consignment**

```clarity
(contract-call? .logistic-trace pickup-consignment u1 "Chicago Sorting Facility" "Package collected and verified")
```

**4. Record transit updates**

```clarity
(contract-call? .logistic-trace record-transit-update u1 "St. Louis Hub" "Arrived at relay hub, departing overnight")
```

**5. Mark out for delivery**

```clarity
(contract-call? .logistic-trace mark-out-for-delivery u1 "Austin Distribution Center" "Loaded on last-mile vehicle")
```

**6. Confirm delivery**

```clarity
(contract-call? .logistic-trace confirm-delivery u1 "123 Main St, Austin, TX" "Delivered and signed for by recipient")
```

**7. Query the full consignment record**

```clarity
(contract-call? .logistic-trace get-consignment u1)
```

---

## Architecture Notes

- All block-height values (`created-at`, `updated-at`, `estimated-delivery`, `delivered-at`, checkpoint `timestamp`) reference Stacks block heights, not wall-clock time.
- Checkpoints are stored in a separate map keyed by `(consignment-id, index)` and are strictly append-only. Existing checkpoint entries are never overwritten.
- The contract stores no STX or tokens itself. `declared-value` is a metadata field only.
- Shipper and recipient indexes use sequential counters to enable paginated off-chain enumeration without on-chain iteration.
- The contract is designed to be called from other Clarity contracts as a composable primitive.

---

## License

MIT