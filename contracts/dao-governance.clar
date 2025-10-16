;; MicroFund DAO Governance Contract
;; Manages democratic governance, voting, and proposal system for investment decisions
;; Enables community-driven decision making for investment opportunities

;; =============================================================================
;; CONSTANTS
;; =============================================================================

(define-constant ERR_NOT_FOUND (err u404))
(define-constant ERR_UNAUTHORIZED (err u401))
(define-constant ERR_INVALID_INPUT (err u400))
(define-constant ERR_ALREADY_VOTED (err u409))
(define-constant ERR_VOTING_CLOSED (err u403))
(define-constant ERR_INSUFFICIENT_TOKENS (err u402))
(define-constant ERR_PROPOSAL_EXPIRED (err u408))
(define-constant CONTRACT_OWNER tx-sender)

;; Voting and proposal constants
(define-constant VOTING_PERIOD u1008) ;; ~1 week in blocks
(define-constant MINIMUM_QUORUM u2500) ;; 25% = 2500 basis points
(define-constant PROPOSAL_THRESHOLD u100) ;; 1% of tokens required to create proposal
(define-constant EXECUTION_DELAY u144) ;; ~1 day delay before execution
(define-constant MAX_PROPOSALS_PER_USER u5)

;; Proposal types
(define-constant PROPOSAL_INVESTMENT "INVESTMENT")
(define-constant PROPOSAL_GOVERNANCE "GOVERNANCE")
(define-constant PROPOSAL_OPERATIONAL "OPERATIONAL")
(define-constant PROPOSAL_EMERGENCY "EMERGENCY")

;; Proposal status
(define-constant STATUS_ACTIVE "ACTIVE")
(define-constant STATUS_PASSED "PASSED")
(define-constant STATUS_REJECTED "REJECTED")
(define-constant STATUS_EXECUTED "EXECUTED")
(define-constant STATUS_EXPIRED "EXPIRED")

;; Vote choices
(define-constant VOTE_YES "YES")
(define-constant VOTE_NO "NO")
(define-constant VOTE_ABSTAIN "ABSTAIN")

;; =============================================================================
;; DATA STRUCTURES
;; =============================================================================

;; Governance proposals
(define-map proposals
  { proposal-id: uint }
  {
    proposer: principal,
    proposal-type: (string-ascii 16),
    title: (string-ascii 256),
    description: (string-ascii 1024),
    investment-amount: uint,
    target-asset: (string-ascii 128),
    expected-return: uint,
    risk-assessment: (string-ascii 256),
    creation-timestamp: uint,
    voting-start-block: uint,
    voting-end-block: uint,
    execution-block: uint,
    status: (string-ascii 16),
    yes-votes: uint,
    no-votes: uint,
    abstain-votes: uint,
    total-voting-power: uint,
    quorum-reached: bool,
    executed: bool,
    execution-result: (optional (string-ascii 256))
  }
)

;; Individual votes on proposals
(define-map votes
  { proposal-id: uint, voter: principal }
  {
    vote-choice: (string-ascii 16),
    voting-power: uint,
    timestamp: uint,
    rationale: (optional (string-ascii 512))
  }
)

;; Governance token balances and voting power
(define-map governance-tokens
  { holder: principal }
  {
    balance: uint,
    voting-power: uint,
    delegated-to: (optional principal),
    delegated-power: uint,
    last-claim-block: uint,
    total-earned: uint,
    locked-until: uint
  }
)

;; Vote delegation records
(define-map delegations
  { delegator: principal, delegate: principal }
  {
    power-delegated: uint,
    delegation-timestamp: uint,
    is-active: bool
  }
)

;; Proposal execution queue
(define-map execution-queue
  { proposal-id: uint }
  {
    execution-timestamp: uint,
    execution-data: (string-ascii 512),
    executed: bool,
    execution-result: (optional (string-ascii 256))
  }
)

;; User proposal tracking
(define-map user-proposals
  { user: principal }
  {
    active-proposals: uint,
    total-proposals: uint,
    successful-proposals: uint,
    last-proposal-block: uint
  }
)

;; Governance statistics
(define-map governance-stats
  { period: uint }
  {
    total-proposals: uint,
    successful-proposals: uint,
    total-votes-cast: uint,
    average-turnout: uint,
    total-voting-power: uint
  }
)

;; =============================================================================
;; VARIABLES
;; =============================================================================

(define-data-var proposal-counter uint u0)
(define-data-var total-governance-tokens uint u0)
(define-data-var total-voting-power uint u0)
(define-data-var governance-active bool true)
(define-data-var minimum-quorum uint MINIMUM_QUORUM)
(define-data-var voting-period uint VOTING_PERIOD)
(define-data-var proposal-threshold uint PROPOSAL_THRESHOLD)

