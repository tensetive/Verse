;; title: Verse
;; version: 1.0.0
;; summary: Music composition ownership and royalty engine
;; description: Splits, streams, and sync licenses governed by on-chain rights metadata

;; ============================================================
;; CONSTANTS
;; ============================================================

(define-constant CONTRACT-OWNER tx-sender)

(define-constant BASIS-POINTS u10000) ;; 100.00% = 10000 basis points

;; Error codes
(define-constant ERR-NOT-AUTHORIZED           (err u100))
(define-constant ERR-COMPOSITION-NOT-FOUND    (err u101))
(define-constant ERR-ALREADY-EXISTS           (err u102))
(define-constant ERR-INVALID-SPLITS           (err u103))
(define-constant ERR-ZERO-AMOUNT              (err u104))
(define-constant ERR-COLLABORATOR-NOT-FOUND   (err u105))
(define-constant ERR-LICENSE-NOT-FOUND        (err u106))
(define-constant ERR-LICENSE-INACTIVE         (err u107))
(define-constant ERR-INSUFFICIENT-FUNDS       (err u108))
(define-constant ERR-ALREADY-CLAIMED          (err u109))
(define-constant ERR-INVALID-PARAMS           (err u110))
(define-constant ERR-NOT-LICENSE-HOLDER       (err u111))
(define-constant ERR-LICENSE-EXPIRED          (err u112))
(define-constant ERR-MAX-COLLABORATORS        (err u113))
(define-constant ERR-STREAM-NOT-FOUND         (err u114))
(define-constant ERR-STREAM-INACTIVE          (err u115))
(define-constant ERR-NOT-OWNER                (err u116))
(define-constant ERR-INVALID-ROYALTY-RATE     (err u117))
(define-constant ERR-INACTIVE                 (err u118))

;; Composition status values
(define-constant STATUS-ACTIVE   u1)
(define-constant STATUS-INACTIVE u2)
(define-constant STATUS-DISPUTED u3)

;; License type values
(define-constant LICENSE-SYNC        u1) ;; sync license for film/tv/media
(define-constant LICENSE-MECHANICAL  u2) ;; mechanical license for recordings
(define-constant LICENSE-MASTER      u3) ;; master use license
(define-constant LICENSE-PRINT       u4) ;; print/sheet music license
(define-constant LICENSE-PERFORMANCE u5) ;; public performance license

;; Max collaborators per composition
(define-constant MAX-COLLABORATORS u10)

;; Platform fee: 2.5% = 250 basis points
(define-constant PLATFORM-FEE-BPS u250)

;; ============================================================
;; DATA VARS
;; ============================================================

(define-data-var next-composition-id uint u1)
(define-data-var next-license-id      uint u1)
(define-data-var next-stream-id       uint u1)
(define-data-var platform-treasury    principal CONTRACT-OWNER)
(define-data-var total-royalties-paid uint u0)

;; ============================================================
;; DATA MAPS
;; ============================================================

;; Core composition record
(define-map compositions
  { composition-id: uint }
  {
    title:             (string-utf8 128),
    iswc:              (string-ascii 32),   ;; International Standard Musical Work Code
    primary-owner:     principal,
    status:            uint,
    created-at:        uint,                ;; stacks-block-height at creation
    metadata-uri:      (string-ascii 256),  ;; IPFS or Arweave URI for full metadata
    royalty-pool:      uint,                ;; accumulated STX pending distribution
    total-distributed: uint,
    num-collaborators: uint
  }
)

;; Rights split per collaborator on a composition.
;; split-bps: basis points of royalties this collaborator receives (sum must = 10000)
(define-map collaborator-splits
  { composition-id: uint, collaborator: principal }
  {
    split-bps:         uint,
    role:              (string-ascii 64),  ;; e.g. "composer", "lyricist", "producer"
    added-at:          uint,
    claimable-balance: uint,
    total-claimed:     uint
  }
)

;; Ordered list of collaborators for a composition (index -> principal)
(define-map composition-collaborators
  { composition-id: uint, index: uint }
  { collaborator: principal }
)

