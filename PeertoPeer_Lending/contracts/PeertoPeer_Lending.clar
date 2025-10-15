;; Peer-to-Peer Lending Smart Contract
;; A decentralized lending platform without block-height or get-block-info dependency

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-loan-not-active (err u105))
(define-constant err-loan-already-funded (err u106))
(define-constant err-invalid-amount (err u107))
(define-constant err-loan-not-due (err u108))
(define-constant err-already-repaid (err u109))
(define-constant err-invalid-duration (err u110))
(define-constant err-invalid-timestamp (err u111))

;; Data Variables
(define-data-var loan-nonce uint u0)
(define-data-var platform-fee-percentage uint u200) ;; 2% (200 basis points)

;; Loan Status
(define-constant status-pending u1)
(define-constant status-funded u2)
(define-constant status-repaid u3)
(define-constant status-defaulted u4)
(define-constant status-cancelled u5)

;; Data Maps
(define-map loans
  uint
  {
    borrower: principal,
    lender: (optional principal),
    amount: uint,
    interest-rate: uint, ;; basis points (e.g., 1000 = 10%)
    duration: uint, ;; duration in seconds
    created-at: uint, ;; timestamp provided by user
    funded-at: (optional uint), ;; timestamp
    due-date: (optional uint), ;; timestamp
    status: uint,
    repaid-amount: uint
  }
)

(define-map user-loans
  principal
  (list 100 uint)
)

(define-map user-lendings
  principal
  (list 100 uint)
)

(define-map borrower-reputation
  principal
  {
    total-loans: uint,
    successful-repayments: uint,
    defaults: uint
  }
)

;; Read-only functions
(define-read-only (get-loan (loan-id uint))
  (map-get? loans loan-id)
)

(define-read-only (get-user-loans (user principal))
  (default-to (list) (map-get? user-loans user))
)

(define-read-only (get-user-lendings (user principal))
  (default-to (list) (map-get? user-lendings user))
)

(define-read-only (get-borrower-reputation (borrower principal))
  (default-to 
    {total-loans: u0, successful-repayments: u0, defaults: u0}
    (map-get? borrower-reputation borrower)
  )
)

(define-read-only (calculate-total-repayment (amount uint) (interest-rate uint))
  (let
    (
      (interest (/ (* amount interest-rate) u10000))
    )
    (+ amount interest)
  )
)

(define-read-only (get-platform-fee-percentage)
  (var-get platform-fee-percentage)
)

(define-read-only (calculate-platform-fee (amount uint))
  (/ (* amount (var-get platform-fee-percentage)) u10000)
)

(define-read-only (is-loan-overdue (loan-id uint) (current-timestamp uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) (err u0)))
      (due-date (unwrap! (get due-date loan) (err u0)))
    )
    (ok (>= current-timestamp due-date))
  )
)

;; Public functions

;; Create a loan request
(define-public (create-loan-request (amount uint) (interest-rate uint) (duration uint) (current-timestamp uint))
  (let
    (
      (loan-id (+ (var-get loan-nonce) u1))
    )
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (> duration u0) err-invalid-duration)
    (asserts! (> current-timestamp u0) err-invalid-timestamp)
    
    (map-set loans loan-id
      {
        borrower: tx-sender,
        lender: none,
        amount: amount,
        interest-rate: interest-rate,
        duration: duration,
        created-at: current-timestamp,
        funded-at: none,
        due-date: none,
        status: status-pending,
        repaid-amount: u0
      }
    )
    
    ;; Update user loans list
    (map-set user-loans tx-sender
      (unwrap! (as-max-len? (append (get-user-loans tx-sender) loan-id) u100) err-not-found)
    )
    
    (var-set loan-nonce loan-id)
    (ok loan-id)
  )
)

;; Fund a loan
(define-public (fund-loan (loan-id uint) (current-timestamp uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (amount (get amount loan))
      (platform-fee (calculate-platform-fee amount))
      (total-payment (+ amount platform-fee))
      (due-date (+ current-timestamp (get duration loan)))
    )
    (asserts! (is-eq (get status loan) status-pending) err-loan-already-funded)
    (asserts! (not (is-eq tx-sender (get borrower loan))) err-unauthorized)
    (asserts! (> current-timestamp u0) err-invalid-timestamp)
    
    ;; Transfer funds from lender to borrower
    (try! (stx-transfer? amount tx-sender (get borrower loan)))
    
    ;; Transfer platform fee to contract owner
    (try! (stx-transfer? platform-fee tx-sender contract-owner))
    
    ;; Update loan
    (map-set loans loan-id
      (merge loan {
        lender: (some tx-sender),
        funded-at: (some current-timestamp),
        due-date: (some due-date),
        status: status-funded
      })
    )
    
    ;; Update lender's lending list
    (map-set user-lendings tx-sender
      (unwrap! (as-max-len? (append (get-user-lendings tx-sender) loan-id) u100) err-not-found)
    )
    
    (ok true)
  )
)