;; =============================================================================
;; PRIVATE FUNCTIONS
;; =============================================================================

(define-private (increment-proposal-counter)
  (let ((current-count (var-get proposal-counter)))
    (var-set proposal-counter (+ current-count u1))
    (+ current-count u1)
  )
)

(define-private (get-voting-power (user principal))
  (match (map-get? governance-tokens { holder: user })
    tokens (get voting-power tokens)
    u0
  )
)

(define-private (calculate-quorum (total-power uint))
  (/ (* total-power (var-get minimum-quorum)) u10000)
)

(define-private (is-quorum-reached (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal
      (let (
        (total-votes (+ (+ (get yes-votes proposal) (get no-votes proposal)) (get abstain-votes proposal)))
        (required-quorum (calculate-quorum (get total-voting-power proposal)))
      )
        (>= total-votes required-quorum)
      )
    false
  )
)

(define-private (is-proposal-passed (proposal-id uint))
  (match (map-get? proposals { proposal-id: proposal-id })
    proposal
      (let (
        (yes-votes (get yes-votes proposal))
        (no-votes (get no-votes proposal))
        (total-decisive-votes (+ yes-votes no-votes))
      )
        (and
          (> total-decisive-votes u0)
          (> yes-votes no-votes)
          (is-quorum-reached proposal-id)
        )
      )
    false
  )
)

(define-private (update-user-proposal-stats (user principal) (successful bool))
  (let (
    (current-stats (default-to {
      active-proposals: u0,
      total-proposals: u0,
      successful-proposals: u0,
      last-proposal-block: u0
    } (map-get? user-proposals { user: user })))
  )
    (map-set user-proposals
      { user: user }
      (merge current-stats {
        total-proposals: (+ (get total-proposals current-stats) u1),
        successful-proposals: (if successful 
                               (+ (get successful-proposals current-stats) u1)
                               (get successful-proposals current-stats)),
        last-proposal-block: u1
      })
    )
  )
)

(define-private (mint-governance-tokens (recipient principal) (amount uint))
  (let (
    (current-balance (default-to {
      balance: u0,
      voting-power: u0,
      delegated-to: none,
      delegated-power: u0,
      last-claim-block: u0,
      total-earned: u0,
      locked-until: u0
    } (map-get? governance-tokens { holder: recipient })))
  )
    (map-set governance-tokens
      { holder: recipient }
      (merge current-balance {
        balance: (+ (get balance current-balance) amount),
        voting-power: (+ (get voting-power current-balance) amount),
        total-earned: (+ (get total-earned current-balance) amount),
        last-claim-block: u1
      })
    )
    (var-set total-governance-tokens (+ (var-get total-governance-tokens) amount))
    (var-set total-voting-power (+ (var-get total-voting-power) amount))
  )
)

;; =============================================================================
;; PUBLIC FUNCTIONS - PROPOSAL MANAGEMENT
;; =============================================================================

(define-public (create-proposal
  (proposal-type (string-ascii 16))
  (title (string-ascii 256))
  (description (string-ascii 1024))
  (investment-amount uint)
  (target-asset (string-ascii 128))
  (expected-return uint)
  (risk-assessment (string-ascii 256))
)
  (let (
    (new-proposal-id (increment-proposal-counter))
    (user-power (get-voting-power tx-sender))
    (required-power (/ (* (var-get total-voting-power) (var-get proposal-threshold)) u10000))
    (voting-start u1)
    (voting-end (+ u1 (var-get voting-period)))
  )
    (asserts! (var-get governance-active) ERR_UNAUTHORIZED)
    (asserts! (>= user-power required-power) ERR_INSUFFICIENT_TOKENS)
    (asserts! (> (len title) u0) ERR_INVALID_INPUT)
    (asserts! (> (len description) u0) ERR_INVALID_INPUT)
    
    ;; Create new proposal
    (map-set proposals
      { proposal-id: new-proposal-id }
      {
        proposer: tx-sender,
        proposal-type: proposal-type,
        title: title,
        description: description,
        investment-amount: investment-amount,
        target-asset: target-asset,
        expected-return: expected-return,
        risk-assessment: risk-assessment,
        creation-timestamp: u1,
        voting-start-block: voting-start,
        voting-end-block: voting-end,
        execution-block: (+ voting-end EXECUTION_DELAY),
        status: STATUS_ACTIVE,
        yes-votes: u0,
        no-votes: u0,
        abstain-votes: u0,
        total-voting-power: (var-get total-voting-power),
        quorum-reached: false,
        executed: false,
        execution-result: none
      }
    )
    
    ;; Update user stats
    (update-user-proposal-stats tx-sender false)
    
    ;; Reward proposer with governance tokens
    (mint-governance-tokens tx-sender u1000)
    
    (ok new-proposal-id)
  )
)

(define-public (cast-vote
  (proposal-id uint)
  (vote-choice (string-ascii 16))
  (rationale (optional (string-ascii 512)))
)
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_NOT_FOUND))
    (voter-power (get-voting-power tx-sender))
    (existing-vote (map-get? votes { proposal-id: proposal-id, voter: tx-sender }))
  )
    (asserts! (var-get governance-active) ERR_UNAUTHORIZED)
    (asserts! (is-none existing-vote) ERR_ALREADY_VOTED)
    (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_VOTING_CLOSED)
    (asserts! (<= u1 (get voting-end-block proposal)) ERR_VOTING_CLOSED)
    (asserts! (> voter-power u0) ERR_INSUFFICIENT_TOKENS)
    (asserts! (or (or (is-eq vote-choice VOTE_YES) (is-eq vote-choice VOTE_NO)) (is-eq vote-choice VOTE_ABSTAIN)) ERR_INVALID_INPUT)
    
    ;; Record the vote
    (map-set votes
      { proposal-id: proposal-id, voter: tx-sender }
      {
        vote-choice: vote-choice,
        voting-power: voter-power,
        timestamp: u1,
        rationale: rationale
      }
    )
    
    ;; Update proposal vote counts
    (map-set proposals
      { proposal-id: proposal-id }
      (merge proposal {
        yes-votes: (if (is-eq vote-choice VOTE_YES) 
                    (+ (get yes-votes proposal) voter-power) 
                    (get yes-votes proposal)),
        no-votes: (if (is-eq vote-choice VOTE_NO) 
                   (+ (get no-votes proposal) voter-power) 
                   (get no-votes proposal)),
        abstain-votes: (if (is-eq vote-choice VOTE_ABSTAIN) 
                        (+ (get abstain-votes proposal) voter-power) 
                        (get abstain-votes proposal))
      })
    )
    
    ;; Reward voter with governance tokens
    (mint-governance-tokens tx-sender u100)
    
    (ok voter-power)
  )
)

