;; Talent Escrow - Decentralized Freelance Payment Protection
;; Trustless escrow for freelance work with milestone payments and dispute resolution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u600))
(define-constant err-not-authorized (err u601))
(define-constant err-contract-not-found (err u602))
(define-constant err-invalid-amount (err u603))
(define-constant err-already-funded (err u604))
(define-constant err-not-funded (err u605))
(define-constant err-milestone-not-found (err u606))
(define-constant err-invalid-status (err u607))
(define-constant err-deadline-passed (err u608))
(define-constant err-already-approved (err u609))
(define-constant err-insufficient-escrow (err u610))
(define-constant err-dispute-active (err u611))
(define-constant err-not-arbitrator (err u612))
(define-constant err-invalid-rating (err u613))
(define-constant err-already-reviewed (err u614))
(define-constant err-system-paused (err u615))
(define-constant err-invalid-split (err u616))
(define-constant err-milestone-not-submitted (err u617))

;; Contract status
(define-constant status-created u1)
(define-constant status-funded u2)
(define-constant status-active u3)
(define-constant status-completed u4)
(define-constant status-disputed u5)
(define-constant status-cancelled u6)

;; Milestone status
(define-constant milestone-pending u1)
(define-constant milestone-in-progress u2)
(define-constant milestone-submitted u3)
(define-constant milestone-approved u4)
(define-constant milestone-disputed u5)

;; Time constants
(define-constant auto-release-delay u1440) ;; ~10 days
(define-constant dispute-window u432) ;; ~3 days

;; Data Variables
(define-data-var system-paused bool false)
(define-data-var total-contracts uint u0)
(define-data-var total-value-escrowed uint u0)
(define-data-var total-contracts-completed uint u0)
(define-data-var platform-fee-rate uint u0) ;; 0% platform fee

;; Data Maps

;; Work contracts
(define-map contracts
  uint
  {
    client: principal,
    provider: principal,
    description: (string-ascii 500),
    total-value: uint,
    escrow-balance: uint,
    milestone-count: uint,
    status: uint,
    deadline: uint,
    created-at: uint,
    funded: bool,
    completed-milestones: uint,
    dispute-id: (optional uint)
  }
)

;; Milestones within contracts
(define-map milestones
  { contract-id: uint, milestone-id: uint }
  {
    description: (string-ascii 300),
    payment-amount: uint,
    deadline: uint,
    status: uint,
    submitted-at: (optional uint),
    approved-at: (optional uint),
    deliverable: (optional (string-ascii 500))
  }
)

;; User reputation profiles
(define-map reputation
  principal
  {
    contracts-completed: uint,
    contracts-created: uint,
    total-earned: uint,
    total-spent: uint,
    average-rating: uint,
    total-reviews: uint,
    dispute-count: uint,
    success-rate: uint
  }
)

;; Reviews for completed contracts
(define-map reviews
  { contract-id: uint, reviewer: principal }
  {
    rating: uint,
    comment: (string-ascii 500),
    reviewed-at: uint
  }
)

;; Disputes
(define-map disputes
  uint
  {
    contract-id: uint,
    raised-by: principal,
    reason: (string-ascii 500),
    raised-at: uint,
    arbitrator: (optional principal),
    resolved: bool,
    resolution: (optional uint)
  }
)

(define-data-var dispute-count uint u0)

;; Arbitrators
(define-map arbitrators principal bool)

;; Arbitrator stakes
(define-map arbitrator-stakes principal uint)

;; Private Functions

