;; MicroFund Investment Pool Contract
;; Manages investment pools and fractional ownership for DAO-based micro-investments
;; Enables users to pool resources and invest in fractional assets

;; =============================================================================
;; CONSTANTS
;; =============================================================================

(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_INVALID_INPUT (err u400))
(define-constant ERR_INSUFFICIENT_FUNDS (err u402))
(define-constant ERR_POOL_CLOSED (err u403))
(define-constant ERR_POOL_NOT_FUNDED (err u405))
(define-constant ERR_ALREADY_EXISTS (err u409))
(define-constant CONTRACT_OWNER tx-sender)
(define-constant MINIMUM_INVESTMENT u1000000) ;; 1 STX minimum
(define-constant PLATFORM_FEE_RATE u100) ;; 1% = 100 basis points
(define-constant MAX_INVESTORS_PER_POOL u100)
(define-constant FUNDING_PERIOD u144) ;; ~1 day in blocks

;; Pool status constants
(define-constant STATUS_FUNDING "FUNDING")
(define-constant STATUS_ACTIVE "ACTIVE")
(define-constant STATUS_CLOSED "CLOSED")
(define-constant STATUS_LIQUIDATED "LIQUIDATED")

;; =============================================================================
;; DATA STRUCTURES
;; =============================================================================

;; Investment pool data structure
(define-map investment-pools
  { pool-id: uint }
  {
    pool-name: (string-ascii 256),
    pool-description: (string-ascii 512),
    creator: principal,
    target-amount: uint,
    current-amount: uint,
    minimum-contribution: uint,
    maximum-contribution: uint,
    investor-count: uint,
    creation-block: uint,
    funding-deadline: uint,
    status: (string-ascii 16),
    asset-type: (string-ascii 64),
    expected-return: uint,
    risk-level: (string-ascii 16),
    management-fee: uint,
    total-returns: uint,
    is-active: bool
  }
)

;; Investor positions in pools
(define-map pool-investments
  { pool-id: uint, investor: principal }
  {
    amount-invested: uint,
    shares-owned: uint,
    investment-timestamp: uint,
    last-claim-timestamp: uint,
    total-returns-claimed: uint,
    is-active: bool
  }
)

;; Pool performance tracking
(define-map pool-performance
  { pool-id: uint }
  {
    total-invested: uint,
    current-value: uint,
    total-distributed: uint,
    performance-percentage: int,
    last-update-block: uint,
    dividend-per-share: uint,
    total-fees-collected: uint
  }
)

;; Investor portfolio tracking
(define-map investor-portfolios
  { investor: principal }
  {
    total-invested: uint,
    active-pools: uint,
    total-returns: uint,
    total-fees-paid: uint,
    investment-count: uint,
    first-investment-block: uint,
    last-activity-block: uint
  }
)

;; Pool withdrawal requests
(define-map withdrawal-requests
  { pool-id: uint, investor: principal }
  {
    requested-amount: uint,
    request-timestamp: uint,
    withdrawal-fee: uint,
    status: (string-ascii 16),
    processing-block: uint
  }
)

;; =============================================================================
;; VARIABLES
;; =============================================================================

(define-data-var pool-counter uint u0)
(define-data-var total-platform-fees uint u0)
(define-data-var total-pools-created uint u0)
(define-data-var total-amount-invested uint u0)
(define-data-var contract-paused bool false)
(define-data-var platform-fee-rate uint PLATFORM_FEE_RATE)

;; =============================================================================
;; PRIVATE FUNCTIONS
;; =============================================================================

(define-private (increment-pool-counter)
  (let ((current-count (var-get pool-counter)))
    (var-set pool-counter (+ current-count u1))
    (+ current-count u1)
  )
)

(define-private (calculate-shares (amount uint) (pool-id uint))
  (let (
    (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) u0))
    (current-amount (get current-amount pool))
  )
    (if (is-eq current-amount u0)
      amount ;; First investor gets 1:1 shares
      (/ (* amount u1000000) (get target-amount pool)) ;; Proportional shares
    )
  )
)

(define-private (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-rate)) u10000)
)

(define-private (update-investor-portfolio (investor principal) (amount uint))
  (let (
    (current-portfolio (default-to {
      total-invested: u0,
      active-pools: u0,
      total-returns: u0,
      total-fees-paid: u0,
      investment-count: u0,
      first-investment-block: u1,
      last-activity-block: u1
    } (map-get? investor-portfolios { investor: investor })))
  )
    (map-set investor-portfolios
      { investor: investor }
      (merge current-portfolio {
        total-invested: (+ (get total-invested current-portfolio) amount),
        investment-count: (+ (get investment-count current-portfolio) u1),
        last-activity-block: u1
      })
    )
  )
)

(define-private (is-pool-creator (pool-id uint) (user principal))
  (match (map-get? investment-pools { pool-id: pool-id })
    pool (is-eq (get creator pool) user)
    false
  )
)