(define-public (execute-proposal (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) ERR_NOT_FOUND))
  )
    (asserts! (var-get governance-active) ERR_UNAUTHORIZED)
    (asserts! (>= u1 (get execution-block proposal)) ERR_VOTING_CLOSED)
    (asserts! (not (get executed proposal)) ERR_ALREADY_VOTED)
    (asserts! (is-eq (get status proposal) STATUS_ACTIVE) ERR_VOTING_CLOSED)
    
    (let (
      (proposal-passed (is-proposal-passed proposal-id))
      (quorum-reached (is-quorum-reached proposal-id))
      (new-status (if (and proposal-passed quorum-reached) STATUS_PASSED STATUS_REJECTED))
    )
      ;; Update proposal status
      (map-set proposals
        { proposal-id: proposal-id }
        (merge proposal {
          status: new-status,
          quorum-reached: quorum-reached,
          executed: true,
          execution-result: (some (if proposal-passed "Proposal executed successfully" "Proposal rejected"))
        })
      )
      
      ;; Update proposer stats if successful
      (if proposal-passed
        (update-user-proposal-stats (get proposer proposal) true)
        true
      )
      
      ;; Add to execution queue if passed
      (if proposal-passed
        (map-set execution-queue
          { proposal-id: proposal-id }
          {
            execution-timestamp: u1,
            execution-data: (get title proposal),
            executed: true,
            execution-result: (some "Queued for implementation")
          }
        )
        true
      )
      
      (ok proposal-passed)
    )
  )
)

;; =============================================================================
;; PUBLIC FUNCTIONS - DELEGATION
;; =============================================================================

(define-public (delegate-voting-power (delegate principal) (amount uint))
  (let (
    (delegator-tokens (unwrap! (map-get? governance-tokens { holder: tx-sender }) ERR_NOT_FOUND))
    (delegate-tokens (default-to {
      balance: u0,
      voting-power: u0,
      delegated-to: none,
      delegated-power: u0,
      last-claim-block: u0,
      total-earned: u0,
      locked-until: u0
    } (map-get? governance-tokens { holder: delegate })))
  )
    (asserts! (not (is-eq tx-sender delegate)) ERR_INVALID_INPUT)
    (asserts! (<= amount (get balance delegator-tokens)) ERR_INSUFFICIENT_TOKENS)
    (asserts! (> amount u0) ERR_INVALID_INPUT)
    
    ;; Update delegator's tokens
    (map-set governance-tokens
      { holder: tx-sender }
      (merge delegator-tokens {
        voting-power: (- (get voting-power delegator-tokens) amount),
        delegated-to: (some delegate)
      })
    )
    
    ;; Update delegate's voting power
    (map-set governance-tokens
      { holder: delegate }
      (merge delegate-tokens {
        delegated-power: (+ (get delegated-power delegate-tokens) amount),
        voting-power: (+ (get voting-power delegate-tokens) amount)
      })
    )
    
    ;; Record delegation
    (map-set delegations
      { delegator: tx-sender, delegate: delegate }
      {
        power-delegated: amount,
        delegation-timestamp: u1,
        is-active: true
      }
    )
    
    (ok amount)
  )
)