(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

(define-private (is-contract-client (contract-id uint))
  (match (map-get? contracts contract-id)
    contract-data (is-eq tx-sender (get client contract-data))
    false
  )
)

(define-private (is-contract-provider (contract-id uint))
  (match (map-get? contracts contract-id)
    contract-data (is-eq tx-sender (get provider contract-data))
    false
  )
)

(define-private (get-reputation (user principal))
  (default-to
    {
      contracts-completed: u0,
      contracts-created: u0,
      total-earned: u0,
      total-spent: u0,
      average-rating: u0,
      total-reviews: u0,
      dispute-count: u0,
      success-rate: u10000
    }
    (map-get? reputation user)
  )
)

(define-private (update-success-rate (user principal) (success bool))
  (let
    (
      (rep (get-reputation user))
      (completed (get contracts-completed rep))
      (current-successes (/ (* (get success-rate rep) completed) u10000))
      (new-successes (if success (+ current-successes u1) current-successes))
      (new-total (+ completed u1))
      (new-rate (if (is-eq new-total u0) u10000 (/ (* new-successes u10000) new-total)))
    )
    (map-set reputation user
      (merge rep { success-rate: new-rate })
    )
  )
)

;; Public Functions

;; Create a new work contract
(define-public (create-contract 
    (provider principal)
    (description (string-ascii 500))
    (total-value uint)
    (milestone-count uint)
    (deadline uint)
  )
  (let
    (
      (contract-id (var-get total-contracts))
      (client tx-sender)
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (> (len description) u0) err-invalid-amount)
    (asserts! (> total-value u0) err-invalid-amount)
    (asserts! (>= total-value u1000000) err-invalid-amount) ;; Min 1 STX
    (asserts! (> milestone-count u0) err-invalid-amount)
    (asserts! (<= milestone-count u20) err-invalid-amount) ;; Max 20 milestones
    (asserts! (> deadline stacks-block-height) err-deadline-passed)
    (asserts! (not (is-eq client provider)) err-not-authorized)
    
    (map-set contracts contract-id
      {
        client: client,
        provider: provider,
        description: description,
        total-value: total-value,
        escrow-balance: u0,
        milestone-count: milestone-count,
        status: status-created,
        deadline: deadline,
        created-at: stacks-block-height,
        funded: false,
        completed-milestones: u0,
        dispute-id: none
      }
    )
    
    (var-set total-contracts (+ contract-id u1))
    (ok contract-id)
  )
)

;; Client funds the contract escrow
(define-public (fund-contract (contract-id uint))
  (let
    (
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
      (client tx-sender)
      (amount (get total-value contract-data))
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (is-contract-client contract-id) err-not-authorized)
    (asserts! (not (get funded contract-data)) err-already-funded)
    
    (try! (stx-transfer? amount client (as-contract tx-sender)))
    
    (map-set contracts contract-id
      (merge contract-data {
        escrow-balance: amount,
        status: status-funded,
        funded: true
      })
    )
    
    (var-set total-value-escrowed (+ (var-get total-value-escrowed) amount))
    (ok true)
  )
)

;; Create milestone details
(define-public (create-milestone
    (contract-id uint)
    (milestone-id uint)
    (description (string-ascii 300))
    (payment-amount uint)
    (milestone-deadline uint)
  )
  (let
    (
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (is-contract-client contract-id) err-not-authorized)
    (asserts! (< milestone-id (get milestone-count contract-data)) err-invalid-amount)
    (asserts! (> (len description) u0) err-invalid-amount)
    (asserts! (> payment-amount u0) err-invalid-amount)
    (asserts! (> milestone-deadline stacks-block-height) err-deadline-passed)
    
    (map-set milestones
      { contract-id: contract-id, milestone-id: milestone-id }
      {
        description: description,
        payment-amount: payment-amount,
        deadline: milestone-deadline,
        status: milestone-pending,
        submitted-at: none,
        approved-at: none,
        deliverable: none
      }
    )
    
    (ok true)
  )
)

;; Provider starts work on milestone
(define-public (start-milestone (contract-id uint) (milestone-id uint))
  (let
    (
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
      (milestone-data (unwrap! (map-get? milestones { contract-id: contract-id, milestone-id: milestone-id }) err-milestone-not-found))
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (is-contract-provider contract-id) err-not-authorized)
    (asserts! (get funded contract-data) err-not-funded)
    (asserts! (is-eq (get status milestone-data) milestone-pending) err-invalid-status)
    
    (map-set milestones
      { contract-id: contract-id, milestone-id: milestone-id }
      (merge milestone-data { status: milestone-in-progress })
    )
    
    (map-set contracts contract-id
      (merge contract-data { status: status-active })
    )
    
    (ok true)
  )
)

;; Provider submits milestone deliverable
(define-public (submit-milestone (contract-id uint) (milestone-id uint) (deliverable (string-ascii 500)))
  (let
    (
      (milestone-data (unwrap! (map-get? milestones { contract-id: contract-id, milestone-id: milestone-id }) err-milestone-not-found))
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (is-contract-provider contract-id) err-not-authorized)
    (asserts! (is-eq (get status milestone-data) milestone-in-progress) err-invalid-status)
    (asserts! (> (len deliverable) u0) err-invalid-amount)
    
    (map-set milestones
      { contract-id: contract-id, milestone-id: milestone-id }
      (merge milestone-data {
        status: milestone-submitted,
        submitted-at: (some stacks-block-height),
        deliverable: (some deliverable)
      })
    )
    
    (ok true)
  )
)

;; Client approves milestone and releases payment
(define-public (approve-milestone (contract-id uint) (milestone-id uint))
  (let
    (
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
      (milestone-data (unwrap! (map-get? milestones { contract-id: contract-id, milestone-id: milestone-id }) err-milestone-not-found))
      (provider (get provider contract-data))
      (payment (get payment-amount milestone-data))
      (new-completed (+ (get completed-milestones contract-data) u1))
      (all-complete (is-eq new-completed (get milestone-count contract-data)))
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (is-contract-client contract-id) err-not-authorized)
    (asserts! (is-eq (get status milestone-data) milestone-submitted) err-milestone-not-submitted)
    (asserts! (>= (get escrow-balance contract-data) payment) err-insufficient-escrow)
    
    (map-set milestones
      { contract-id: contract-id, milestone-id: milestone-id }
      (merge milestone-data {
        status: milestone-approved,
        approved-at: (some stacks-block-height)
      })
    )
    
    (map-set contracts contract-id
      (merge contract-data {
        escrow-balance: (- (get escrow-balance contract-data) payment),
        completed-milestones: new-completed,
        status: (if all-complete status-completed (get status contract-data))
      })
    )
    
    (try! (as-contract (stx-transfer? payment tx-sender provider)))
    
    (if all-complete
      (begin
        (var-set total-contracts-completed (+ (var-get total-contracts-completed) u1))
        (let
          (
            (provider-rep (get-reputation provider))
          )
          (map-set reputation provider
            (merge provider-rep {
              contracts-completed: (+ (get contracts-completed provider-rep) u1),
              total-earned: (+ (get total-earned provider-rep) (get total-value contract-data))
            })
          )
          (update-success-rate provider true)
        )
      )
      true
    )
    
    (ok payment)
  )
)

;; Raise a dispute
(define-public (raise-dispute (contract-id uint) (reason (string-ascii 500)))
  (let
    (
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
      (dispute-id (var-get dispute-count))
      (raiser tx-sender)
    )
    (asserts! (not (var-get system-paused)) err-system-paused)
    (asserts! (or (is-contract-client contract-id) (is-contract-provider contract-id)) err-not-authorized)
    (asserts! (is-none (get dispute-id contract-data)) err-dispute-active)
    (asserts! (> (len reason) u0) err-invalid-amount)
    
    (map-set disputes dispute-id
      {
        contract-id: contract-id,
        raised-by: raiser,
        reason: reason,
        raised-at: stacks-block-height,
        arbitrator: none,
        resolved: false,
        resolution: none
      }
    )
    
    (map-set contracts contract-id
      (merge contract-data {
        status: status-disputed,
        dispute-id: (some dispute-id)
      })
    )
    
    (var-set dispute-count (+ dispute-id u1))
    (ok dispute-id)
  )
)

;; Arbitrator resolves dispute with percentage split
(define-public (resolve-dispute (dispute-id uint) (client-percentage uint))
  (let
    (
      (dispute-data (unwrap! (map-get? disputes dispute-id) err-contract-not-found))
      (contract-id (get contract-id dispute-data))
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
      (arbitrator tx-sender)
      (escrow (get escrow-balance contract-data))
      (client-amount (/ (* escrow client-percentage) u10000))
      (provider-amount (- escrow client-amount))
    )
    (asserts! (default-to false (map-get? arbitrators arbitrator)) err-not-arbitrator)
    (asserts! (not (get resolved dispute-data)) err-invalid-status)
    (asserts! (<= client-percentage u10000) err-invalid-split)
    
    (map-set disputes dispute-id
      (merge dispute-data {
        arbitrator: (some arbitrator),
        resolved: true,
        resolution: (some client-percentage)
      })
    )
    
    (map-set contracts contract-id
      (merge contract-data {
        status: status-completed,
        escrow-balance: u0
      })
    )
    
    (if (> client-amount u0)
      (try! (as-contract (stx-transfer? client-amount tx-sender (get client contract-data))))
      true
    )
    
    (if (> provider-amount u0)
      (try! (as-contract (stx-transfer? provider-amount tx-sender (get provider contract-data))))
      true
    )
    
    (ok { client-amount: client-amount, provider-amount: provider-amount })
  )
)

;; Leave a review after contract completion
(define-public (leave-review (contract-id uint) (rating uint) (comment (string-ascii 500)))
  (let
    (
      (contract-data (unwrap! (map-get? contracts contract-id) err-contract-not-found))
      (reviewer tx-sender)
      (reviewee (if (is-contract-client contract-id) (get provider contract-data) (get client contract-data)))
      (reviewee-rep (get-reputation reviewee))
      (current-total (get total-reviews reviewee-rep))
      (current-avg (get average-rating reviewee-rep))
      (new-total (+ current-total u1))
      (new-avg (/ (+ (* current-avg current-total) rating) new-total))
    )
    (asserts! (is-eq (get status contract-data) status-completed) err-invalid-status)
    (asserts! (or (is-contract-client contract-id) (is-contract-provider contract-id)) err-not-authorized)
    (asserts! (and (>= rating u1) (<= rating u5)) err-invalid-rating)
    (asserts! (is-none (map-get? reviews { contract-id: contract-id, reviewer: reviewer })) err-already-reviewed)
    
    (map-set reviews
      { contract-id: contract-id, reviewer: reviewer }
      {
        rating: rating,
        comment: comment,
        reviewed-at: stacks-block-height
      }
    )
    
    (map-set reputation reviewee
      (merge reviewee-rep {
        average-rating: new-avg,
        total-reviews: new-total
      })
    )
    
    (ok true)
  )
)

;; Administrative Functions

(define-public (register-arbitrator (arbitrator principal) (stake-amount uint))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (>= stake-amount u1000000000) err-invalid-amount) ;; Min 1000 STX stake
    (map-set arbitrators arbitrator true)
    (map-set arbitrator-stakes arbitrator stake-amount)
    (ok true)
  )
)

