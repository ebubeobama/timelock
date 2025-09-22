;; Time Lock - Programmable Time-Based Asset Management Protocol
;; Schedule payments, vesting, savings goals, and conditional releases with time-based smart contracts

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-insufficient-funds (err u101))
(define-constant err-invalid-amount (err u102))
(define-constant err-not-found (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-not-unlocked (err u105))
(define-constant err-already-claimed (err u106))
(define-constant err-invalid-schedule (err u107))
(define-constant err-max-beneficiaries (err u108))
(define-constant err-paused (err u109))
(define-constant err-invalid-duration (err u110))

;; Protocol Parameters
(define-constant min-lock-amount u100000) ;; 0.1 STX minimum
(define-constant max-beneficiaries u20)
(define-constant max-schedules u100)
(define-constant platform-fee-rate u50) ;; 0.5% platform fee
(define-constant emergency-fee-rate u500) ;; 5% emergency withdrawal
(define-constant min-lock-duration u144) ;; ~1 day minimum
(define-constant max-lock-duration u525600) ;; ~1 year maximum

;; Lock Types
(define-constant lock-type-savings u1)
(define-constant lock-type-vesting u2)
(define-constant lock-type-payment u3)
(define-constant lock-type-trust u4)

;; Data Variables
(define-data-var lock-counter uint u0)
(define-data-var total-locked uint u0)
(define-data-var total-released uint u0)
(define-data-var platform-fees uint u0)
(define-data-var active-locks uint u0)
(define-data-var paused bool false)

;; Time Lock Structure
(define-map time-locks
    uint ;; lock-id
    {
        creator: principal,
        beneficiary: principal,
        amount: uint,
        remaining: uint,
        lock-type: uint,
        created-at: uint,
        unlock-at: uint,
        claimed: bool,
        cancelled: bool,
        description: (string-ascii 200)
    }
)

;; Vesting Schedules
(define-map vesting-schedules
    uint ;; lock-id
    {
        total-amount: uint,
        released-amount: uint,
        cliff-duration: uint,
        vesting-duration: uint,
        vesting-interval: uint,
        last-claim: uint,
        revocable: bool
    }
)

;; Recurring Payments
(define-map recurring-payments
    uint ;; lock-id
    {
        payment-amount: uint,
        payment-interval: uint,
        total-payments: uint,
        payments-made: uint,
        next-payment: uint,
        auto-renew: bool
    }
)

;; Multi-Beneficiary Locks
(define-map multi-beneficiary
    uint ;; lock-id
    (list 20 { beneficiary: principal, percentage: uint, claimed: bool })
)

;; Conditional Releases
(define-map conditional-locks
    uint ;; lock-id
    {
        condition-type: (string-ascii 20),
        condition-value: uint,
        oracle-address: (optional principal),
        condition-met: bool
    }
)

;; User Statistics
(define-map user-stats
    principal
    {
        total-locked: uint,
        total-received: uint,
        active-locks-created: uint,
        active-locks-beneficiary: uint,
        total-fees-paid: uint
    }
)

;; Savings Goals
(define-map savings-goals
    uint ;; lock-id
    {
        target-amount: uint,
        current-amount: uint,
        monthly-contribution: uint,
        achieved: bool,
        auto-compound: bool
    }
)

;; Private Functions
(define-private (calculate-platform-fee (amount uint))
    (/ (* amount platform-fee-rate) u10000)
)

(define-private (calculate-emergency-fee (amount uint))
    (/ (* amount emergency-fee-rate) u10000)
)

(define-private (min (a uint) (b uint))
    (if (< a b) a b)
)

(define-private (max (a uint) (b uint))
    (if (> a b) a b)
)

;; Optimized vesting calculation
(define-private (calculate-vested-amount (lock-id uint) (current-block uint))
    (match (map-get? vesting-schedules lock-id)
        schedule
        (let
            (
                (lock (unwrap! (map-get? time-locks lock-id) u0))
                (time-passed (- current-block (get created-at lock)))
                (cliff (get cliff-duration schedule))
                (duration (get vesting-duration schedule))
                (total (get total-amount schedule))
            )
            (if (< time-passed cliff)
                u0
                (if (>= time-passed duration)
                    total
                    (/ (* total time-passed) duration)
                )
            )
        )
        u0
    )
)

;; Read-Only Functions
(define-read-only (get-lock (lock-id uint))
    (map-get? time-locks lock-id)
)

(define-read-only (get-vesting-schedule (lock-id uint))
    (map-get? vesting-schedules lock-id)
)

(define-read-only (get-recurring-payment (lock-id uint))
    (map-get? recurring-payments lock-id)
)

(define-read-only (get-savings-goal (lock-id uint))
    (map-get? savings-goals lock-id)
)

(define-read-only (get-user-stats (user principal))
    (default-to
        {
            total-locked: u0,
            total-received: u0,
            active-locks-created: u0,
            active-locks-beneficiary: u0,
            total-fees-paid: u0
        }
        (map-get? user-stats user)
    )
)

(define-read-only (is-unlocked (lock-id uint) (current-block uint))
    (match (map-get? time-locks lock-id)
        lock
        (>= current-block (get unlock-at lock))
        false
    )
)

(define-read-only (get-claimable-amount (lock-id uint) (current-block uint))
    (match (map-get? time-locks lock-id)
        lock
        (if (get claimed lock)
            u0
            (if (>= current-block (get unlock-at lock))
                (get remaining lock)
                u0
            )
        )
        u0
    )
)

(define-read-only (get-vested-amount (lock-id uint))
    (calculate-vested-amount lock-id u1)
)

(define-read-only (get-platform-stats)
    {
        total-locks: (var-get lock-counter),
        total-locked: (var-get total-locked),
        total-released: (var-get total-released),
        active-locks: (var-get active-locks),
        platform-fees: (var-get platform-fees)
    }
)

;; Public Functions

;; Create Simple Time Lock
(define-public (create-time-lock 
    (beneficiary principal) 
    (amount uint) 
    (unlock-duration uint) 
    (description (string-ascii 200)))
    (let
        (
            (creator tx-sender)
            (lock-id (+ (var-get lock-counter) u1))
            (fee (calculate-platform-fee amount))
            (net-amount (- amount fee))
            (unlock-block (+ u1 unlock-duration))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (>= amount min-lock-amount) err-invalid-amount)
        (asserts! (>= unlock-duration min-lock-duration) err-invalid-duration)
        (asserts! (<= unlock-duration max-lock-duration) err-invalid-duration)
        (asserts! (>= (stx-get-balance creator) amount) err-insufficient-funds)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount creator (as-contract tx-sender)))
        
        ;; Create lock
        (map-set time-locks lock-id {
            creator: creator,
            beneficiary: beneficiary,
            amount: net-amount,
            remaining: net-amount,
            lock-type: lock-type-savings,
            created-at: u1,
            unlock-at: unlock-block,
            claimed: false,
            cancelled: false,
            description: description
        })
        
        ;; Update user stats
        (let
            (
                (creator-stats (get-user-stats creator))
                (beneficiary-stats (get-user-stats beneficiary))
            )
            (map-set user-stats creator
                (merge creator-stats {
                    total-locked: (+ (get total-locked creator-stats) amount),
                    active-locks-created: (+ (get active-locks-created creator-stats) u1),
                    total-fees-paid: (+ (get total-fees-paid creator-stats) fee)
                })
            )
            
            (if (not (is-eq creator beneficiary))
                (map-set user-stats beneficiary
                    (merge beneficiary-stats {
                        active-locks-beneficiary: (+ (get active-locks-beneficiary beneficiary-stats) u1)
                    })
                )
                true
            )
        )
        
        ;; Update globals
        (var-set lock-counter lock-id)
        (var-set total-locked (+ (var-get total-locked) net-amount))
        (var-set active-locks (+ (var-get active-locks) u1))
        (var-set platform-fees (+ (var-get platform-fees) fee))
        
        (ok lock-id)
    )
)