;; Sync / mechanical / master licenses
(define-map licenses
  { license-id: uint }
  {
    composition-id: uint,
    licensee:       principal,
    license-type:   uint,
    fee-paid:       uint,        ;; STX paid for this license in microSTX
    granted-at:     uint,
    expires-at:     uint,        ;; 0 = perpetual
    territory:      (string-ascii 64),
    usage-notes:    (string-ascii 256),
    is-active:      bool,
    sublicensable:  bool
  }
)

;; Streaming royalty subscriptions - a licensee pays a recurring per-block rate
(define-map streams
  { stream-id: uint }
  {
    composition-id:  uint,
    payer:           principal,
    rate-per-block:  uint,        ;; microSTX per Stacks block
    last-settled-at: uint,        ;; last block royalties were settled
    started-at:      uint,
    ended-at:        uint,        ;; 0 = still active
    total-paid:      uint,
    is-active:       bool
  }
)

;; Index: composition -> license count
(define-map composition-license-count
  { composition-id: uint }
  { count: uint }
)

;; Index: composition -> stream count
(define-map composition-stream-count
  { composition-id: uint }
  { count: uint }
)

;; Index: licensee -> license count
(define-map licensee-license-count
  { licensee: principal }
  { count: uint }
)

;; Index: licensee -> ordered license IDs
(define-map licensee-licenses
  { licensee: principal, index: uint }
  { license-id: uint }
)

;; ============================================================
;; PRIVATE HELPERS
;; ============================================================

(define-private (is-primary-owner (composition-id uint) (caller principal))
  (match (map-get? compositions { composition-id: composition-id })
    comp (is-eq (get primary-owner comp) caller)
    false
  )
)

(define-private (is-collaborator (composition-id uint) (caller principal))
  (is-some (map-get? collaborator-splits { composition-id: composition-id, collaborator: caller }))
)

(define-private (calc-platform-fee (amount uint))
  (/ (* amount PLATFORM-FEE-BPS) BASIS-POINTS)
)

(define-private (calc-collaborator-share (amount uint) (split-bps uint))
  (/ (* amount split-bps) BASIS-POINTS)
)

;; Deduct platform fee, transfer it to treasury, and accumulate net in royalty pool.
;; Called with as-contract so the contract itself is tx-sender for the STX transfer.
(define-private (distribute-to-pool (composition-id uint) (gross-amount uint))
  (let (
    (fee        (calc-platform-fee gross-amount))
    (net-amount (- gross-amount fee))
    (comp       (unwrap! (map-get? compositions { composition-id: composition-id })
                         ERR-COMPOSITION-NOT-FOUND))
    (treasury   (var-get platform-treasury))
  )
    (try! (stx-transfer? fee tx-sender treasury))
    (map-set compositions { composition-id: composition-id }
      (merge comp {
        royalty-pool: (+ (get royalty-pool comp) net-amount)
      })
    )
    (ok net-amount)
  )
)

;; Credit a specific collaborator's claimable balance
(define-private (credit-collaborator
    (composition-id uint)
    (collaborator   principal)
    (amount         uint))
  (match (map-get? collaborator-splits { composition-id: composition-id, collaborator: collaborator })
    split-data
      (begin
        (map-set collaborator-splits
          { composition-id: composition-id, collaborator: collaborator }
          (merge split-data { claimable-balance: (+ (get claimable-balance split-data) amount) })
        )
        (ok true)
      )
    ERR-COLLABORATOR-NOT-FOUND
  )
)

;; fold-step: credit one collaborator index and accumulate the credited total.
;; Skips indices that are >= total (i.e. beyond the actual collaborator count).
(define-private (allocate-one
    (index uint)
    (state { composition-id: uint, pool: uint, total: uint, credited: uint })
  )
  (if (>= index (get total state))
    state
    (let (
      (composition-id (get composition-id state))
      (pool           (get pool state))
    )
      (match (map-get? composition-collaborators { composition-id: composition-id, index: index })
        collab-entry
          (let ((collab (get collaborator collab-entry)))
            (match (map-get? collaborator-splits
                      { composition-id: composition-id, collaborator: collab })
              s
                (let ((share (calc-collaborator-share pool (get split-bps s))))
                  (map-set collaborator-splits
                    { composition-id: composition-id, collaborator: collab }
                    (merge s { claimable-balance: (+ (get claimable-balance s) share) })
                  )
                  (merge state { credited: (+ (get credited state) share) })
                )
              state
            )
          )
        state
      )
    )
  )
)