(define-public (emergency-pause)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set system-paused true)
    (ok true)
  )
)

(define-public (emergency-resume)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set system-paused false)
    (ok true)
  )
)

;; Read-Only Functions

(define-read-only (get-contract-details (contract-id uint))
  (map-get? contracts contract-id)
)

(define-read-only (get-milestone-details (contract-id uint) (milestone-id uint))
  (map-get? milestones { contract-id: contract-id, milestone-id: milestone-id })
)

(define-read-only (get-user-reputation (user principal))
  (get-reputation user)
)

(define-read-only (calculate-completion-rate (user principal))
  (let
    (
      (rep (get-reputation user))
    )
    (ok (get success-rate rep))
  )
)

(define-read-only (get-contract-status (contract-id uint))
  (match (map-get? contracts contract-id)
    contract-data (ok (get status contract-data))
    err-contract-not-found
  )
)

(define-read-only (estimate-payout (contract-id uint) (milestone-id uint))
  (match (map-get? milestones { contract-id: contract-id, milestone-id: milestone-id })
    milestone-data (ok (get payment-amount milestone-data))
    err-milestone-not-found
  )
)

(define-read-only (is-arbitrator (user principal))
  (default-to false (map-get? arbitrators user))
)

(define-read-only (get-dispute-details (dispute-id uint))
  (map-get? disputes dispute-id)
)

(define-read-only (get-platform-stats)
  {
    total-contracts: (var-get total-contracts),
    completed-contracts: (var-get total-contracts-completed),
    total-escrowed: (var-get total-value-escrowed),
    system-paused: (var-get system-paused)
  }
)

(define-read-only (can-release-funds (contract-id uint) (milestone-id uint))
  (match (map-get? milestones { contract-id: contract-id, milestone-id: milestone-id })
    milestone-data (ok (is-eq (get status milestone-data) milestone-submitted))
    err-milestone-not-found
  )
)

(define-read-only (get-review (contract-id uint) (reviewer principal))
  (map-get? reviews { contract-id: contract-id, reviewer: reviewer })
)

(define-read-only (get-average-rating (user principal))
  (let
    (
      (rep (get-reputation user))
    )
    (ok (get average-rating rep))
  )
)

(define-read-only (get-escrow-balance (contract-id uint))
  (match (map-get? contracts contract-id)
    contract-data (ok (get escrow-balance contract-data))
    err-contract-not-found
  )
)