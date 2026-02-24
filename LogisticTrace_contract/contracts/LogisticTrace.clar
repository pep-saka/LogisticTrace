;; LogisticTrace
;; Tokenizes consignment data for real-time on-chain logistics tracking,
;; delivering end-to-end shipping transparency as a composable primitive.

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

;; Error codes
(define-constant ERR-NOT-AUTHORIZED        (err u100))
(define-constant ERR-NOT-FOUND             (err u101))
(define-constant ERR-ALREADY-EXISTS        (err u102))
(define-constant ERR-INVALID-STATUS        (err u103))
(define-constant ERR-INVALID-PARAMS        (err u104))
(define-constant ERR-CONSIGNMENT-CLOSED    (err u105))
(define-constant ERR-CARRIER-NOT-APPROVED  (err u106))
(define-constant ERR-CHECKPOINT-LIMIT      (err u107))
(define-constant ERR-ALREADY-DELIVERED     (err u108))
(define-constant ERR-ALREADY-CANCELLED     (err u109))

;; Consignment status codes
(define-constant STATUS-CREATED           u0)
(define-constant STATUS-PICKED-UP         u1)
(define-constant STATUS-IN-TRANSIT        u2)
(define-constant STATUS-OUT-FOR-DELIVERY  u3)
(define-constant STATUS-DELIVERED         u4)
(define-constant STATUS-EXCEPTION         u5)
(define-constant STATUS-CANCELLED         u6)

;; Limits
(define-constant MAX-CHECKPOINTS u50)

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var consignment-nonce uint u0)
(define-data-var carrier-nonce     uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Core consignment record
(define-map consignments
  { consignment-id: uint }
  {
    shipper:            principal,
    recipient:          principal,
    carrier-id:         uint,
    status:             uint,
    origin:             (string-ascii 128),
    destination:        (string-ascii 128),
    description:        (string-ascii 256),
    weight-grams:       uint,
    declared-value:     uint,           ;; in micro-STX
    created-at:         uint,           ;; stacks-block-height at creation
    updated-at:         uint,           ;; stacks-block-height of last update
    estimated-delivery: uint,           ;; stacks-block-height (0 = not set)
    delivered-at:       uint,           ;; stacks-block-height (0 = not yet delivered)
    checkpoint-count:   uint,
    tracking-ref:       (string-ascii 64)
  }
)

;; Approved carrier registry
(define-map carriers
  { carrier-id: uint }
  {
    name:              (string-ascii 64),
    operator:          principal,
    approved:          bool,
    registered-at:     uint,
    consignment-count: uint
  }
)

;; Reverse lookup: operator principal -> carrier-id
(define-map carrier-by-operator
  { operator: principal }
  { carrier-id: uint }
)

;; Immutable checkpoint / event log per consignment
(define-map checkpoints
  { consignment-id: uint, index: uint }
  {
    recorder:  principal,
    status:    uint,
    location:  (string-ascii 128),
    notes:     (string-ascii 256),
    timestamp: uint    ;; stacks-block-height
  }
)

;; Consignments indexed by shipper
(define-map shipper-consignment-index
  { shipper: principal, index: uint }
  { consignment-id: uint }
)

(define-map shipper-consignment-count
  { shipper: principal }
  { count: uint }
)

;; Consignments indexed by recipient
(define-map recipient-consignment-index
  { recipient: principal, index: uint }
  { consignment-id: uint }
)

(define-map recipient-consignment-count
  { recipient: principal }
  { count: uint }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-contract-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

;; Returns true when the consignment is in a terminal (immutable) state
(define-private (is-terminal-status (s uint))
  (or (is-eq s STATUS-DELIVERED) (is-eq s STATUS-CANCELLED))
)

;; Returns true when tx-sender is the approved carrier assigned to the consignment
(define-private (caller-is-assigned-carrier (consignment-id uint))
  (match (map-get? consignments { consignment-id: consignment-id })
    c (match (map-get? carrier-by-operator { operator: tx-sender })
        entry (and
                (is-eq (get carrier-id entry) (get carrier-id c))
                (get approved
                  (unwrap! (map-get? carriers { carrier-id: (get carrier-id entry) }) false)
                )
              )
        false
      )
    false
  )
)

;; Write a checkpoint and advance the consignment state
(define-private (append-checkpoint
  (consignment-id uint)
  (status         uint)
  (location       (string-ascii 128))
  (notes          (string-ascii 256))
)
  (let (
    (c   (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND))
    (idx (get checkpoint-count c))
  )
    (asserts! (< idx MAX-CHECKPOINTS) ERR-CHECKPOINT-LIMIT)
    (map-set checkpoints
      { consignment-id: consignment-id, index: idx }
      {
        recorder:  tx-sender,
        status:    status,
        location:  location,
        notes:     notes,
        timestamp: stacks-block-height
      }
    )
    (map-set consignments
      { consignment-id: consignment-id }
      (merge c {
        status:           status,
        checkpoint-count: (+ idx u1),
        updated-at:       stacks-block-height,
        delivered-at:     (if (is-eq status STATUS-DELIVERED)
                            stacks-block-height
                            (get delivered-at c))
      })
    )
    (ok idx)
  )
)

;; Add an entry to the shipper reverse-index
(define-private (index-for-shipper (shipper principal) (consignment-id uint))
  (let (
    (rec (default-to { count: u0 } (map-get? shipper-consignment-count { shipper: shipper })))
    (idx (get count rec))
  )
    (map-set shipper-consignment-index
      { shipper: shipper, index: idx }
      { consignment-id: consignment-id }
    )
    (map-set shipper-consignment-count { shipper: shipper } { count: (+ idx u1) })
  )
)

;; Add an entry to the recipient reverse-index
(define-private (index-for-recipient (recipient principal) (consignment-id uint))
  (let (
    (rec (default-to { count: u0 } (map-get? recipient-consignment-count { recipient: recipient })))
    (idx (get count rec))
  )
    (map-set recipient-consignment-index
      { recipient: recipient, index: idx }
      { consignment-id: consignment-id }
    )
    (map-set recipient-consignment-count { recipient: recipient } { count: (+ idx u1) })
  )
)

;; ============================================================
;; CARRIER MANAGEMENT  (contract-owner only)
;; ============================================================

;; Register a new shipping carrier
(define-public (register-carrier
  (name     (string-ascii 64))
  (operator principal)
)
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (asserts! (is-none (map-get? carrier-by-operator { operator: operator })) ERR-ALREADY-EXISTS)
    (let ((cid (+ (var-get carrier-nonce) u1)))
      (var-set carrier-nonce cid)
      (map-set carriers
        { carrier-id: cid }
        {
          name:              name,
          operator:          operator,
          approved:          true,
          registered-at:     stacks-block-height,
          consignment-count: u0
        }
      )
      (map-set carrier-by-operator { operator: operator } { carrier-id: cid })
      (ok cid)
    )
  )
)

;; Flip a carrier's approval status
(define-public (set-carrier-approval (carrier-id uint) (approved bool))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (let ((c (unwrap! (map-get? carriers { carrier-id: carrier-id }) ERR-NOT-FOUND)))
      (map-set carriers { carrier-id: carrier-id } (merge c { approved: approved }))
      (ok true)
    )
  )
)