(define-private (is-funding-period-active (pool-id uint))
  (match (map-get? investment-pools { pool-id: pool-id })
    pool 
      (and 
        (< u1 (get funding-deadline pool))
        (is-eq (get status pool) STATUS_FUNDING)
      )
    false
  )
)

(define-private (calculate-withdrawal-fee (amount uint))
  (/ (* amount u200) u10000) ;; 2% withdrawal fee
)

;; =============================================================================
;; PUBLIC FUNCTIONS - POOL MANAGEMENT
;; =============================================================================

(define-public (create-investment-pool
  (pool-name (string-ascii 256))
  (pool-description (string-ascii 512))
  (target-amount uint)
  (minimum-contribution uint)
  (maximum-contribution uint)
  (asset-type (string-ascii 64))
  (expected-return uint)
  (risk-level (string-ascii 16))
  (management-fee uint)
)
  (let (
    (new-pool-id (increment-pool-counter))
    (current-block u1)
  )
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    (asserts! (> target-amount u0) ERR_INVALID_INPUT)
    (asserts! (>= minimum-contribution MINIMUM_INVESTMENT) ERR_INVALID_INPUT)
    (asserts! (> maximum-contribution minimum-contribution) ERR_INVALID_INPUT)
    (asserts! (<= management-fee u1000) ERR_INVALID_INPUT) ;; Max 10% management fee
    (asserts! (> (len pool-name) u0) ERR_INVALID_INPUT)
    
    ;; Create new pool
    (map-set investment-pools
      { pool-id: new-pool-id }
      {
        pool-name: pool-name,
        pool-description: pool-description,
        creator: tx-sender,
        target-amount: target-amount,
        current-amount: u0,
        minimum-contribution: minimum-contribution,
        maximum-contribution: maximum-contribution,
        investor-count: u0,
        creation-block: current-block,
        funding-deadline: (+ current-block FUNDING_PERIOD),
        status: STATUS_FUNDING,
        asset-type: asset-type,
        expected-return: expected-return,
        risk-level: risk-level,
        management-fee: management-fee,
        total-returns: u0,
        is-active: true
      }
    )
    
    ;; Initialize pool performance tracking
    (map-set pool-performance
      { pool-id: new-pool-id }
      {
        total-invested: u0,
        current-value: u0,
        total-distributed: u0,
        performance-percentage: 0,
        last-update-block: current-block,
        dividend-per-share: u0,
        total-fees-collected: u0
      }
    )
    
    ;; Update global counters
    (var-set total-pools-created (+ (var-get total-pools-created) u1))
    
    (ok new-pool-id)
  )
)

(define-public (contribute-to-pool (pool-id uint) (amount uint))
  (let (
    (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR_NOT_FOUND))
    (current-investment (default-to {
      amount-invested: u0,
      shares-owned: u0,
      investment-timestamp: u0,
      last-claim-timestamp: u0,
      total-returns-claimed: u0,
      is-active: false
    } (map-get? pool-investments { pool-id: pool-id, investor: tx-sender })))
    (platform-fee (calculate-platform-fee amount))
    (investment-amount (- amount platform-fee))
    (shares (calculate-shares investment-amount pool-id))
  )
    (asserts! (not (var-get contract-paused)) ERR_UNAUTHORIZED)
    (asserts! (is-funding-period-active pool-id) ERR_POOL_CLOSED)
    (asserts! (>= amount (get minimum-contribution pool)) ERR_INVALID_INPUT)
    (asserts! (<= amount (get maximum-contribution pool)) ERR_INVALID_INPUT)
    (asserts! (< (get investor-count pool) MAX_INVESTORS_PER_POOL) ERR_INVALID_INPUT)
    
    ;; Transfer funds from investor
    (try! (stx-transfer? amount tx-sender CONTRACT_OWNER))
    
    ;; Update pool investment record
    (map-set pool-investments
      { pool-id: pool-id, investor: tx-sender }
      {
        amount-invested: (+ (get amount-invested current-investment) investment-amount),
        shares-owned: (+ (get shares-owned current-investment) shares),
        investment-timestamp: u1,
        last-claim-timestamp: u1,
        total-returns-claimed: (get total-returns-claimed current-investment),
        is-active: true
      }
    )
    
    ;; Update pool totals
    (map-set investment-pools
      { pool-id: pool-id }
      (merge pool {
        current-amount: (+ (get current-amount pool) investment-amount),
        investor-count: (if (get is-active current-investment) 
                         (get investor-count pool) 
                         (+ (get investor-count pool) u1))
      })
    )
    
    ;; Update investor portfolio
    (update-investor-portfolio tx-sender investment-amount)
    
    ;; Update platform metrics
    (var-set total-platform-fees (+ (var-get total-platform-fees) platform-fee))
    (var-set total-amount-invested (+ (var-get total-amount-invested) investment-amount))
    
    (ok shares)
  )
)