;; Walk all collaborator slots (up to MAX-COLLABORATORS = 10) via fold and credit
;; each proportional share from pool.  Returns the total amount credited.
(define-private (allocate-to-collaborators
    (composition-id uint)
    (pool           uint)
    (total          uint)
  )
  (get credited
    (fold allocate-one
      (list u0 u1 u2 u3 u4 u5 u6 u7 u8 u9)
      { composition-id: composition-id, pool: pool, total: total, credited: u0 }
    )
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - COMPOSITION MANAGEMENT
;; ============================================================

;; Register a new music composition on-chain with two initial collaborators.
;; split-1 + split-2 must equal exactly 10000 basis points (100%).
(define-public (register-composition
    (title        (string-utf8 128))
    (iswc         (string-ascii 32))
    (metadata-uri (string-ascii 256))
    (collab-1     principal) (split-1 uint) (role-1 (string-ascii 64))
    (collab-2     principal) (split-2 uint) (role-2 (string-ascii 64))
  )
  (let (
    (composition-id (var-get next-composition-id))
    (caller         tx-sender)
  )
    ;; Caller must be one of the two initial collaborators
    (asserts! (or (is-eq caller collab-1) (is-eq caller collab-2)) ERR-NOT-AUTHORIZED)
    ;; Splits must sum to exactly BASIS-POINTS
    (asserts! (is-eq (+ split-1 split-2) BASIS-POINTS) ERR-INVALID-SPLITS)
    (asserts! (> split-1 u0) ERR-INVALID-SPLITS)
    (asserts! (> split-2 u0) ERR-INVALID-SPLITS)
    (asserts! (> (len title) u0) ERR-INVALID-PARAMS)

    ;; Create composition record
    (map-set compositions { composition-id: composition-id }
      {
        title:             title,
        iswc:              iswc,
        primary-owner:     caller,
        status:            STATUS-ACTIVE,
        created-at:        stacks-block-height,
        metadata-uri:      metadata-uri,
        royalty-pool:      u0,
        total-distributed: u0,
        num-collaborators: u2
      }
    )

    ;; Register collaborator splits
    (map-set collaborator-splits
      { composition-id: composition-id, collaborator: collab-1 }
      { split-bps: split-1, role: role-1, added-at: stacks-block-height,
        claimable-balance: u0, total-claimed: u0 }
    )
    (map-set collaborator-splits
      { composition-id: composition-id, collaborator: collab-2 }
      { split-bps: split-2, role: role-2, added-at: stacks-block-height,
        claimable-balance: u0, total-claimed: u0 }
    )

    ;; Index collaborators by position
    (map-set composition-collaborators { composition-id: composition-id, index: u0 }
      { collaborator: collab-1 }
    )
    (map-set composition-collaborators { composition-id: composition-id, index: u1 }
      { collaborator: collab-2 }
    )

    ;; Init counters
    (map-set composition-license-count { composition-id: composition-id } { count: u0 })
    (map-set composition-stream-count  { composition-id: composition-id } { count: u0 })

    ;; Advance global composition ID
    (var-set next-composition-id (+ composition-id u1))

    (print {
      event:          "composition-registered",
      composition-id: composition-id,
      title:          title,
      primary-owner:  caller,
      block:          stacks-block-height
    })

    (ok composition-id)
  )
)

;; Add a collaborator to an existing composition (primary owner only).
;; The new collaborator's split is carved from the caller's existing share.
(define-public (add-collaborator
    (composition-id uint)
    (new-collaborator principal)
    (new-split-bps    uint)
    (role             (string-ascii 64))
  )
  (let (
    (caller      tx-sender)
    (comp        (unwrap! (map-get? compositions { composition-id: composition-id })
                          ERR-COMPOSITION-NOT-FOUND))
    (caller-split (unwrap! (map-get? collaborator-splits
                              { composition-id: composition-id, collaborator: caller })
                           ERR-COLLABORATOR-NOT-FOUND))
    (current-num (get num-collaborators comp))
  )
    (asserts! (is-eq (get primary-owner comp) caller) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status comp) STATUS-ACTIVE) ERR-INACTIVE)
    (asserts! (< current-num MAX-COLLABORATORS) ERR-MAX-COLLABORATORS)
    (asserts! (is-none (map-get? collaborator-splits
                         { composition-id: composition-id, collaborator: new-collaborator }))
              ERR-ALREADY-EXISTS)
    (asserts! (> new-split-bps u0) ERR-INVALID-SPLITS)
    (asserts! (>= (get split-bps caller-split) new-split-bps) ERR-INVALID-SPLITS)

    ;; Reduce caller's split by the amount given to new collaborator
    (map-set collaborator-splits
      { composition-id: composition-id, collaborator: caller }
      (merge caller-split {
        split-bps: (- (get split-bps caller-split) new-split-bps)
      })
    )

    ;; Register the new collaborator
    (map-set collaborator-splits
      { composition-id: composition-id, collaborator: new-collaborator }
      { split-bps: new-split-bps, role: role, added-at: stacks-block-height,
        claimable-balance: u0, total-claimed: u0 }
    )

    ;; Append to index
    (map-set composition-collaborators
      { composition-id: composition-id, index: current-num }
      { collaborator: new-collaborator }
    )

    (map-set compositions { composition-id: composition-id }
      (merge comp { num-collaborators: (+ current-num u1) })
    )

    (print {
      event:            "collaborator-added",
      composition-id:   composition-id,
      new-collaborator: new-collaborator,
      split-bps:        new-split-bps,
      role:             role
    })

    (ok true)
  )
)

