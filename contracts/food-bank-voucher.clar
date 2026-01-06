;; Food Bank Voucher System
;; A transparent blockchain-based food assistance token distribution platform
;; Manages voucher issuance, beneficiary registration, merchant authorization, and redemption processing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-authorized (err u101))
(define-constant err-insufficient-balance (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-beneficiary-not-found (err u104))
(define-constant err-merchant-not-authorized (err u105))
(define-constant err-already-registered (err u106))
(define-constant err-voucher-expired (err u107))
(define-constant err-exceeds-monthly-limit (err u108))
(define-constant err-beneficiary-suspended (err u109))
(define-constant err-merchant-suspended (err u110))
(define-constant err-invalid-beneficiary (err u111))

;; Data Variables
(define-data-var total-vouchers-issued uint u0)
(define-data-var total-vouchers-redeemed uint u0)
(define-data-var default-monthly-limit uint u500)
(define-data-var voucher-validity-period uint u2592000) ;; ~30 days in blocks
(define-data-var system-paused bool false)

;; Data Maps

;; Beneficiary registry with wallet address, registration block, and status
(define-map beneficiaries
  principal
  {
    registered-at: uint,
    total-received: uint,
    total-redeemed: uint,
    monthly-limit: uint,
    is-active: bool,
    category: (string-ascii 20)
  }
)

;; Voucher balances per beneficiary
(define-map voucher-balances
  principal
  {
    available: uint,
    pending: uint,
    last-updated: uint
  }
)

;; Merchant authorization and details
(define-map authorized-merchants
  principal
  {
    name: (string-ascii 50),
    authorized-at: uint,
    total-processed: uint,
    is-active: bool,
    merchant-category: (string-ascii 30)
  }
)

;; Redemption transaction history
(define-map redemption-records
  uint
  {
    beneficiary: principal,
    merchant: principal,
    amount: uint,
    redeemed-at: uint,
    description: (string-ascii 100)
  }
)

;; Issuance history tracking
(define-map issuance-records
  uint
  {
    beneficiary: principal,
    amount: uint,
    issued-at: uint,
    issued-by: principal,
    expires-at: uint,
    reason: (string-ascii 100)
  }
)

;; Administrator access control
(define-map administrators
  principal
  { is-admin: bool, added-at: uint }
)

;; Monthly allocation tracking for beneficiaries
(define-map monthly-allocations
  { beneficiary: principal, month-block: uint }
  { amount-allocated: uint }
)

;; System statistics
(define-map system-stats
  (string-ascii 20)
  uint
)

;; Private Functions

;; Check if caller is contract owner
(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

;; Check if caller is administrator
(define-private (is-administrator (user principal))
  (default-to false (get is-admin (map-get? administrators user)))
)

;; Check if system is operational
(define-private (is-system-active)
  (not (var-get system-paused))
)


;; Public Functions - Administrative

;; Initialize contract (can only be called once by owner)
(define-public (initialize)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (map-set administrators contract-owner { is-admin: true, added-at: stacks-block-height })
    (map-set system-stats "total-beneficiaries" u0)
    (map-set system-stats "total-merchants" u0)
    (map-set system-stats "total-transactions" u0)
    (ok true)
  )
)

;; Add new administrator
(define-public (add-administrator (new-admin principal))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (is-system-active) err-not-authorized)
    (map-set administrators new-admin { is-admin: true, added-at: stacks-block-height })
    (ok true)
  )
)

;; Remove administrator
(define-public (remove-administrator (admin principal))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (map-delete administrators admin)
    (ok true)
  )
)

;; Register new beneficiary
(define-public (register-beneficiary (beneficiary principal) (category (string-ascii 20)))
  (begin
    (asserts! (or (is-contract-owner) (is-administrator tx-sender)) err-not-authorized)
    (asserts! (is-system-active) err-not-authorized)
    (asserts! (is-none (map-get? beneficiaries beneficiary)) err-already-registered)
    (map-set beneficiaries beneficiary {
      registered-at: stacks-block-height,
      total-received: u0,
      total-redeemed: u0,
      monthly-limit: (var-get default-monthly-limit),
      is-active: true,
      category: category
    })
    (map-set voucher-balances beneficiary {
      available: u0,
      pending: u0,
      last-updated: stacks-block-height
    })
    (map-set system-stats "total-beneficiaries" 
      (+ (default-to u0 (map-get? system-stats "total-beneficiaries")) u1)
    )
    (ok true)
  )
)

