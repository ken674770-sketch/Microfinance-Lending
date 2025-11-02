;; Repayment Tracker Contract
;; Track installments, distribute to lenders, handle defaults

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-amount (err u203))
(define-constant err-payment-not-due (err u204))
(define-constant err-loan-completed (err u205))
(define-constant err-loan-defaulted (err u206))
(define-constant err-insufficient-payment (err u207))
(define-constant err-already-processed (err u208))

;; Data Variables
(define-data-var payment-nonce uint u0)
(define-data-var late-fee-percentage uint u500) ;; 5% late fee
(define-data-var grace-period uint u144) ;; ~1 day in blocks

;; Payment Status
(define-constant payment-pending u0)
(define-constant payment-completed u1)
(define-constant payment-late u2)
(define-constant payment-defaulted u3)

;; Data Maps
(define-map loan-repayments
  { loan-id: uint }
  {
    total-repaid: uint,
    total-expected: uint,
    remaining-balance: uint,
    last-payment-date: uint,
    next-payment-due: uint,
    payments-completed: uint,
    total-payments: uint,
    is-defaulted: bool,
    is-completed: bool
  }
)

(define-map payment-history
  { payment-id: uint }
  {
    loan-id: uint,
    borrower: principal,
    amount: uint,
    payment-date: uint,
    payment-number: uint,
    status: uint,
    late-fee: uint
  }
)

(define-map lender-distributions
  { loan-id: uint, lender: principal }
  {
    total-received: uint,
    last-distribution: uint,
    share-percentage: uint,
    pending-amount: uint
  }
)

(define-map installment-schedule
  { loan-id: uint, installment-number: uint }
  {
    due-date: uint,
    amount: uint,
    principal-portion: uint,
    interest-portion: uint,
    is-paid: bool,
    paid-date: uint
  }
)

(define-map default-records
  { loan-id: uint }
  {
    defaulted-date: uint,
    outstanding-amount: uint,
    missed-payments: uint,
    recovery-attempts: uint,
    is-resolved: bool
  }
)

;; Private Functions
(define-private (increment-payment-nonce)
  (let ((current (var-get payment-nonce)))
    (var-set payment-nonce (+ current u1))
    current
  )
)

(define-private (calculate-late-fee (amount uint))
  (/ (* amount (var-get late-fee-percentage)) u10000)
)

(define-private (is-payment-late (due-date uint))
  (> stacks-block-height (+ due-date (var-get grace-period)))
)

(define-private (get-repayment-info (loan-id uint))
  (default-to
    {
      total-repaid: u0,
      total-expected: u0,
      remaining-balance: u0,
      last-payment-date: u0,
      next-payment-due: u0,
      payments-completed: u0,
      total-payments: u0,
      is-defaulted: false,
      is-completed: false
    }
    (map-get? loan-repayments { loan-id: loan-id })
  )
)

;; Read-only Functions
(define-read-only (get-loan-repayment (loan-id uint))
  (map-get? loan-repayments { loan-id: loan-id })
)

(define-read-only (get-payment-info (payment-id uint))
  (map-get? payment-history { payment-id: payment-id })
)

(define-read-only (get-lender-distribution (loan-id uint) (lender principal))
  (map-get? lender-distributions { loan-id: loan-id, lender: lender })
)

(define-read-only (get-installment-info (loan-id uint) (installment-number uint))
  (map-get? installment-schedule { loan-id: loan-id, installment-number: installment-number })
)

(define-read-only (get-default-record (loan-id uint))
  (map-get? default-records { loan-id: loan-id })
)

(define-read-only (is-loan-current (loan-id uint))
  (let ((repayment (get-repayment-info loan-id)))
    (and
      (not (get is-defaulted repayment))
      (not (get is-completed repayment))
      (<= stacks-block-height (+ (get next-payment-due repayment) (var-get grace-period)))
    )
  )
)

(define-read-only (get-payment-count)
  (var-get payment-nonce)
)

;; Public Functions
(define-public (initialize-repayment
    (loan-id uint)
    (total-amount uint)
    (total-payments uint)
    (first-payment-due uint)
  )
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (is-none (get-loan-repayment loan-id)) err-already-processed)
    
    (map-set loan-repayments
      { loan-id: loan-id }
      {
        total-repaid: u0,
        total-expected: total-amount,
        remaining-balance: total-amount,
        last-payment-date: u0,
        next-payment-due: first-payment-due,
        payments-completed: u0,
        total-payments: total-payments,
        is-defaulted: false,
        is-completed: false
      }
    )
    
    (ok true)
  )
)