;; Create Vesting Schedule
(define-public (create-vesting 
    (beneficiary principal) 
    (amount uint) 
    (cliff-duration uint) 
    (vesting-duration uint) 
    (interval uint)
    (revocable bool))
    (let
        (
            (creator tx-sender)
            (lock-id (+ (var-get lock-counter) u1))
            (fee (calculate-platform-fee amount))
            (net-amount (- amount fee))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (>= amount min-lock-amount) err-invalid-amount)
        (asserts! (<= cliff-duration vesting-duration) err-invalid-schedule)
        (asserts! (> vesting-duration u0) err-invalid-duration)
        (asserts! (> interval u0) err-invalid-duration)
        (asserts! (>= (stx-get-balance creator) amount) err-insufficient-funds)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? amount creator (as-contract tx-sender)))
        
        ;; Create base lock
        (map-set time-locks lock-id {
            creator: creator,
            beneficiary: beneficiary,
            amount: net-amount,
            remaining: net-amount,
            lock-type: lock-type-vesting,
            created-at: u1,
            unlock-at: (+ u1 vesting-duration),
            claimed: false,
            cancelled: false,
            description: "Vesting Schedule"
        })
        
        ;; Create vesting schedule
        (map-set vesting-schedules lock-id {
            total-amount: net-amount,
            released-amount: u0,
            cliff-duration: cliff-duration,
            vesting-duration: vesting-duration,
            vesting-interval: interval,
            last-claim: u0,
            revocable: revocable
        })
        
        ;; Update globals
        (var-set lock-counter lock-id)
        (var-set total-locked (+ (var-get total-locked) net-amount))
        (var-set active-locks (+ (var-get active-locks) u1))
        (var-set platform-fees (+ (var-get platform-fees) fee))
        
        (ok lock-id)
    )
)