;; Update beneficiary status
(define-public (update-beneficiary-status (beneficiary principal) (active bool))
  (let
    (
      (beneficiary-data (unwrap! (map-get? beneficiaries beneficiary) err-beneficiary-not-found))
    )
    (asserts! (or (is-contract-owner) (is-administrator tx-sender)) err-not-authorized)
    (map-set beneficiaries beneficiary
      (merge beneficiary-data { is-active: active })
    )
    (ok true)
  )
)

;; Authorize merchant
(define-public (authorize-merchant (merchant principal) (name (string-ascii 50)) (category (string-ascii 30)))
  (begin
    (asserts! (or (is-contract-owner) (is-administrator tx-sender)) err-not-authorized)
    (asserts! (is-system-active) err-not-authorized)
    (map-set authorized-merchants merchant {
      name: name,
      authorized-at: stacks-block-height,
      total-processed: u0,
      is-active: true,
      merchant-category: category
    })
    (map-set system-stats "total-merchants" 
      (+ (default-to u0 (map-get? system-stats "total-merchants")) u1)
    )
    (ok true)
  )
)

;; Update merchant status
(define-public (update-merchant-status (merchant principal) (active bool))
  (let
    (
      (merchant-data (unwrap! (map-get? authorized-merchants merchant) err-merchant-not-authorized))
    )
    (asserts! (or (is-contract-owner) (is-administrator tx-sender)) err-not-authorized)
    (map-set authorized-merchants merchant
      (merge merchant-data { is-active: active })
    )
    (ok true)
  )
)

;; Issue vouchers to beneficiary
(define-public (issue-vouchers (beneficiary principal) (amount uint) (reason (string-ascii 100)))
  (let
    (
      (beneficiary-data (unwrap! (map-get? beneficiaries beneficiary) err-beneficiary-not-found))
      (balance-data (unwrap! (map-get? voucher-balances beneficiary) err-beneficiary-not-found))
      (current-issued (var-get total-vouchers-issued))
      (new-total-received (+ (get total-received beneficiary-data) amount))
    )
    (asserts! (or (is-contract-owner) (is-administrator tx-sender)) err-not-authorized)
    (asserts! (is-system-active) err-not-authorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (get is-active beneficiary-data) err-beneficiary-suspended)
    
    ;; Update beneficiary data
    (map-set beneficiaries beneficiary
      (merge beneficiary-data {
        total-received: new-total-received
      })
    )
    
    ;; Update balance
    (map-set voucher-balances beneficiary
      (merge balance-data {
        available: (+ (get available balance-data) amount),
        last-updated: stacks-block-height
      })
    )
    
    ;; Record issuance
    (map-set issuance-records current-issued {
      beneficiary: beneficiary,
      amount: amount,
      issued-at: stacks-block-height,
      issued-by: tx-sender,
      expires-at: (+ stacks-block-height (var-get voucher-validity-period)),
      reason: reason
    })
    
    ;; Update totals
    (var-set total-vouchers-issued (+ current-issued u1))
    
    (ok true)
  )
)