;; Migrate a carrier's operator key (e.g. key rotation)
(define-public (transfer-carrier-operator (carrier-id uint) (new-operator principal))
  (begin
    (asserts! (is-contract-owner) ERR-NOT-AUTHORIZED)
    (let ((c (unwrap! (map-get? carriers { carrier-id: carrier-id }) ERR-NOT-FOUND)))
      (asserts! (is-none (map-get? carrier-by-operator { operator: new-operator })) ERR-ALREADY-EXISTS)
      (map-delete carrier-by-operator { operator: (get operator c) })
      (map-set carrier-by-operator { operator: new-operator } { carrier-id: carrier-id })
      (map-set carriers { carrier-id: carrier-id } (merge c { operator: new-operator }))
      (ok true)
    )
  )
)

;; ============================================================
;; CONSIGNMENT LIFECYCLE
;; ============================================================

;; Create a new consignment token (called by the shipper)
(define-public (create-consignment
  (recipient          principal)
  (carrier-id         uint)
  (origin             (string-ascii 128))
  (destination        (string-ascii 128))
  (description        (string-ascii 256))
  (weight-grams       uint)
  (declared-value     uint)
  (estimated-delivery uint)
  (tracking-ref       (string-ascii 64))
)
  (begin
    (asserts! (> weight-grams u0) ERR-INVALID-PARAMS)
    (let ((carrier (unwrap! (map-get? carriers { carrier-id: carrier-id }) ERR-NOT-FOUND)))
      (asserts! (get approved carrier) ERR-CARRIER-NOT-APPROVED)
      (let ((cid (+ (var-get consignment-nonce) u1)))
        (var-set consignment-nonce cid)
        (map-set consignments
          { consignment-id: cid }
          {
            shipper:            tx-sender,
            recipient:          recipient,
            carrier-id:         carrier-id,
            status:             STATUS-CREATED,
            origin:             origin,
            destination:        destination,
            description:        description,
            weight-grams:       weight-grams,
            declared-value:     declared-value,
            created-at:         stacks-block-height,
            updated-at:         stacks-block-height,
            estimated-delivery: estimated-delivery,
            delivered-at:       u0,
            checkpoint-count:   u0,
            tracking-ref:       tracking-ref
          }
        )
        ;; Increment carrier consignment counter
        (map-set carriers
          { carrier-id: carrier-id }
          (merge carrier { consignment-count: (+ (get consignment-count carrier) u1) })
        )
        ;; Index by shipper and recipient for pagination queries
        (index-for-shipper tx-sender cid)
        (index-for-recipient recipient cid)
        ;; Genesis checkpoint
        (try! (append-checkpoint cid STATUS-CREATED origin "Consignment created and registered on-chain"))
        (ok cid)
      )
    )
  )
)

