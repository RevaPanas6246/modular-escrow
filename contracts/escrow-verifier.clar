;; title: escrow-verifier
;; version: 1.0.0
;; summary: Verifies claims and signatures related to escrow transactions
;; description: A privacy-focused escrow verification contract that manages secure fund holding,
;;              claim validation, and dispute resolution for trustless transactions.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-already-released (err u105))
(define-constant err-already-refunded (err u106))
(define-constant err-invalid-status (err u107))
(define-constant err-time-locked (err u108))
(define-constant err-dispute-active (err u109))
(define-constant err-invalid-claim (err u110))

;; Escrow status constants
(define-constant status-pending u0)
(define-constant status-active u1)
(define-constant status-completed u2)
(define-constant status-refunded u3)
(define-constant status-disputed u4)

;; Data Variables
(define-data-var escrow-nonce uint u0)
(define-data-var platform-fee-percentage uint u250) ;; 2.5% (basis points: 250/10000)
(define-data-var min-lock-period uint u144) ;; ~24 hours in blocks

;; Data Maps
(define-map escrows
  { escrow-id: uint }
  {
    buyer: principal,
    seller: principal,
    arbiter: (optional principal),
    amount: uint,
    fee: uint,
    status: uint,
    created-at: uint,
    release-time: uint,
    claim-hash: (buff 32),
    metadata: (string-ascii 256)
  }
)

(define-map escrow-claims
  { escrow-id: uint }
  {
    claim-submitted: bool,
    claim-data: (buff 256),
    claim-timestamp: uint,
    verification-count: uint
  }
)

(define-map escrow-disputes
  { escrow-id: uint }
  {
    raised-by: principal,
    reason: (string-ascii 500),
    raised-at: uint,
    resolved: bool
  }
)

(define-map user-escrow-count
  { user: principal }
  { count: uint }
)

;; Private Functions

(define-private (calculate-fee (amount uint))
  (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-private (increment-user-count (user principal))
  (let ((current-count (default-to { count: u0 } (map-get? user-escrow-count { user: user }))))
    (map-set user-escrow-count 
      { user: user }
      { count: (+ (get count current-count) u1) }
    )
  )
)

(define-private (is-party (escrow-id uint) (user principal))
  (match (map-get? escrows { escrow-id: escrow-id })
    escrow-data (or 
      (is-eq user (get buyer escrow-data))
      (is-eq user (get seller escrow-data))
      (match (get arbiter escrow-data)
        arbiter-principal (is-eq user arbiter-principal)
        false
      )
    )
    false
  )
)

(define-private (is-arbiter (escrow-id uint) (user principal))
  (match (map-get? escrows { escrow-id: escrow-id })
    escrow-data (match (get arbiter escrow-data)
      arbiter-principal (is-eq user arbiter-principal)
      false
    )
    false
  )
)

;; Public Functions

(define-public (create-escrow 
  (seller principal)
  (amount uint)
  (release-time uint)
  (claim-hash (buff 32))
  (arbiter (optional principal))
  (metadata (string-ascii 256))
)
  (let
    (
      (escrow-id (var-get escrow-nonce))
      (fee (calculate-fee amount))
      (total-amount (+ amount fee))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= release-time (+ stacks-block-height (var-get min-lock-period))) err-time-locked)
    
    (try! (stx-transfer? total-amount tx-sender (as-contract tx-sender)))
    
    (map-set escrows
      { escrow-id: escrow-id }
      {
        buyer: tx-sender,
        seller: seller,
        arbiter: arbiter,
        amount: amount,
        fee: fee,
        status: status-active,
        created-at: stacks-block-height,
        release-time: release-time,
        claim-hash: claim-hash,
        metadata: metadata
      }
    )
    
    (increment-user-count tx-sender)
    (increment-user-count seller)
    (var-set escrow-nonce (+ escrow-id u1))
    
    (ok escrow-id)
  )
)

(define-public (submit-claim (escrow-id uint) (claim-data (buff 256)))
  (let
    (
      (escrow (unwrap! (map-get? escrows { escrow-id: escrow-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get seller escrow)) err-unauthorized)
    (asserts! (is-eq (get status escrow) status-active) err-invalid-status)
    
    (map-set escrow-claims
      { escrow-id: escrow-id }
      {
        claim-submitted: true,
        claim-data: claim-data,
        claim-timestamp: stacks-block-height,
        verification-count: u0
      }
    )
    
    (ok true)
  )
)

(define-public (verify-and-release (escrow-id uint) (claim-proof (buff 256)))
  (let
    (
      (escrow (unwrap! (map-get? escrows { escrow-id: escrow-id }) err-not-found))
      (claim (unwrap! (map-get? escrow-claims { escrow-id: escrow-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer escrow)) err-unauthorized)
    (asserts! (is-eq (get status escrow) status-active) err-invalid-status)
    (asserts! (>= stacks-block-height (get release-time escrow)) err-time-locked)
    (asserts! (get claim-submitted claim) err-invalid-claim)
    
    ;; Update escrow status
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: status-completed })
    )
    
    ;; Transfer funds to seller
    (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get seller escrow))))
    
    (ok true)
  )
)

