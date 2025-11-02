;; Loan Pool Contract
;; Pool lender funds, assess borrower risk, set terms

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-loan-not-active (err u105))
(define-constant err-already-funded (err u106))
(define-constant err-invalid-risk (err u107))
(define-constant err-pool-not-ready (err u108))

;; Data Variables
(define-data-var loan-nonce uint u0)
(define-data-var total-pool-balance uint u0)
(define-data-var platform-fee-rate uint u200) ;; 2% in basis points

;; Loan Status
(define-constant status-pending u0)
(define-constant status-funding u1)
(define-constant status-active u2)
(define-constant status-completed u3)
(define-constant status-defaulted u4)
(define-constant status-cancelled u5)

;; Risk Levels
(define-constant risk-low u1)
(define-constant risk-medium u2)
(define-constant risk-high u3)

;; Data Maps
(define-map loans
  { loan-id: uint }
  {
    borrower: principal,
    amount: uint,
    interest-rate: uint,
    duration: uint,
    risk-level: uint,
    status: uint,
    funded-amount: uint,
    created-at: uint,
    funded-at: uint,
    total-lenders: uint
  }
)

(define-map lender-contributions
  { loan-id: uint, lender: principal }
  {
    amount: uint,
    contributed-at: uint,
    share-percentage: uint
  }
)

(define-map pool-deposits
  { lender: principal }
  {
    total-deposited: uint,
    available-balance: uint,
    total-loans: uint,
    total-earned: uint
  }
)

(define-map borrower-profiles
  { borrower: principal }
  {
    total-loans: uint,
    active-loans: uint,
    completed-loans: uint,
    defaulted-loans: uint,
    credit-score: uint
  }
)

(define-map loan-terms
  { loan-id: uint }
  {
    installments: uint,
    installment-amount: uint,
    next-payment-due: uint,
    payments-made: uint
  }
)

;; Private Functions
(define-private (increment-loan-nonce)
  (let ((current (var-get loan-nonce)))
    (var-set loan-nonce (+ current u1))
    current
  )
)

(define-private (calculate-interest (principal-amount uint) (rate uint) (duration uint))
  (/ (* (* principal-amount rate) duration) u36500) ;; Annual rate / 365 * 100
)

(define-private (get-lender-deposit (lender principal))
  (default-to 
    { total-deposited: u0, available-balance: u0, total-loans: u0, total-earned: u0 }
    (map-get? pool-deposits { lender: lender })
  )
)

(define-private (get-borrower-profile (borrower principal))
  (default-to
    { total-loans: u0, active-loans: u0, completed-loans: u0, defaulted-loans: u0, credit-score: u100 }
    (map-get? borrower-profiles { borrower: borrower })
  )
)

;; Read-only Functions
(define-read-only (get-loan (loan-id uint))
  (map-get? loans { loan-id: loan-id })
)

(define-read-only (get-lender-contribution (loan-id uint) (lender principal))
  (map-get? lender-contributions { loan-id: loan-id, lender: lender })
)

(define-read-only (get-pool-deposit (lender principal))
  (map-get? pool-deposits { lender: lender })
)

(define-read-only (get-borrower-info (borrower principal))
  (map-get? borrower-profiles { borrower: borrower })
)

(define-read-only (get-loan-terms (loan-id uint))
  (map-get? loan-terms { loan-id: loan-id })
)

(define-read-only (get-total-pool-balance)
  (var-get total-pool-balance)
)

(define-read-only (get-loan-count)
  (var-get loan-nonce)
)

(define-read-only (is-loan-fully-funded (loan-id uint))
  (match (get-loan loan-id)
    loan (is-eq (get funded-amount loan) (get amount loan))
    false
  )
)