;; Create Recurring Payment
(define-public (create-recurring 
    (beneficiary principal) 
    (payment-amount uint) 
    (interval uint) 
    (total-payments uint))
    (let
        (
            (creator tx-sender)
            (lock-id (+ (var-get lock-counter) u1))
            (total-amount (* payment-amount total-payments))
            (fee (calculate-platform-fee total-amount))
            (net-total (- total-amount fee))
            (net-payment (/ net-total total-payments))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (>= payment-amount min-lock-amount) err-invalid-amount)
        (asserts! (> interval u0) err-invalid-duration)
        (asserts! (> total-payments u0) err-invalid-amount)
        (asserts! (>= (stx-get-balance creator) total-amount) err-insufficient-funds)
        
        ;; Transfer funds to contract
        (try! (stx-transfer? total-amount creator (as-contract tx-sender)))
        
        ;; Create base lock
        (map-set time-locks lock-id {
            creator: creator,
            beneficiary: beneficiary,
            amount: net-total,
            remaining: net-total,
            lock-type: lock-type-payment,
            created-at: u1,
            unlock-at: (+ u1 (* interval total-payments)),
            claimed: false,
            cancelled: false,
            description: "Recurring Payment"
        })
        
        ;; Create payment schedule
        (map-set recurring-payments lock-id {
            payment-amount: net-payment,
            payment-interval: interval,
            total-payments: total-payments,
            payments-made: u0,
            next-payment: (+ u1 interval),
            auto-renew: false
        })
        
        ;; Update globals
        (var-set lock-counter lock-id)
        (var-set total-locked (+ (var-get total-locked) net-total))
        (var-set active-locks (+ (var-get active-locks) u1))
        (var-set platform-fees (+ (var-get platform-fees) fee))
        
        (ok lock-id)
    )
)

;; Claim Unlocked Funds
(define-public (claim (lock-id uint))
    (let
        (
            (claimer tx-sender)
            (lock (unwrap! (map-get? time-locks lock-id) err-not-found))
            (current-block u1)
        )
        ;; Validations
        (asserts! (is-eq claimer (get beneficiary lock)) err-unauthorized)
        (asserts! (not (get claimed lock)) err-already-claimed)
        (asserts! (not (get cancelled lock)) err-not-found)
        (asserts! (>= current-block (get unlock-at lock)) err-not-unlocked)
        
        ;; Transfer funds
        (try! (as-contract (stx-transfer? (get remaining lock) tx-sender claimer)))
        
        ;; Update lock
        (map-set time-locks lock-id
            (merge lock {
                remaining: u0,
                claimed: true
            })
        )
        
        ;; Update user stats
        (let
            (
                (beneficiary-stats (get-user-stats claimer))
            )
            (map-set user-stats claimer
                (merge beneficiary-stats {
                    total-received: (+ (get total-received beneficiary-stats) (get remaining lock)),
                    active-locks-beneficiary: (- (get active-locks-beneficiary beneficiary-stats) u1)
                })
            )
        )
        
        ;; Update globals
        (var-set total-released (+ (var-get total-released) (get remaining lock)))
        (var-set active-locks (- (var-get active-locks) u1))
        
        (ok (get remaining lock))
    )
)