;; Assigned carrier confirms pickup
(define-public (pickup-consignment
  (consignment-id uint)
  (location       (string-ascii 128))
  (notes          (string-ascii 256))
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts! (caller-is-assigned-carrier consignment-id) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status c) STATUS-CREATED) ERR-INVALID-STATUS)
    (try! (append-checkpoint consignment-id STATUS-PICKED-UP location notes))
    (ok true)
  )
)

;; Record an in-transit scan / waypoint (carrier only)
(define-public (record-transit-update
  (consignment-id uint)
  (location       (string-ascii 128))
  (notes          (string-ascii 256))
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts! (caller-is-assigned-carrier consignment-id) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-terminal-status (get status c))) ERR-CONSIGNMENT-CLOSED)
    (try! (append-checkpoint consignment-id STATUS-IN-TRANSIT location notes))
    (ok true)
  )
)

;; Mark shipment as out for final-mile delivery
(define-public (mark-out-for-delivery
  (consignment-id uint)
  (location       (string-ascii 128))
  (notes          (string-ascii 256))
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts! (caller-is-assigned-carrier consignment-id) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-terminal-status (get status c))) ERR-CONSIGNMENT-CLOSED)
    (try! (append-checkpoint consignment-id STATUS-OUT-FOR-DELIVERY location notes))
    (ok true)
  )
)

;; Confirm successful delivery -- terminal state (carrier only)
(define-public (confirm-delivery
  (consignment-id uint)
  (location       (string-ascii 128))
  (notes          (string-ascii 256))
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts! (caller-is-assigned-carrier consignment-id) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq (get status c) STATUS-DELIVERED)) ERR-ALREADY-DELIVERED)
    (asserts! (not (is-eq (get status c) STATUS-CANCELLED))  ERR-ALREADY-CANCELLED)
    (try! (append-checkpoint consignment-id STATUS-DELIVERED location notes))
    (ok true)
  )
)

;; Log a delivery exception or problem event (carrier only)
(define-public (record-exception
  (consignment-id uint)
  (location       (string-ascii 128))
  (notes          (string-ascii 256))
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts! (caller-is-assigned-carrier consignment-id) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-terminal-status (get status c))) ERR-CONSIGNMENT-CLOSED)
    (try! (append-checkpoint consignment-id STATUS-EXCEPTION location notes))
    (ok true)
  )
)

;; Cancel a consignment -- terminal state (shipper or contract owner, pre-delivery only)
(define-public (cancel-consignment
  (consignment-id uint)
  (notes          (string-ascii 256))
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts!
      (or (is-eq tx-sender (get shipper c)) (is-contract-owner))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (not (is-eq (get status c) STATUS-DELIVERED)) ERR-ALREADY-DELIVERED)
    (asserts! (not (is-eq (get status c) STATUS-CANCELLED))  ERR-ALREADY-CANCELLED)
    (try! (append-checkpoint consignment-id STATUS-CANCELLED (get origin c) notes))
    (ok true)
  )
)

;; Revise the estimated delivery block (shipper or contract owner)
(define-public (update-estimated-delivery
  (consignment-id         uint)
  (new-estimated-delivery uint)
)
  (let ((c (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND)))
    (asserts!
      (or (is-eq tx-sender (get shipper c)) (is-contract-owner))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (not (is-terminal-status (get status c))) ERR-CONSIGNMENT-CLOSED)
    (map-set consignments
      { consignment-id: consignment-id }
      (merge c { estimated-delivery: new-estimated-delivery, updated-at: stacks-block-height })
    )
    (ok true)
  )
)