;; Update composition metadata URI (primary owner only)
(define-public (update-metadata-uri
    (composition-id uint)
    (new-uri        (string-ascii 256))
  )
  (let (
    (comp (unwrap! (map-get? compositions { composition-id: composition-id })
                   ERR-COMPOSITION-NOT-FOUND))
  )
    (asserts! (is-eq (get primary-owner comp) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (> (len new-uri) u0) ERR-INVALID-PARAMS)
    (map-set compositions { composition-id: composition-id }
      (merge comp { metadata-uri: new-uri })
    )
    (print { event: "metadata-updated", composition-id: composition-id, uri: new-uri })
    (ok true)
  )
)

;; Set composition status (primary owner only)
(define-public (set-composition-status (composition-id uint) (new-status uint))
  (let (
    (comp (unwrap! (map-get? compositions { composition-id: composition-id })
                   ERR-COMPOSITION-NOT-FOUND))
  )
    (asserts! (is-eq (get primary-owner comp) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (or (is-eq new-status STATUS-ACTIVE)
                  (or (is-eq new-status STATUS-INACTIVE)
                      (is-eq new-status STATUS-DISPUTED)))
              ERR-INVALID-PARAMS)
    (map-set compositions { composition-id: composition-id }
      (merge comp { status: new-status })
    )
    (print { event: "status-updated", composition-id: composition-id, status: new-status })
    (ok true)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - LICENSING
;; ============================================================

;; Grant a sync/mechanical/master/print/performance license for a composition.
;; Licensee pays the fee upfront; it flows through the royalty pool to collaborators.
(define-public (grant-license
    (composition-id  uint)
    (licensee        principal)
    (license-type    uint)
    (fee-amount      uint)     ;; microSTX
    (duration-blocks uint)     ;; 0 = perpetual
    (territory       (string-ascii 64))
    (usage-notes     (string-ascii 256))
    (sublicensable   bool)
  )
  (let (
    (caller         tx-sender)
    (comp           (unwrap! (map-get? compositions { composition-id: composition-id })
                             ERR-COMPOSITION-NOT-FOUND))
    (license-id     (var-get next-license-id))
    (expires        (if (is-eq duration-blocks u0)
                        u0
                        (+ stacks-block-height duration-blocks)))
    (lic-count      (default-to { count: u0 }
                      (map-get? composition-license-count { composition-id: composition-id })))
    (licensee-count (default-to { count: u0 }
                      (map-get? licensee-license-count { licensee: licensee })))
  )
    ;; Only primary owner authorises licenses
    (asserts! (is-eq (get primary-owner comp) caller) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status comp) STATUS-ACTIVE) ERR-INACTIVE)
    (asserts! (> fee-amount u0) ERR-ZERO-AMOUNT)
    (asserts! (and (>= license-type u1) (<= license-type u5)) ERR-INVALID-PARAMS)

    ;; Licensee pays the license fee into the contract
    (try! (stx-transfer? fee-amount licensee (as-contract tx-sender)))

    ;; Platform fee deducted; remainder enters royalty pool
    (try! (as-contract (distribute-to-pool composition-id fee-amount)))

    ;; Record license
    (map-set licenses { license-id: license-id }
      {
        composition-id: composition-id,
        licensee:       licensee,
        license-type:   license-type,
        fee-paid:       fee-amount,
        granted-at:     stacks-block-height,
        expires-at:     expires,
        territory:      territory,
        usage-notes:    usage-notes,
        is-active:      true,
        sublicensable:  sublicensable
      }
    )

    ;; Update indexes
    (map-set composition-license-count { composition-id: composition-id }
      { count: (+ (get count lic-count) u1) }
    )
    (map-set licensee-licenses
      { licensee: licensee, index: (get count licensee-count) }
      { license-id: license-id }
    )
    (map-set licensee-license-count { licensee: licensee }
      { count: (+ (get count licensee-count) u1) }
    )

    (var-set next-license-id (+ license-id u1))

    (print {
      event:          "license-granted",
      license-id:     license-id,
      composition-id: composition-id,
      licensee:       licensee,
      license-type:   license-type,
      fee:            fee-amount,
      expires-at:     expires
    })

    (ok license-id)
  )
)

;; Revoke a license (primary owner only; e.g. terms breach)
(define-public (revoke-license (license-id uint))
  (let (
    (lic  (unwrap! (map-get? licenses { license-id: license-id }) ERR-LICENSE-NOT-FOUND))
    (comp (unwrap! (map-get? compositions { composition-id: (get composition-id lic) })
                   ERR-COMPOSITION-NOT-FOUND))
  )
    (asserts! (is-eq (get primary-owner comp) tx-sender) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active lic) ERR-LICENSE-INACTIVE)
    (map-set licenses { license-id: license-id }
      (merge lic { is-active: false })
    )
    (print { event: "license-revoked", license-id: license-id })
    (ok true)
  )
)

;; Verify whether a license is currently valid
(define-read-only (verify-license (license-id uint))
  (match (map-get? licenses { license-id: license-id })
    lic
      (let (
        (active      (get is-active lic))
        (expires     (get expires-at lic))
        (not-expired (or (is-eq expires u0)
                         (>= expires stacks-block-height)))
      )
        (ok { valid: (and active not-expired), license: lic })
      )
    ERR-LICENSE-NOT-FOUND
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - STREAMING ROYALTIES
;; ============================================================

;; Open a streaming royalty agreement.
;; The payer commits to a per-block rate and prepays a number of blocks upfront.
(define-public (open-stream
    (composition-id uint)
    (rate-per-block uint)   ;; microSTX per Stacks block
    (prepay-blocks  uint)   ;; blocks of royalties to prepay now
  )
  (let (
    (caller       tx-sender)
    (comp         (unwrap! (map-get? compositions { composition-id: composition-id })
                           ERR-COMPOSITION-NOT-FOUND))
    (stream-id    (var-get next-stream-id))
    (prepay       (* rate-per-block prepay-blocks))
    (stream-count (default-to { count: u0 }
                   (map-get? composition-stream-count { composition-id: composition-id })))
  )
    (asserts! (is-eq (get status comp) STATUS-ACTIVE) ERR-INACTIVE)
    (asserts! (> rate-per-block u0) ERR-ZERO-AMOUNT)
    (asserts! (> prepay-blocks u0) ERR-ZERO-AMOUNT)

    ;; Collect prepayment
    (try! (stx-transfer? prepay caller (as-contract tx-sender)))
    ;; Distribute through royalty pool
    (try! (as-contract (distribute-to-pool composition-id prepay)))

    (map-set streams { stream-id: stream-id }
      {
        composition-id:  composition-id,
        payer:           caller,
        rate-per-block:  rate-per-block,
        last-settled-at: stacks-block-height,
        started-at:      stacks-block-height,
        ended-at:        u0,
        total-paid:      prepay,
        is-active:       true
      }
    )
    (map-set composition-stream-count { composition-id: composition-id }
      { count: (+ (get count stream-count) u1) }
    )

    (var-set next-stream-id (+ stream-id u1))

    (print {
      event:          "stream-opened",
      stream-id:      stream-id,
      composition-id: composition-id,
      payer:          caller,
      rate-per-block: rate-per-block,
      prepay:         prepay
    })

    (ok stream-id)
  )
)

;; Top up an existing stream with additional prepaid blocks
(define-public (topup-stream (stream-id uint) (additional-blocks uint))
  (let (
    (caller  tx-sender)
    (stream  (unwrap! (map-get? streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
    (amount  (* (get rate-per-block stream) additional-blocks))
  )
    (asserts! (is-eq (get payer stream) caller) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active stream) ERR-STREAM-INACTIVE)
    (asserts! (> additional-blocks u0) ERR-ZERO-AMOUNT)

    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    (try! (as-contract (distribute-to-pool (get composition-id stream) amount)))

    (map-set streams { stream-id: stream-id }
      (merge stream { total-paid: (+ (get total-paid stream) amount) })
    )

    (print { event: "stream-topup", stream-id: stream-id, amount: amount })
    (ok true)
  )
)

;; Close a streaming agreement (payer only)
(define-public (close-stream (stream-id uint))
  (let (
    (caller tx-sender)
    (stream (unwrap! (map-get? streams { stream-id: stream-id }) ERR-STREAM-NOT-FOUND))
  )
    (asserts! (is-eq (get payer stream) caller) ERR-NOT-AUTHORIZED)
    (asserts! (get is-active stream) ERR-STREAM-INACTIVE)

    (map-set streams { stream-id: stream-id }
      (merge stream { is-active: false, ended-at: stacks-block-height })
    )

    (print { event: "stream-closed", stream-id: stream-id, block: stacks-block-height })
    (ok true)
  )
)

;; ============================================================
;; PUBLIC FUNCTIONS - ROYALTY DISTRIBUTION AND CLAIMING
;; ============================================================

;; Deposit a lump-sum royalty payment into a composition's pool.
;; Anyone (e.g. a PRO, DSP, aggregator) can call this.
(define-public (deposit-royalty (composition-id uint) (amount uint))
  (let (
    (caller tx-sender)
    (comp   (unwrap! (map-get? compositions { composition-id: composition-id })
                     ERR-COMPOSITION-NOT-FOUND))
  )
    (asserts! (is-eq (get status comp) STATUS-ACTIVE) ERR-INACTIVE)
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)

    (try! (stx-transfer? amount caller (as-contract tx-sender)))
    (try! (as-contract (distribute-to-pool composition-id amount)))

    (print {
      event:          "royalty-deposited",
      composition-id: composition-id,
      depositor:      caller,
      amount:         amount
    })

    (ok true)
  )
)

;; Allocate the royalty pool across individual collaborator claimable balances.
;; Must be called before collaborators can claim. Can be called by any collaborator
;; or the primary owner. Drains the pool to zero and increments total-distributed.
(define-public (allocate-pool (composition-id uint))
  (let (
    (comp (unwrap! (map-get? compositions { composition-id: composition-id })
                   ERR-COMPOSITION-NOT-FOUND))
    (pool (get royalty-pool comp))
    (n    (get num-collaborators comp))
  )
    (asserts! (or (is-primary-owner composition-id tx-sender)
                  (is-collaborator composition-id tx-sender))
              ERR-NOT-AUTHORIZED)
    (asserts! (> pool u0) ERR-ZERO-AMOUNT)

    (let ((allocated (allocate-to-collaborators composition-id pool n)))
      (map-set compositions { composition-id: composition-id }
        (merge comp {
          royalty-pool:      u0,
          total-distributed: (+ (get total-distributed comp) pool)
        })
      )
      (var-set total-royalties-paid (+ (var-get total-royalties-paid) pool))
      (print { event: "pool-allocated", composition-id: composition-id, amount: pool })
      (ok pool)
    )
  )
)

;; A collaborator withdraws their accrued claimable royalties
(define-public (claim-royalties (composition-id uint))
  (let (
    (caller     tx-sender)
    (split-data (unwrap! (map-get? collaborator-splits
                           { composition-id: composition-id, collaborator: caller })
                         ERR-COLLABORATOR-NOT-FOUND))
    (amount     (get claimable-balance split-data))
  )
    (asserts! (> amount u0) ERR-ZERO-AMOUNT)

    ;; Zero balance before transfer to guard against reentrancy
    (map-set collaborator-splits
      { composition-id: composition-id, collaborator: caller }
      (merge split-data {
        claimable-balance: u0,
        total-claimed:     (+ (get total-claimed split-data) amount)
      })
    )

    ;; Transfer from contract to collaborator
    (try! (as-contract (stx-transfer? amount tx-sender caller)))

    (print {
      event:          "royalties-claimed",
      composition-id: composition-id,
      collaborator:   caller,
      amount:         amount
    })

    (ok amount)
  )
)

;; ============================================================
;; READ-ONLY FUNCTIONS
;; ============================================================

(define-read-only (get-composition (composition-id uint))
  (map-get? compositions { composition-id: composition-id })
)

(define-read-only (get-collaborator-split (composition-id uint) (collaborator principal))
  (map-get? collaborator-splits { composition-id: composition-id, collaborator: collaborator })
)

(define-read-only (get-license (license-id uint))
  (map-get? licenses { license-id: license-id })
)

(define-read-only (get-stream (stream-id uint))
  (map-get? streams { stream-id: stream-id })
)

(define-read-only (get-claimable-balance (composition-id uint) (collaborator principal))
  (match (map-get? collaborator-splits { composition-id: composition-id, collaborator: collaborator })
    split-data (ok (get claimable-balance split-data))
    ERR-COLLABORATOR-NOT-FOUND
  )
)

(define-read-only (get-royalty-pool (composition-id uint))
  (match (map-get? compositions { composition-id: composition-id })
    comp (ok (get royalty-pool comp))
    ERR-COMPOSITION-NOT-FOUND
  )
)

(define-read-only (get-composition-license-count (composition-id uint))
  (default-to u0 (get count (map-get? composition-license-count { composition-id: composition-id })))
)

(define-read-only (get-composition-stream-count (composition-id uint))
  (default-to u0 (get count (map-get? composition-stream-count { composition-id: composition-id })))
)

(define-read-only (get-licensee-license-count (licensee principal))
  (default-to u0 (get count (map-get? licensee-license-count { licensee: licensee })))
)

(define-read-only (get-licensee-license-at (licensee principal) (index uint))
  (match (map-get? licensee-licenses { licensee: licensee, index: index })
    entry (ok (get license-id entry))
    ERR-LICENSE-NOT-FOUND
  )
)

(define-read-only (get-collaborator-at (composition-id uint) (index uint))
  (match (map-get? composition-collaborators { composition-id: composition-id, index: index })
    entry (ok (get collaborator entry))
    ERR-COLLABORATOR-NOT-FOUND
  )
)

(define-read-only (get-next-composition-id)
  (var-get next-composition-id)
)

(define-read-only (get-next-license-id)
  (var-get next-license-id)
)

(define-read-only (get-next-stream-id)
  (var-get next-stream-id)
)

(define-read-only (get-total-royalties-paid)
  (var-get total-royalties-paid)
)

(define-read-only (get-platform-treasury)
  (var-get platform-treasury)
)

;; Estimate accrued (unsettled) value for an active stream up to the current block
(define-read-only (estimate-stream-accrual (stream-id uint))
  (match (map-get? streams { stream-id: stream-id })
    stream
      (if (get is-active stream)
        (ok (* (get rate-per-block stream)
               (- stacks-block-height (get last-settled-at stream))))
        (ok u0)
      )
    ERR-STREAM-NOT-FOUND
  )
)

;; ============================================================
;; ADMIN FUNCTIONS
;; ============================================================

;; Transfer the platform treasury address (contract owner only)
(define-public (set-platform-treasury (new-treasury principal))
  (begin
    (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
    (var-set platform-treasury new-treasury)
    (print { event: "treasury-updated", new-treasury: new-treasury })
    (ok true)
  )
)

;; ============================================================
;; CONSTANT ACCESSORS (re-exported for external callers)
;; ============================================================

(define-read-only (composition-status-active)   STATUS-ACTIVE)
(define-read-only (composition-status-inactive) STATUS-INACTIVE)
(define-read-only (composition-status-disputed) STATUS-DISPUTED)

(define-read-only (license-type-sync)        LICENSE-SYNC)
(define-read-only (license-type-mechanical)  LICENSE-MECHANICAL)
(define-read-only (license-type-master)      LICENSE-MASTER)
(define-read-only (license-type-print)       LICENSE-PRINT)
(define-read-only (license-type-performance) LICENSE-PERFORMANCE)