(define-public (make-payment (loan-id uint) (amount uint))
  (let
    (
      (borrower tx-sender)
      (repayment (unwrap! (get-loan-repayment loan-id) err-not-found))
      (payment-id (increment-payment-nonce))
      (is-late (is-payment-late (get next-payment-due repayment)))
      (late-fee (if is-late (calculate-late-fee amount) u0))
      (total-payment (+ amount late-fee))
    )
    (asserts! (not (get is-completed repayment)) err-loan-completed)
    (asserts! (not (get is-defaulted repayment)) err-loan-defaulted)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Transfer payment to contract
    (try! (stx-transfer? total-payment tx-sender (as-contract tx-sender)))
    
    ;; Record payment
    (map-set payment-history
      { payment-id: payment-id }
      {
        loan-id: loan-id,
        borrower: borrower,
        amount: amount,
        payment-date: stacks-block-height,
        payment-number: (+ (get payments-completed repayment) u1),
        status: (if is-late payment-late payment-completed),
        late-fee: late-fee
      }
    )
    
    ;; Update repayment status
    (let
      (
        (new-total-repaid (+ (get total-repaid repayment) amount))
        (new-payments-completed (+ (get payments-completed repayment) u1))
        (is-final-payment (is-eq new-payments-completed (get total-payments repayment)))
      )
      (map-set loan-repayments
        { loan-id: loan-id }
        (merge repayment {
          total-repaid: new-total-repaid,
          remaining-balance: (- (get total-expected repayment) new-total-repaid),
          last-payment-date: stacks-block-height,
          next-payment-due: (if is-final-payment u0 (+ (get next-payment-due repayment) u4320)), ;; ~30 days
          payments-completed: new-payments-completed,
          is-completed: is-final-payment
        })
      )
    )
    
    (ok payment-id)
  )
)

(define-public (distribute-to-lender
    (loan-id uint)
    (lender principal)
    (amount uint)
    (share-percentage uint)
  )
  (let
    (
      (distribution (default-to
        { total-received: u0, last-distribution: u0, share-percentage: share-percentage, pending-amount: u0 }
        (map-get? lender-distributions { loan-id: loan-id, lender: lender })
      ))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (> amount u0) err-invalid-amount)
    
    ;; Transfer to lender
    (try! (as-contract (stx-transfer? amount tx-sender lender)))
    
    ;; Update distribution record
    (map-set lender-distributions
      { loan-id: loan-id, lender: lender }
      (merge distribution {
        total-received: (+ (get total-received distribution) amount),
        last-distribution: stacks-block-height
      })
    )
    
    (ok true)
  )
)

(define-public (mark-as-default (loan-id uint))
  (let
    (
      (repayment (unwrap! (get-loan-repayment loan-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get is-completed repayment)) err-loan-completed)
    (asserts! (not (get is-defaulted repayment)) err-already-processed)
    (asserts! (is-payment-late (get next-payment-due repayment)) err-payment-not-due)
    
    ;; Update repayment status
    (map-set loan-repayments
      { loan-id: loan-id }
      (merge repayment { is-defaulted: true })
    )
    
    ;; Create default record
    (map-set default-records
      { loan-id: loan-id }
      {
        defaulted-date: stacks-block-height,
        outstanding-amount: (get remaining-balance repayment),
        missed-payments: (- (get total-payments repayment) (get payments-completed repayment)),
        recovery-attempts: u0,
        is-resolved: false
      }
    )
    
    (ok true)
  )
)

(define-public (record-recovery-attempt (loan-id uint))
  (let
    (
      (default-record (unwrap! (get-default-record loan-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (not (get is-resolved default-record)) err-already-processed)
    
    (map-set default-records
      { loan-id: loan-id }
      (merge default-record {
        recovery-attempts: (+ (get recovery-attempts default-record) u1)
      })
    )
    
    (ok true)
  )
)

(define-public (resolve-default (loan-id uint) (settlement-amount uint))
  (let
    (
      (repayment (unwrap! (get-loan-repayment loan-id) err-not-found))
      (default-record (unwrap! (get-default-record loan-id) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (get is-defaulted repayment) err-not-found)
    (asserts! (not (get is-resolved default-record)) err-already-processed)
    
    ;; Mark default as resolved
    (map-set default-records
      { loan-id: loan-id }
      (merge default-record { is-resolved: true })
    )
    
    ;; Update repayment
    (map-set loan-repayments
      { loan-id: loan-id }
      (merge repayment {
        total-repaid: (+ (get total-repaid repayment) settlement-amount),
        remaining-balance: (- (get remaining-balance repayment) settlement-amount),
        is-completed: true
      })
    )
    
    (ok true)
  )
)

(define-public (set-late-fee-percentage (new-percentage uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-percentage u2000) err-invalid-amount) ;; Max 20%
    (var-set late-fee-percentage new-percentage)
    (ok true)
  )
)

(define-public (set-grace-period (new-period uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set grace-period new-period)
    (ok true)
  )
)

;; title: repayment-tracker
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