;; Claim Vested Tokens
(define-public (claim-vested (lock-id uint))
    (let
        (
            (claimer tx-sender)
            (lock (unwrap! (map-get? time-locks lock-id) err-not-found))
            (schedule (unwrap! (map-get? vesting-schedules lock-id) err-not-found))
            (current-block u1)
            (vested (calculate-vested-amount lock-id current-block))
            (claimable (- vested (get released-amount schedule)))
        )
        ;; Validations
        (asserts! (is-eq claimer (get beneficiary lock)) err-unauthorized)
        (asserts! (not (get cancelled lock)) err-not-found)
        (asserts! (> claimable u0) err-invalid-amount)
        (asserts! (>= current-block (+ (get created-at lock) (get cliff-duration schedule))) err-not-unlocked)
        
        ;; Transfer vested amount
        (try! (as-contract (stx-transfer? claimable tx-sender claimer)))
        
        ;; Update vesting schedule
        (map-set vesting-schedules lock-id
            (merge schedule {
                released-amount: (+ (get released-amount schedule) claimable),
                last-claim: current-block
            })
        )
        
        ;; Update lock
        (map-set time-locks lock-id
            (merge lock {
                remaining: (- (get remaining lock) claimable),
                claimed: (is-eq (+ (get released-amount schedule) claimable) (get total-amount schedule))
            })
        )
        
        ;; Update globals
        (var-set total-released (+ (var-get total-released) claimable))
        
        (ok claimable)
    )
)

;; Claim Recurring Payment
(define-public (claim-payment (lock-id uint))
    (let
        (
            (claimer tx-sender)
            (lock (unwrap! (map-get? time-locks lock-id) err-not-found))
            (payment (unwrap! (map-get? recurring-payments lock-id) err-not-found))
            (current-block u1)
        )
        ;; Validations
        (asserts! (is-eq claimer (get beneficiary lock)) err-unauthorized)
        (asserts! (not (get cancelled lock)) err-not-found)
        (asserts! (< (get payments-made payment) (get total-payments payment)) err-already-claimed)
        (asserts! (>= current-block (get next-payment payment)) err-not-unlocked)
        
        ;; Transfer payment
        (try! (as-contract (stx-transfer? (get payment-amount payment) tx-sender claimer)))
        
        ;; Update payment schedule
        (map-set recurring-payments lock-id
            (merge payment {
                payments-made: (+ (get payments-made payment) u1),
                next-payment: (+ (get next-payment payment) (get payment-interval payment))
            })
        )
        
        ;; Update lock
        (map-set time-locks lock-id
            (merge lock {
                remaining: (- (get remaining lock) (get payment-amount payment)),
                claimed: (is-eq (+ (get payments-made payment) u1) (get total-payments payment))
            })
        )
        
        ;; Update globals
        (var-set total-released (+ (var-get total-released) (get payment-amount payment)))
        
        (ok (get payment-amount payment))
    )
)

;; Create Savings Goal
(define-public (create-savings-goal 
    (target uint) 
    (initial uint) 
    (monthly uint) 
    (duration uint))
    (let
        (
            (creator tx-sender)
            (lock-id (+ (var-get lock-counter) u1))
            (fee (calculate-platform-fee initial))
            (net-amount (- initial fee))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (>= initial min-lock-amount) err-invalid-amount)
        (asserts! (> target initial) err-invalid-amount)
        (asserts! (> monthly u0) err-invalid-amount)
        (asserts! (>= (stx-get-balance creator) initial) err-insufficient-funds)
        
        ;; Transfer initial funds
        (try! (stx-transfer? initial creator (as-contract tx-sender)))
        
        ;; Create lock
        (map-set time-locks lock-id {
            creator: creator,
            beneficiary: creator,
            amount: net-amount,
            remaining: net-amount,
            lock-type: lock-type-savings,
            created-at: u1,
            unlock-at: (+ u1 duration),
            claimed: false,
            cancelled: false,
            description: "Savings Goal"
        })
        
        ;; Create savings goal
        (map-set savings-goals lock-id {
            target-amount: target,
            current-amount: net-amount,
            monthly-contribution: monthly,
            achieved: false,
            auto-compound: true
        })
        
        ;; Update globals
        (var-set lock-counter lock-id)
        (var-set total-locked (+ (var-get total-locked) net-amount))
        (var-set active-locks (+ (var-get active-locks) u1))
        (var-set platform-fees (+ (var-get platform-fees) fee))
        
        (ok lock-id)
    )
)