(define-public (close-pool-funding (pool-id uint))
  (let (
    (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR_NOT_FOUND))
  )
    (asserts! (is-pool-creator pool-id tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status pool) STATUS_FUNDING) ERR_INVALID_INPUT)
    (asserts! (> (get current-amount pool) u0) ERR_POOL_NOT_FUNDED)
    
    (map-set investment-pools
      { pool-id: pool-id }
      (merge pool { status: STATUS_ACTIVE })
    )
    
    (ok true)
  )
)

(define-public (distribute-returns (pool-id uint) (total-returns uint))
  (let (
    (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR_NOT_FOUND))
    (performance (unwrap! (map-get? pool-performance { pool-id: pool-id }) ERR_NOT_FOUND))
    (management-fee (/ (* total-returns (get management-fee pool)) u10000))
    (distributable-amount (- total-returns management-fee))
  )
    (asserts! (is-pool-creator pool-id tx-sender) ERR_UNAUTHORIZED)
    (asserts! (is-eq (get status pool) STATUS_ACTIVE) ERR_POOL_CLOSED)
    (asserts! (> total-returns u0) ERR_INVALID_INPUT)
    
    ;; Update pool performance
    (map-set pool-performance
      { pool-id: pool-id }
      (merge performance {
        total-distributed: (+ (get total-distributed performance) distributable-amount),
        dividend-per-share: (/ distributable-amount (get current-amount pool)),
        total-fees-collected: (+ (get total-fees-collected performance) management-fee),
        last-update-block: u1
      })
    )
    
    ;; Update pool total returns
    (map-set investment-pools
      { pool-id: pool-id }
      (merge pool {
        total-returns: (+ (get total-returns pool) distributable-amount)
      })
    )
    
    (ok distributable-amount)
  )
)

(define-public (request-withdrawal (pool-id uint) (amount uint))
  (let (
    (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) ERR_NOT_FOUND))
    (investment (unwrap! (map-get? pool-investments { pool-id: pool-id, investor: tx-sender }) ERR_NOT_FOUND))
    (withdrawal-fee (calculate-withdrawal-fee amount))
  )
    (asserts! (get is-active investment) ERR_UNAUTHORIZED)
    (asserts! (<= amount (get amount-invested investment)) ERR_INSUFFICIENT_FUNDS)
    (asserts! (> amount u0) ERR_INVALID_INPUT)
    
    (map-set withdrawal-requests
      { pool-id: pool-id, investor: tx-sender }
      {
        requested-amount: amount,
        request-timestamp: u1,
        withdrawal-fee: withdrawal-fee,
        status: "PENDING",
        processing-block: u0
      }
    )
    
    (ok withdrawal-fee)
  )
)

;; =============================================================================
;; READ-ONLY FUNCTIONS
;; =============================================================================

(define-read-only (get-pool-info (pool-id uint))
  (map-get? investment-pools { pool-id: pool-id })
)

(define-read-only (get-pool-performance (pool-id uint))
  (map-get? pool-performance { pool-id: pool-id })
)

(define-read-only (get-investor-position (pool-id uint) (investor principal))
  (map-get? pool-investments { pool-id: pool-id, investor: investor })
)

(define-read-only (get-investor-portfolio (investor principal))
  (map-get? investor-portfolios { investor: investor })
)

(define-read-only (calculate-investor-returns (pool-id uint) (investor principal))
  (let (
    (investment (unwrap! (map-get? pool-investments { pool-id: pool-id, investor: investor }) (some u0)))
    (performance (unwrap! (map-get? pool-performance { pool-id: pool-id }) (some u0)))
    (shares (get shares-owned investment))
    (dividend-per-share (get dividend-per-share performance))
  )
    (some (* shares dividend-per-share))
  )
)

(define-read-only (get-pool-funding-progress (pool-id uint))
  (let (
    (pool (unwrap! (map-get? investment-pools { pool-id: pool-id }) (some { progress: u0, remaining: u0 })))
    (current (get current-amount pool))
    (target (get target-amount pool))
  )
    (some {
      progress: (/ (* current u100) target),
      remaining: (- target current)
    })
  )
)

(define-read-only (get-withdrawal-request (pool-id uint) (investor principal))
  (map-get? withdrawal-requests { pool-id: pool-id, investor: investor })
)

(define-read-only (get-total-pools)
  (var-get total-pools-created)
)

(define-read-only (get-total-invested)
  (var-get total-amount-invested)
)

(define-read-only (get-platform-fees)
  (var-get total-platform-fees)
)

(define-read-only (is-contract-paused)
  (var-get contract-paused)
)

;; =============================================================================
;; ADMIN FUNCTIONS
;; =============================================================================

(define-public (pause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-paused true)
    (ok true)
  )
)

(define-public (unpause-contract)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set contract-paused false)
    (ok true)
  )
)

(define-public (update-platform-fee-rate (new-rate uint))
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-rate u1000) ERR_INVALID_INPUT) ;; Max 10%
    (var-set platform-fee-rate new-rate)
    (ok true)
  )
)