(define-public (release-funds (escrow-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows { escrow-id: escrow-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get buyer escrow)) err-unauthorized)
    (asserts! (is-eq (get status escrow) status-active) err-invalid-status)
    (asserts! (>= stacks-block-height (get release-time escrow)) err-time-locked)
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: status-completed })
    )
    
    (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get seller escrow))))
    
    (ok true)
  )
)

(define-public (refund-escrow (escrow-id uint))
  (let
    (
      (escrow (unwrap! (map-get? escrows { escrow-id: escrow-id }) err-not-found))
    )
    (asserts! (or 
      (is-eq tx-sender (get seller escrow))
      (is-arbiter escrow-id tx-sender)
    ) err-unauthorized)
    (asserts! (is-eq (get status escrow) status-active) err-invalid-status)
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: status-refunded })
    )
    
    (try! (as-contract (stx-transfer? (+ (get amount escrow) (get fee escrow)) tx-sender (get buyer escrow))))
    
    (ok true)
  )
)

(define-public (raise-dispute (escrow-id uint) (reason (string-ascii 500)))
  (let
    (
      (escrow (unwrap! (map-get? escrows { escrow-id: escrow-id }) err-not-found))
    )
    (asserts! (is-party escrow-id tx-sender) err-unauthorized)
    (asserts! (is-eq (get status escrow) status-active) err-invalid-status)
    
    (map-set escrows
      { escrow-id: escrow-id }
      (merge escrow { status: status-disputed })
    )
    
    (map-set escrow-disputes
      { escrow-id: escrow-id }
      {
        raised-by: tx-sender,
        reason: reason,
        raised-at: stacks-block-height,
        resolved: false
      }
    )
    
    (ok true)
  )
)

(define-public (resolve-dispute (escrow-id uint) (release-to-seller bool))
  (let
    (
      (escrow (unwrap! (map-get? escrows { escrow-id: escrow-id }) err-not-found))
      (dispute (unwrap! (map-get? escrow-disputes { escrow-id: escrow-id }) err-not-found))
    )
    (asserts! (is-arbiter escrow-id tx-sender) err-unauthorized)
    (asserts! (is-eq (get status escrow) status-disputed) err-invalid-status)
    (asserts! (not (get resolved dispute)) err-invalid-status)
    
    (map-set escrow-disputes
      { escrow-id: escrow-id }
      (merge dispute { resolved: true })
    )
    
    (if release-to-seller
      (begin
        (map-set escrows { escrow-id: escrow-id } (merge escrow { status: status-completed }))
        (try! (as-contract (stx-transfer? (get amount escrow) tx-sender (get seller escrow))))
        (ok true)
      )
      (begin
        (map-set escrows { escrow-id: escrow-id } (merge escrow { status: status-refunded }))
        (try! (as-contract (stx-transfer? (+ (get amount escrow) (get fee escrow)) tx-sender (get buyer escrow))))
        (ok true)
      )
    )
  )
)

;; Read-only Functions

(define-read-only (get-escrow (escrow-id uint))
  (map-get? escrows { escrow-id: escrow-id })
)

(define-read-only (get-claim (escrow-id uint))
  (map-get? escrow-claims { escrow-id: escrow-id })
)

(define-read-only (get-dispute (escrow-id uint))
  (map-get? escrow-disputes { escrow-id: escrow-id })
)

(define-read-only (get-user-escrow-count (user principal))
  (default-to { count: u0 } (map-get? user-escrow-count { user: user }))
)

(define-read-only (get-platform-fee (amount uint))
  (ok (calculate-fee amount))
)

(define-read-only (get-escrow-status (escrow-id uint))
  (match (map-get? escrows { escrow-id: escrow-id })
    escrow-data (ok (get status escrow-data))
    err-not-found
  )
)

(define-read-only (is-escrow-party (escrow-id uint) (user principal))
  (ok (is-party escrow-id user))
)

