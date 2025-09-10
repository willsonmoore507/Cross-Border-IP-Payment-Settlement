;; Cross-Border IP Payment Settlement Contract
;; Handles licensing payments, escrow, and dispute resolution for intellectual property

;; Error codes
(define-constant ERR-UNAUTHORIZED (err u100))
(define-constant ERR-INVALID-AMOUNT (err u101))
(define-constant ERR-PAYMENT-NOT-FOUND (err u102))
(define-constant ERR-PAYMENT-ALREADY-RELEASED (err u103))
(define-constant ERR-PAYMENT-ALREADY-DISPUTED (err u104))
(define-constant ERR-INVALID-STATUS (err u105))
(define-constant ERR-INSUFFICIENT-BALANCE (err u106))
(define-constant ERR-DISPUTE-EXPIRED (err u107))

;; Contract owner
(define-constant CONTRACT-OWNER tx-sender)

;; Payment statuses
(define-constant STATUS-PENDING u0)
(define-constant STATUS-RELEASED u1)
(define-constant STATUS-DISPUTED u2)
(define-constant STATUS-CANCELLED u3)

;; Dispute resolution timeout (in manual time units)
(define-constant DISPUTE-TIMEOUT u86400) ;; 24 hours in seconds

;; Data variables
(define-data-var next-payment-id uint u1)
(define-data-var current-timestamp uint u0)

;; Data structures
(define-map payments
    { payment-id: uint }
    {
        licensor: principal,
        licensee: principal,
        amount: uint,
        ip-asset-id: (string-ascii 64),
        license-terms-hash: (buff 32),
        status: uint,
        created-at: uint,
        dispute-deadline: uint,
        arbitrator: (optional principal)
    }
)

(define-map arbitrators principal bool)

;; Helper functions
(define-private (get-next-payment-id)
    (let ((current-id (var-get next-payment-id)))
        (var-set next-payment-id (+ current-id u1))
        current-id
    )
)

(define-private (get-current-time)
    (var-get current-timestamp)
)

;; Admin functions
(define-public (update-timestamp (new-timestamp uint))
    (begin
        (var-set current-timestamp new-timestamp)
        (ok true)
    )
)