;; Public Functions
(define-public (deposit-to-pool (amount uint))
  (let
    (
      (lender tx-sender)
      (current-deposit (get-lender-deposit lender))
    )
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Transfer funds to contract
    (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
    
    ;; Update lender deposit record
    (map-set pool-deposits
      { lender: lender }
      {
        total-deposited: (+ (get total-deposited current-deposit) amount),
        available-balance: (+ (get available-balance current-deposit) amount),
        total-loans: (get total-loans current-deposit),
        total-earned: (get total-earned current-deposit)
      }
    )
    
    ;; Update total pool balance
    (var-set total-pool-balance (+ (var-get total-pool-balance) amount))
    
    (ok true)
  )
)

(define-public (request-loan
    (amount uint)
    (interest-rate uint)
    (duration uint)
    (installments uint)
  )
  (let
    (
      (loan-id (increment-loan-nonce))
      (borrower tx-sender)
      (profile (get-borrower-profile borrower))
      (risk-level (if (<= (get credit-score profile) u50) risk-high
                   (if (<= (get credit-score profile) u75) risk-medium risk-low)))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> interest-rate u0) err-invalid-amount)
    (asserts! (> duration u0) err-invalid-amount)
    (asserts! (> installments u0) err-invalid-amount)
    
    ;; Create loan record
    (map-set loans
      { loan-id: loan-id }
      {
        borrower: borrower,
        amount: amount,
        interest-rate: interest-rate,
        duration: duration,
        risk-level: risk-level,
        status: status-funding,
        funded-amount: u0,
        created-at: stacks-block-height,
        funded-at: u0,
        total-lenders: u0
      }
    )
    
    ;; Calculate and set loan terms
    (let ((installment-amt (/ (+ amount (calculate-interest amount interest-rate duration)) installments)))
      (map-set loan-terms
        { loan-id: loan-id }
        {
          installments: installments,
          installment-amount: installment-amt,
          next-payment-due: (+ stacks-block-height duration),
          payments-made: u0
        }
      )
    )
    
    ;; Update borrower profile
    (map-set borrower-profiles
      { borrower: borrower }
      (merge profile { total-loans: (+ (get total-loans profile) u1) })
    )
    
    (ok loan-id)
  )
)

(define-public (fund-loan (loan-id uint) (amount uint))
  (let
    (
      (lender tx-sender)
      (loan (unwrap! (get-loan loan-id) err-not-found))
      (lender-deposit (get-lender-deposit lender))
      (remaining-amount (- (get amount loan) (get funded-amount loan)))
      (contribution-amount (if (> amount remaining-amount) remaining-amount amount))
    )
    (asserts! (is-eq (get status loan) status-funding) err-loan-not-active)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get available-balance lender-deposit) contribution-amount) err-insufficient-funds)
    
    ;; Update lender contribution
    (map-set lender-contributions
      { loan-id: loan-id, lender: lender }
      {
        amount: contribution-amount,
        contributed-at: stacks-block-height,
        share-percentage: (/ (* contribution-amount u10000) (get amount loan))
      }
    )
    
    ;; Update lender deposit
    (map-set pool-deposits
      { lender: lender }
      (merge lender-deposit {
        available-balance: (- (get available-balance lender-deposit) contribution-amount),
        total-loans: (+ (get total-loans lender-deposit) u1)
      })
    )
    
    ;; Update loan funded amount
    (let ((new-funded-amount (+ (get funded-amount loan) contribution-amount)))
      (map-set loans
        { loan-id: loan-id }
        (merge loan {
          funded-amount: new-funded-amount,
          total-lenders: (+ (get total-lenders loan) u1),
          status: (if (is-eq new-funded-amount (get amount loan)) status-active status-funding),
          funded-at: (if (is-eq new-funded-amount (get amount loan)) stacks-block-height u0)
        })
      )
    )
    
    (ok contribution-amount)
  )
)

(define-public (disburse-loan (loan-id uint))
  (let
    (
      (loan (unwrap! (get-loan loan-id) err-not-found))
    )
    (asserts! (is-eq (get status loan) status-active) err-loan-not-active)
    (asserts! (is-eq (get funded-amount loan) (get amount loan)) err-pool-not-ready)
    
    ;; Transfer funds to borrower
    (try! (as-contract (stx-transfer? (get amount loan) tx-sender (get borrower loan))))
    
    ;; Update borrower profile
    (let ((profile (get-borrower-profile (get borrower loan))))
      (map-set borrower-profiles
        { borrower: (get borrower loan) }
        (merge profile { active-loans: (+ (get active-loans profile) u1) })
      )
    )
    
    (ok true)
  )
)

(define-public (withdraw-from-pool (amount uint))
  (let
    (
      (lender tx-sender)
      (deposit (unwrap! (get-pool-deposit lender) err-not-found))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (>= (get available-balance deposit) amount) err-insufficient-funds)
    
    ;; Transfer funds to lender
    (try! (as-contract (stx-transfer? amount tx-sender lender)))
    
    ;; Update deposit record
    (map-set pool-deposits
      { lender: lender }
      (merge deposit { available-balance: (- (get available-balance deposit) amount) })
    )
    
    ;; Update total pool balance
    (var-set total-pool-balance (- (var-get total-pool-balance) amount))
    
    (ok true)
  )
)

(define-public (update-credit-score (borrower principal) (new-score uint))
  (let
    (
      (profile (get-borrower-profile borrower))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-score u100) err-invalid-amount)
    
    (map-set borrower-profiles
      { borrower: borrower }
      (merge profile { credit-score: new-score })
    )
    
    (ok true)
  )
)

;; title: loan-pool
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