;; Redeem vouchers by merchant
(define-public (redeem-vouchers (beneficiary principal) (amount uint) (description (string-ascii 100)))
  (let
    (
      (beneficiary-data (unwrap! (map-get? beneficiaries beneficiary) err-beneficiary-not-found))
      (merchant-data (unwrap! (map-get? authorized-merchants tx-sender) err-merchant-not-authorized))
      (balance-data (unwrap! (map-get? voucher-balances beneficiary) err-beneficiary-not-found))
      (current-redeemed (var-get total-vouchers-redeemed))
    )
    (asserts! (is-system-active) err-not-authorized)
    (asserts! (> amount u0) err-invalid-amount)
    (asserts! (get is-active merchant-data) err-merchant-suspended)
    (asserts! (get is-active beneficiary-data) err-beneficiary-suspended)
    (asserts! (>= (get available balance-data) amount) err-insufficient-balance)
    
    ;; Update beneficiary totals
    (map-set beneficiaries beneficiary
      (merge beneficiary-data {
        total-redeemed: (+ (get total-redeemed beneficiary-data) amount)
      })
    )
    
    ;; Update balance
    (map-set voucher-balances beneficiary
      (merge balance-data {
        available: (- (get available balance-data) amount),
        last-updated: stacks-block-height
      })
    )
    
    ;; Update merchant stats
    (map-set authorized-merchants tx-sender
      (merge merchant-data {
        total-processed: (+ (get total-processed merchant-data) amount)
      })
    )
    
    ;; Record redemption
    (map-set redemption-records current-redeemed {
      beneficiary: beneficiary,
      merchant: tx-sender,
      amount: amount,
      redeemed-at: stacks-block-height,
      description: description
    })
    
    ;; Update totals
    (var-set total-vouchers-redeemed (+ current-redeemed u1))
    (map-set system-stats "total-transactions" 
      (+ (default-to u0 (map-get? system-stats "total-transactions")) u1)
    )
    
    (ok true)
  )
)

;; Set monthly limit for beneficiary
(define-public (set-beneficiary-monthly-limit (beneficiary principal) (new-limit uint))
  (let
    (
      (beneficiary-data (unwrap! (map-get? beneficiaries beneficiary) err-beneficiary-not-found))
    )
    (asserts! (or (is-contract-owner) (is-administrator tx-sender)) err-not-authorized)
    (map-set beneficiaries beneficiary
      (merge beneficiary-data { monthly-limit: new-limit })
    )
    (ok true)
  )
)

;; Set default monthly limit
(define-public (set-default-monthly-limit (new-limit uint))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set default-monthly-limit new-limit)
    (ok true)
  )
)

;; Set voucher validity period
(define-public (set-validity-period (new-period uint))
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set voucher-validity-period new-period)
    (ok true)
  )
)

;; Pause system
(define-public (pause-system)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set system-paused true)
    (ok true)
  )
)

;; Resume system
(define-public (resume-system)
  (begin
    (asserts! (is-contract-owner) err-owner-only)
    (var-set system-paused false)
    (ok true)
  )
)

;; Read-only Functions

;; Get beneficiary details
(define-read-only (get-beneficiary-info (beneficiary principal))
  (map-get? beneficiaries beneficiary)
)

;; Get voucher balance
(define-read-only (get-voucher-balance (beneficiary principal))
  (map-get? voucher-balances beneficiary)
)

;; Get merchant info
(define-read-only (get-merchant-info (merchant principal))
  (map-get? authorized-merchants merchant)
)

;; Get redemption record
(define-read-only (get-redemption-record (record-id uint))
  (map-get? redemption-records record-id)
)

;; Get issuance record
(define-read-only (get-issuance-record (record-id uint))
  (map-get? issuance-records record-id)
)

;; Get total vouchers issued
(define-read-only (get-total-issued)
  (var-get total-vouchers-issued)
)

;; Get total vouchers redeemed
(define-read-only (get-total-redeemed)
  (var-get total-vouchers-redeemed)
)

;; Get system statistics
(define-read-only (get-system-stat (stat-name (string-ascii 20)))
  (map-get? system-stats stat-name)
)

;; Check if user is admin
(define-read-only (check-admin (user principal))
  (is-administrator user)
)

;; Get system status
(define-read-only (get-system-status)
  {
    is-paused: (var-get system-paused),
    total-issued: (var-get total-vouchers-issued),
    total-redeemed: (var-get total-vouchers-redeemed),
    default-limit: (var-get default-monthly-limit),
    validity-period: (var-get voucher-validity-period)
  }
)

;; Get available balance for beneficiary
(define-read-only (get-available-balance (beneficiary principal))
  (ok (get available (default-to { available: u0, pending: u0, last-updated: u0 } 
    (map-get? voucher-balances beneficiary))))
)