(define-public (revoke-delegation (delegate principal))
  (let (
    (delegation (unwrap! (map-get? delegations { delegator: tx-sender, delegate: delegate }) ERR_NOT_FOUND))
    (amount (get power-delegated delegation))
    (delegator-tokens (unwrap! (map-get? governance-tokens { holder: tx-sender }) ERR_NOT_FOUND))
    (delegate-tokens (unwrap! (map-get? governance-tokens { holder: delegate }) ERR_NOT_FOUND))
  )
    (asserts! (get is-active delegation) ERR_UNAUTHORIZED)
    
    ;; Update delegator's tokens
    (map-set governance-tokens
      { holder: tx-sender }
      (merge delegator-tokens {
        voting-power: (+ (get voting-power delegator-tokens) amount),
        delegated-to: none
      })
    )
    
    ;; Update delegate's voting power
    (map-set governance-tokens
      { holder: delegate }
      (merge delegate-tokens {
        delegated-power: (- (get delegated-power delegate-tokens) amount),
        voting-power: (- (get voting-power delegate-tokens) amount)
      })
    )
    
    ;; Deactivate delegation
    (map-set delegations
      { delegator: tx-sender, delegate: delegate }
      (merge delegation { is-active: false })
    )
    
    (ok amount)
  )
)

;; =============================================================================
;; READ-ONLY FUNCTIONS
;; =============================================================================

(define-read-only (get-proposal (proposal-id uint))
  (map-get? proposals { proposal-id: proposal-id })
)

(define-read-only (get-vote (proposal-id uint) (voter principal))
  (map-get? votes { proposal-id: proposal-id, voter: voter })
)

(define-read-only (get-governance-tokens (holder principal))
  (map-get? governance-tokens { holder: holder })
)

(define-read-only (get-user-proposals (user principal))
  (map-get? user-proposals { user: user })
)

(define-read-only (get-delegation (delegator principal) (delegate principal))
  (map-get? delegations { delegator: delegator, delegate: delegate })
)

(define-read-only (get-proposal-results (proposal-id uint))
  (let (
    (proposal (unwrap! (map-get? proposals { proposal-id: proposal-id }) (some { passed: false, quorum: false })))
  )
    (some {
      passed: (is-proposal-passed proposal-id),
      quorum: (is-quorum-reached proposal-id),
      yes-percentage: (if (> (+ (get yes-votes proposal) (get no-votes proposal)) u0)
                       (/ (* (get yes-votes proposal) u100) (+ (get yes-votes proposal) (get no-votes proposal)))
                       u0)
    })
  )
)

(define-read-only (get-total-proposals)
  (var-get proposal-counter)
)

(define-read-only (get-total-governance-tokens)
  (var-get total-governance-tokens)
)

(define-read-only (get-voting-power-stats)
  {
    total-power: (var-get total-voting-power),
    minimum-quorum: (var-get minimum-quorum),
    proposal-threshold: (var-get proposal-threshold)
  }
)

(define-read-only (is-governance-active)
  (var-get governance-active)
)

;; =============================================================================
;; ADMIN FUNCTIONS
;; =============================================================================

(define-public (pause-governance)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set governance-active false)
    (ok true)
  )
)

(define-public (resume-governance)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (var-set governance-active true)
    (ok true)
  )
)

(define-public (update-governance-parameters
  (new-quorum uint)
  (new-voting-period uint)
  (new-threshold uint)
)
  (begin
    (asserts! (is-eq tx-sender CONTRACT_OWNER) ERR_UNAUTHORIZED)
    (asserts! (<= new-quorum u5000) ERR_INVALID_INPUT) ;; Max 50%
    (asserts! (>= new-voting-period u144) ERR_INVALID_INPUT) ;; Min 1 day
    (asserts! (<= new-threshold u1000) ERR_INVALID_INPUT) ;; Max 10%
    
    (var-set minimum-quorum new-quorum)
    (var-set voting-period new-voting-period)
    (var-set proposal-threshold new-threshold)
    (ok true)
  )
)