(define-public (add-arbitrator (arbitrator principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (map-set arbitrators arbitrator true)
        (ok true)
    )
)

(define-public (remove-arbitrator (arbitrator principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        (map-delete arbitrators arbitrator)
        (ok true)
    )
)

;; Core payment functions
(define-public (create-payment 
    (licensor principal)
    (amount uint)
    (ip-asset-id (string-ascii 64))
    (license-terms-hash (buff 32)))
    (let
        (
            (payment-id (get-next-payment-id))
            (licensee tx-sender)
            (current-time (get-current-time))
        )
        (asserts! (> amount u0) ERR-INVALID-AMOUNT)
        
        ;; Transfer STX to contract as escrow
        (try! (stx-transfer? amount licensee (as-contract tx-sender)))
        
        ;; Create payment record
        (map-set payments
            { payment-id: payment-id }
            {
                licensor: licensor,
                licensee: licensee,
                amount: amount,
                ip-asset-id: ip-asset-id,
                license-terms-hash: license-terms-hash,
                status: STATUS-PENDING,
                created-at: current-time,
                dispute-deadline: u0,
                arbitrator: none
            }
        )
        
        (print {
            event: "payment-created",
            payment-id: payment-id,
            licensor: licensor,
            licensee: licensee,
            amount: amount,
            ip-asset-id: ip-asset-id,
            created-at: current-time
        })
        
        (ok payment-id)
    )
)

(define-public (release-payment (payment-id uint))
    (let
        (
            (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
            (licensor (get licensor payment-data))
            (licensee (get licensee payment-data))
            (amount (get amount payment-data))
            (status (get status payment-data))
        )
        
        ;; Only licensee can release payment initially
        (asserts! (is-eq tx-sender licensee) ERR-UNAUTHORIZED)
        (asserts! (is-eq status STATUS-PENDING) ERR-INVALID-STATUS)
        
        ;; Update payment status
        (map-set payments
            { payment-id: payment-id }
            (merge payment-data { status: STATUS-RELEASED })
        )
        
        ;; Transfer funds to licensor
        (try! (as-contract (stx-transfer? amount tx-sender licensor)))
        
        (print {
            event: "payment-released",
            payment-id: payment-id,
            amount: amount,
            licensor: licensor,
            released-at: (get-current-time)
        })
        
        (ok true)
    )
)

(define-public (dispute-payment (payment-id uint) (arbitrator principal))
    (let
        (
            (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
            (licensor (get licensor payment-data))
            (status (get status payment-data))
            (current-time (get-current-time))
        )
        
        ;; Only licensor can dispute
        (asserts! (is-eq tx-sender licensor) ERR-UNAUTHORIZED)
        (asserts! (is-eq status STATUS-PENDING) ERR-INVALID-STATUS)
        
        ;; Verify arbitrator is authorized
        (asserts! (default-to false (map-get? arbitrators arbitrator)) ERR-UNAUTHORIZED)
        
        ;; Update payment with dispute status
        (map-set payments
            { payment-id: payment-id }
            (merge payment-data {
                status: STATUS-DISPUTED,
                dispute-deadline: (+ current-time DISPUTE-TIMEOUT),
                arbitrator: (some arbitrator)
            })
        )
        
        (print {
            event: "payment-disputed",
            payment-id: payment-id,
            arbitrator: arbitrator,
            dispute-deadline: (+ current-time DISPUTE-TIMEOUT)
        })
        
        (ok true)
    )
)

(define-public (resolve-dispute (payment-id uint) (award-to-licensor bool))
    (let
        (
            (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
            (licensor (get licensor payment-data))
            (licensee (get licensee payment-data))
            (amount (get amount payment-data))
            (status (get status payment-data))
            (arbitrator (unwrap! (get arbitrator payment-data) ERR-UNAUTHORIZED))
            (dispute-deadline (get dispute-deadline payment-data))
            (current-time (get-current-time))
        )
        
        ;; Only assigned arbitrator can resolve
        (asserts! (is-eq tx-sender arbitrator) ERR-UNAUTHORIZED)
        (asserts! (is-eq status STATUS-DISPUTED) ERR-INVALID-STATUS)
        (asserts! (<= current-time dispute-deadline) ERR-DISPUTE-EXPIRED)
        
        ;; Update payment status
        (map-set payments
            { payment-id: payment-id }
            (merge payment-data { status: STATUS-RELEASED })
        )
        
        ;; Transfer funds based on arbitrator decision
        (if award-to-licensor
            (try! (as-contract (stx-transfer? amount tx-sender licensor)))
            (try! (as-contract (stx-transfer? amount tx-sender licensee)))
        )
        
        (print {
            event: "dispute-resolved",
            payment-id: payment-id,
            award-to-licensor: award-to-licensor,
            amount: amount,
            resolved-at: current-time
        })
        
        (ok true)
    )
)

(define-public (cancel-payment (payment-id uint))
    (let
        (
            (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
            (licensee (get licensee payment-data))
            (amount (get amount payment-data))
            (status (get status payment-data))
        )
        
        ;; Only licensee can cancel their own payment
        (asserts! (is-eq tx-sender licensee) ERR-UNAUTHORIZED)
        (asserts! (is-eq status STATUS-PENDING) ERR-INVALID-STATUS)
        
        ;; Update payment status
        (map-set payments
            { payment-id: payment-id }
            (merge payment-data { status: STATUS-CANCELLED })
        )
        
        ;; Refund to licensee
        (try! (as-contract (stx-transfer? amount tx-sender licensee)))
        
        (print {
            event: "payment-cancelled",
            payment-id: payment-id,
            amount: amount,
            cancelled-at: (get-current-time)
        })
        
        (ok true)
    )
)

;; Auto-release after dispute timeout
(define-public (auto-release-payment (payment-id uint))
    (let
        (
            (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) ERR-PAYMENT-NOT-FOUND))
            (licensor (get licensor payment-data))
            (amount (get amount payment-data))
            (status (get status payment-data))
            (dispute-deadline (get dispute-deadline payment-data))
            (current-time (get-current-time))
        )
        
        (asserts! (is-eq status STATUS-DISPUTED) ERR-INVALID-STATUS)
        (asserts! (> current-time dispute-deadline) ERR-DISPUTE-EXPIRED)
        
        ;; Update payment status and release to licensor (default resolution)
        (map-set payments
            { payment-id: payment-id }
            (merge payment-data { status: STATUS-RELEASED })
        )
        
        (try! (as-contract (stx-transfer? amount tx-sender licensor)))
        
        (print {
            event: "payment-auto-released",
            payment-id: payment-id,
            amount: amount,
            licensor: licensor,
            auto-released-at: current-time
        })
        
        (ok true)
    )
)

;; Batch operations
(define-public (batch-release-payments (payment-ids (list 10 uint)))
    (let
        (
            (results (map release-payment payment-ids))
        )
        (ok results)
    )
)

;; Read-only functions
(define-read-only (get-payment (payment-id uint))
    (map-get? payments { payment-id: payment-id })
)

(define-read-only (is-arbitrator (account principal))
    (default-to false (map-get? arbitrators account))
)

(define-read-only (get-contract-balance)
    (stx-get-balance (as-contract tx-sender))
)

(define-read-only (get-payment-status (payment-id uint))
    (match (map-get? payments { payment-id: payment-id })
        payment (some (get status payment))
        none
    )
)

(define-read-only (get-payments-by-licensor (licensor principal) (start-id uint) (end-id uint))
    (let
        (
            (payment-range (list start-id end-id))
        )
        ;; This is a simplified version - in practice you'd iterate through payment IDs
        (ok "Use off-chain indexing for complex queries")
    )
)

(define-read-only (get-contract-info)
    {
        total-payments: (- (var-get next-payment-id) u1),
        contract-balance: (stx-get-balance (as-contract tx-sender)),
        current-timestamp: (var-get current-timestamp)
    }
)

;; Emergency functions (only contract owner)
(define-public (emergency-pause-contract)
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-UNAUTHORIZED)
        ;; In a real implementation, you'd add a paused state variable
        (ok true)
    )
)

;; Initialize contract
(begin
    (map-set arbitrators CONTRACT-OWNER true)
    (var-set current-timestamp u1640995200) ;; Default timestamp (2022-01-01)
)