;; Swap assigned carrier while consignment is still in CREATED status
(define-public (reassign-carrier
  (consignment-id uint)
  (new-carrier-id uint)
)
  (let (
    (c       (unwrap! (map-get? consignments { consignment-id: consignment-id }) ERR-NOT-FOUND))
    (carrier (unwrap! (map-get? carriers { carrier-id: new-carrier-id }) ERR-NOT-FOUND))
  )
    (asserts!
      (or (is-eq tx-sender (get shipper c)) (is-contract-owner))
      ERR-NOT-AUTHORIZED
    )
    (asserts! (is-eq (get status c) STATUS-CREATED) ERR-INVALID-STATUS)
    (asserts! (get approved carrier) ERR-CARRIER-NOT-APPROVED)
    (map-set consignments
      { consignment-id: consignment-id }
      (merge c { carrier-id: new-carrier-id, updated-at: stacks-block-height })
    )
    (ok true)
  )
)

;; ============================================================
;; READ-ONLY QUERIES
;; ============================================================

(define-read-only (get-consignment (consignment-id uint))
  (map-get? consignments { consignment-id: consignment-id })
)

(define-read-only (get-checkpoint (consignment-id uint) (index uint))
  (map-get? checkpoints { consignment-id: consignment-id, index: index })
)

(define-read-only (get-carrier (carrier-id uint))
  (map-get? carriers { carrier-id: carrier-id })
)

(define-read-only (get-carrier-by-operator (operator principal))
  (map-get? carrier-by-operator { operator: operator })
)

(define-read-only (get-consignment-status (consignment-id uint))
  (match (map-get? consignments { consignment-id: consignment-id })
    c (ok (get status c))
    ERR-NOT-FOUND
  )
)

(define-read-only (get-consignment-checkpoint-count (consignment-id uint))
  (match (map-get? consignments { consignment-id: consignment-id })
    c (ok (get checkpoint-count c))
    ERR-NOT-FOUND
  )
)

(define-read-only (get-total-consignments)
  (var-get consignment-nonce)
)

(define-read-only (get-total-carriers)
  (var-get carrier-nonce)
)

(define-read-only (get-shipper-consignment-count (shipper principal))
  (default-to u0 (get count (map-get? shipper-consignment-count { shipper: shipper })))
)

(define-read-only (get-recipient-consignment-count (recipient principal))
  (default-to u0 (get count (map-get? recipient-consignment-count { recipient: recipient })))
)

(define-read-only (get-shipper-consignment-at (shipper principal) (index uint))
  (map-get? shipper-consignment-index { shipper: shipper, index: index })
)

(define-read-only (get-recipient-consignment-at (recipient principal) (index uint))
  (map-get? recipient-consignment-index { recipient: recipient, index: index })
)

;; Fetch the most recent checkpoint for a consignment
(define-read-only (get-latest-checkpoint (consignment-id uint))
  (match (map-get? consignments { consignment-id: consignment-id })
    c (let ((cnt (get checkpoint-count c)))
        (if (> cnt u0)
          (map-get? checkpoints { consignment-id: consignment-id, index: (- cnt u1) })
          none
        )
      )
    none
  )
)

;; True when a non-terminal consignment has passed its estimated delivery block
(define-read-only (is-consignment-overdue (consignment-id uint))
  (match (map-get? consignments { consignment-id: consignment-id })
    c (let (
        (est    (get estimated-delivery c))
        (status (get status c))
      )
        (ok (and
          (> est u0)
          (> stacks-block-height est)
          (not (is-terminal-status status))
        ))
      )
    ERR-NOT-FOUND
  )
)

;; ASCII label for a status code -- useful for off-chain display
(define-read-only (status-label (status uint))
  (if (is-eq status STATUS-CREATED)          "created"
  (if (is-eq status STATUS-PICKED-UP)        "picked-up"
  (if (is-eq status STATUS-IN-TRANSIT)       "in-transit"
  (if (is-eq status STATUS-OUT-FOR-DELIVERY) "out-for-delivery"
  (if (is-eq status STATUS-DELIVERED)        "delivered"
  (if (is-eq status STATUS-EXCEPTION)        "exception"
  (if (is-eq status STATUS-CANCELLED)        "cancelled"
    "unknown"
  )))))))
)