;; Add to Savings Goal
(define-public (contribute-to-savings (lock-id uint) (amount uint))
    (let
        (
            (contributor tx-sender)
            (lock (unwrap! (map-get? time-locks lock-id) err-not-found))
            (goal (unwrap! (map-get? savings-goals lock-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-eq contributor (get creator lock)) err-unauthorized)
        (asserts! (not (get achieved goal)) err-already-claimed)
        (asserts! (>= (stx-get-balance contributor) amount) err-insufficient-funds)
        
        ;; Transfer contribution
        (try! (stx-transfer? amount contributor (as-contract tx-sender)))
        
        ;; Update savings goal
        (let
            (
                (new-total (+ (get current-amount goal) amount))
                (achieved (>= new-total (get target-amount goal)))
            )
            (map-set savings-goals lock-id
                (merge goal {
                    current-amount: new-total,
                    achieved: achieved
                })
            )
            
            ;; Update lock
            (map-set time-locks lock-id
                (merge lock {
                    amount: (+ (get amount lock) amount),
                    remaining: (+ (get remaining lock) amount)
                })
            )
            
            ;; Update globals
            (var-set total-locked (+ (var-get total-locked) amount))
            
            (ok new-total)
        )
    )
)

;; Emergency Withdraw (with penalty)
(define-public (emergency-withdraw (lock-id uint))
    (let
        (
            (withdrawer tx-sender)
            (lock (unwrap! (map-get? time-locks lock-id) err-not-found))
            (penalty (calculate-emergency-fee (get remaining lock)))
            (withdraw-amount (- (get remaining lock) penalty))
        )
        ;; Validations
        (asserts! (is-eq withdrawer (get creator lock)) err-unauthorized)
        (asserts! (not (get claimed lock)) err-already-claimed)
        (asserts! (not (get cancelled lock)) err-not-found)
        
        ;; Transfer with penalty
        (try! (as-contract (stx-transfer? withdraw-amount tx-sender withdrawer)))
        
        ;; Cancel lock
        (map-set time-locks lock-id
            (merge lock {
                remaining: u0,
                cancelled: true
            })
        )
        
        ;; Update globals
        (var-set active-locks (- (var-get active-locks) u1))
        (var-set platform-fees (+ (var-get platform-fees) penalty))
        
        (ok withdraw-amount)
    )
)

;; Revoke Vesting (if revocable)
(define-public (revoke-vesting (lock-id uint))
    (let
        (
            (revoker tx-sender)
            (lock (unwrap! (map-get? time-locks lock-id) err-not-found))
            (schedule (unwrap! (map-get? vesting-schedules lock-id) err-not-found))
            (unvested (- (get total-amount schedule) (get released-amount schedule)))
        )
        ;; Validations
        (asserts! (is-eq revoker (get creator lock)) err-unauthorized)
        (asserts! (get revocable schedule) err-unauthorized)
        (asserts! (> unvested u0) err-invalid-amount)
        
        ;; Return unvested tokens
        (try! (as-contract (stx-transfer? unvested tx-sender revoker)))
        
        ;; Update lock
        (map-set time-locks lock-id
            (merge lock {
                remaining: (get released-amount schedule),
                cancelled: true
            })
        )
        
        ;; Update globals
        (var-set active-locks (- (var-get active-locks) u1))
        
        (ok unvested)
    )
)

;; Admin Functions
(define-public (pause-protocol (pause bool))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (var-set paused pause)
        (ok pause)
    )
)

(define-public (withdraw-fees (amount uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-unauthorized)
        (asserts! (<= amount (var-get platform-fees)) err-insufficient-funds)
        
        (try! (as-contract (stx-transfer? amount tx-sender contract-owner)))
        (var-set platform-fees (- (var-get platform-fees) amount))
        
        (ok amount)
    )
)