;; Repay loan
(define-public (repay-loan (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (lender (unwrap! (get lender loan) err-loan-not-active))
      (repayment-amount (calculate-total-repayment (get amount loan) (get interest-rate loan)))
    )
    (asserts! (is-eq tx-sender (get borrower loan)) err-unauthorized)
    (asserts! (is-eq (get status loan) status-funded) err-loan-not-active)
    (asserts! (is-eq (get repaid-amount loan) u0) err-already-repaid)
    
    ;; Transfer repayment to lender
    (try! (stx-transfer? repayment-amount tx-sender lender))
    
    ;; Update loan status
    (map-set loans loan-id
      (merge loan {
        status: status-repaid,
        repaid-amount: repayment-amount
      })
    )
    
    ;; Update borrower reputation
    (let
      (
        (reputation (get-borrower-reputation tx-sender))
      )
      (map-set borrower-reputation tx-sender
        {
          total-loans: (+ (get total-loans reputation) u1),
          successful-repayments: (+ (get successful-repayments reputation) u1),
          defaults: (get defaults reputation)
        }
      )
    )
    
    (ok true)
  )
)

;; Cancel loan request (only if not funded)
(define-public (cancel-loan-request (loan-id uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
    )
    (asserts! (is-eq tx-sender (get borrower loan)) err-unauthorized)
    (asserts! (is-eq (get status loan) status-pending) err-loan-already-funded)
    
    (map-set loans loan-id
      (merge loan {status: status-cancelled})
    )
    
    (ok true)
  )
)

;; Mark loan as defaulted (can be called by lender after due date)
(define-public (mark-as-defaulted (loan-id uint) (current-timestamp uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (lender (unwrap! (get lender loan) err-loan-not-active))
      (due-date (unwrap! (get due-date loan) err-loan-not-active))
    )
    (asserts! (is-eq tx-sender lender) err-unauthorized)
    (asserts! (is-eq (get status loan) status-funded) err-loan-not-active)
    (asserts! (>= current-timestamp due-date) err-loan-not-due)
    (asserts! (is-eq (get repaid-amount loan) u0) err-already-repaid)
    (asserts! (> current-timestamp u0) err-invalid-timestamp)
    
    ;; Update loan status
    (map-set loans loan-id
      (merge loan {status: status-defaulted})
    )
    
    ;; Update borrower reputation
    (let
      (
        (reputation (get-borrower-reputation (get borrower loan)))
      )
      (map-set borrower-reputation (get borrower loan)
        {
          total-loans: (+ (get total-loans reputation) u1),
          successful-repayments: (get successful-repayments reputation),
          defaults: (+ (get defaults reputation) u1)
        }
      )
    )
    
    (ok true)
  )
)

;; Partial repayment function
(define-public (make-partial-repayment (loan-id uint) (amount uint))
  (let
    (
      (loan (unwrap! (map-get? loans loan-id) err-not-found))
      (lender (unwrap! (get lender loan) err-loan-not-active))
      (total-due (calculate-total-repayment (get amount loan) (get interest-rate loan)))
      (already-repaid (get repaid-amount loan))
      (remaining (- total-due already-repaid))
    )
    (asserts! (is-eq tx-sender (get borrower loan)) err-unauthorized)
    (asserts! (is-eq (get status loan) status-funded) err-loan-not-active)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (<= amount remaining) err-invalid-amount)
    
    ;; Transfer partial payment to lender
    (try! (stx-transfer? amount tx-sender lender))
    
    ;; Update repaid amount
    (let
      (
        (new-repaid-amount (+ already-repaid amount))
      )
      (map-set loans loan-id
        (merge loan {
          repaid-amount: new-repaid-amount,
          status: (if (>= new-repaid-amount total-due) status-repaid status-funded)
        })
      )
      
      ;; Update reputation if fully repaid
      (if (>= new-repaid-amount total-due)
        (let
          (
            (reputation (get-borrower-reputation tx-sender))
          )
          (map-set borrower-reputation tx-sender
            {
              total-loans: (+ (get total-loans reputation) u1),
              successful-repayments: (+ (get successful-repayments reputation) u1),
              defaults: (get defaults reputation)
            }
          )
          (ok true)
        )
        (ok true)
      )
    )
  )
)

;; Admin function to update platform fee
(define-public (set-platform-fee (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (asserts! (<= new-fee u1000) err-invalid-amount) ;; Max 10%
    (var-set platform-fee-percentage new-fee)
    (ok true)
  )
)