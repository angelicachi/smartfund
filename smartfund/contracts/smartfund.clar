;; Smart Fund - Automated Investment Pool Protocol
;; Decentralized fund management with strategy automation and profit sharing

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-insufficient-funds (err u101))
(define-constant err-invalid-amount (err u102))
(define-constant err-not-found (err u103))
(define-constant err-already-exists (err u104))
(define-constant err-fund-closed (err u105))
(define-constant err-max-investors (err u106))
(define-constant err-lock-period (err u107))
(define-constant err-invalid-share (err u108))
(define-constant err-paused (err u109))

;; Fund Parameters
(define-constant min-investment u1000000) ;; 1 STX minimum
(define-constant max-investors-per-fund u100)
(define-constant management-fee u200) ;; 2% annual
(define-constant performance-fee u2000) ;; 20% of profits
(define-constant emergency-withdrawal-penalty u500) ;; 5% penalty
(define-constant lock-period u4320) ;; 30 days lock

;; Data Variables
(define-data-var fund-counter uint u0)
(define-data-var total-aum uint u0) ;; Assets Under Management
(define-data-var total-investors uint u0)
(define-data-var platform-fees uint u0)
(define-data-var paused bool false)

;; Fund Structure
(define-map funds
    uint ;; fund-id
    {
        manager: principal,
        name: (string-ascii 50),
        strategy: (string-ascii 200),
        total-value: uint,
        investor-count: uint,
        created-at: uint,
        lock-until: uint,
        performance: uint,
        is-active: bool,
        high-water-mark: uint
    }
)

;; Investor Positions
(define-map investments
    { fund-id: uint, investor: principal }
    {
        amount-invested: uint,
        shares: uint,
        entry-block: uint,
        locked-until: uint,
        profit-withdrawn: uint,
        is-active: bool
    }
)

;; Share Prices
(define-map share-prices
    uint ;; fund-id
    {
        current-price: uint,
        last-update: uint,
        total-shares: uint
    }
)

;; Performance History
(define-map performance-history
    { fund-id: uint, period: uint }
    {
        return-percentage: uint,
        total-value: uint,
        investor-count: uint
    }
)

;; Investor Registry
(define-map investor-registry
    principal
    {
        total-invested: uint,
        total-returns: uint,
        active-investments: uint,
        joined-at: uint
    }
)

;; Private Functions

;; Calculate shares based on investment amount and current price
(define-private (calculate-shares (amount uint) (price-per-share uint))
    (/ (* amount u1000000) price-per-share)
)

;; Calculate investment value based on shares and current price
(define-private (calculate-value (shares uint) (price-per-share uint))
    (/ (* shares price-per-share) u1000000)
)

;; Calculate performance fee
(define-private (calculate-performance-fee (profit uint))
    (/ (* profit performance-fee) u10000)
)

;; Calculate management fee (simplified daily calculation)
(define-private (calculate-management-fee (amount uint))
    (/ (* amount management-fee) (* u365 u10000))
)

;; Read-Only Functions

(define-read-only (get-fund (fund-id uint))
    (map-get? funds fund-id)
)

(define-read-only (get-investment (fund-id uint) (investor principal))
    (map-get? investments { fund-id: fund-id, investor: investor })
)

(define-read-only (get-share-price (fund-id uint))
    (match (map-get? share-prices fund-id)
        price-data (get current-price price-data)
        u1000000 ;; Default price
    )
)

(define-read-only (get-investor-value (fund-id uint) (investor principal))
    (match (map-get? investments { fund-id: fund-id, investor: investor })
        investment
        (match (map-get? share-prices fund-id)
            price-data
            (calculate-value (get shares investment) (get current-price price-data))
            u0
        )
        u0
    )
)

(define-read-only (get-total-aum)
    (var-get total-aum)
)

(define-read-only (get-investor-stats (investor principal))
    (default-to
        { total-invested: u0, total-returns: u0, active-investments: u0, joined-at: u0 }
        (map-get? investor-registry investor)
    )
)

(define-read-only (get-fund-performance (fund-id uint))
    (match (map-get? funds fund-id)
        fund (get performance fund)
        u0
    )
)

;; Public Functions

;; Create new investment fund
(define-public (create-fund (name (string-ascii 50)) (strategy (string-ascii 200)))
    (let
        (
            (fund-id (+ (var-get fund-counter) u1))
            (manager tx-sender)
        )
        (asserts! (not (var-get paused)) err-paused)
        
        ;; Create fund
        (map-set funds fund-id {
            manager: manager,
            name: name,
            strategy: strategy,
            total-value: u0,
            investor-count: u0,
            created-at: u1,
            lock-until: (+ u1 lock-period),
            performance: u0,
            is-active: true,
            high-water-mark: u1000000
        })
        
        ;; Initialize share price
        (map-set share-prices fund-id {
            current-price: u1000000, ;; Starting at 1:1
            last-update: u1,
            total-shares: u0
        })
        
        ;; Update counter
        (var-set fund-counter fund-id)
        
        (ok fund-id)
    )
)

;; Invest in fund
(define-public (invest (fund-id uint) (amount uint))
    (let
        (
            (investor tx-sender)
            (fund (unwrap! (map-get? funds fund-id) err-not-found))
            (price-data (unwrap! (map-get? share-prices fund-id) err-not-found))
            (shares-to-mint (calculate-shares amount (get current-price price-data)))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (get is-active fund) err-fund-closed)
        (asserts! (>= amount min-investment) err-invalid-amount)
        (asserts! (< (get investor-count fund) max-investors-per-fund) err-max-investors)
        (asserts! (>= (stx-get-balance investor) amount) err-insufficient-funds)
        
        ;; Check if new investor
        (let
            (
                (existing-investment (map-get? investments { fund-id: fund-id, investor: investor }))
                (is-new-investor (is-none existing-investment))
            )
            ;; Transfer STX to contract
            (try! (stx-transfer? amount investor (as-contract tx-sender)))
            
            ;; Create or update investment
            (match existing-investment
                existing
                ;; Update existing investment
                (map-set investments
                    { fund-id: fund-id, investor: investor }
                    {
                        amount-invested: (+ (get amount-invested existing) amount),
                        shares: (+ (get shares existing) shares-to-mint),
                        entry-block: (get entry-block existing),
                        locked-until: (+ u1 lock-period),
                        profit-withdrawn: (get profit-withdrawn existing),
                        is-active: true
                    }
                )
                ;; Create new investment
                (map-set investments
                    { fund-id: fund-id, investor: investor }
                    {
                        amount-invested: amount,
                        shares: shares-to-mint,
                        entry-block: u1,
                        locked-until: (+ u1 lock-period),
                        profit-withdrawn: u0,
                        is-active: true
                    }
                )
            )
            
            ;; Update fund
            (map-set funds fund-id
                (merge fund {
                    total-value: (+ (get total-value fund) amount),
                    investor-count: (if is-new-investor
                        (+ (get investor-count fund) u1)
                        (get investor-count fund))
                })
            )
            
            ;; Update share data
            (map-set share-prices fund-id
                (merge price-data {
                    total-shares: (+ (get total-shares price-data) shares-to-mint)
                })
            )
            
            ;; Update investor registry
            (let
                (
                    (investor-stats (get-investor-stats investor))
                )
                (map-set investor-registry investor {
                    total-invested: (+ (get total-invested investor-stats) amount),
                    total-returns: (get total-returns investor-stats),
                    active-investments: (if is-new-investor
                        (+ (get active-investments investor-stats) u1)
                        (get active-investments investor-stats)),
                    joined-at: (if (is-eq (get joined-at investor-stats) u0)
                        u1
                        (get joined-at investor-stats))
                })
            )
            
            ;; Update globals
            (var-set total-aum (+ (var-get total-aum) amount))
            (if is-new-investor
                (var-set total-investors (+ (var-get total-investors) u1))
                true
            )
            
            (ok shares-to-mint)
        )
    )
)

;; Withdraw investment
(define-public (withdraw (fund-id uint) (share-amount uint))
    (let
        (
            (investor tx-sender)
            (fund (unwrap! (map-get? funds fund-id) err-not-found))
            (investment (unwrap! (map-get? investments { fund-id: fund-id, investor: investor }) err-not-found))
            (price-data (unwrap! (map-get? share-prices fund-id) err-not-found))
            (withdrawal-value (calculate-value share-amount (get current-price price-data)))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (get is-active investment) err-not-found)
        (asserts! (<= share-amount (get shares investment)) err-invalid-share)
        (asserts! (> u1 (get locked-until investment)) err-lock-period)
        
        ;; Calculate fees
        (let
            (
                (management-fee-amount (calculate-management-fee withdrawal-value))
                (net-withdrawal (- withdrawal-value management-fee-amount))
            )
            ;; Transfer funds to investor
            (try! (as-contract (stx-transfer? net-withdrawal tx-sender investor)))
            
            ;; Update investment
            (if (is-eq share-amount (get shares investment))
                ;; Full withdrawal
                (map-set investments
                    { fund-id: fund-id, investor: investor }
                    (merge investment {
                        shares: u0,
                        is-active: false
                    })
                )
                ;; Partial withdrawal
                (map-set investments
                    { fund-id: fund-id, investor: investor }
                    (merge investment {
                        shares: (- (get shares investment) share-amount)
                    })
                )
            )
            
            ;; Update fund
            (map-set funds fund-id
                (merge fund {
                    total-value: (- (get total-value fund) withdrawal-value),
                    investor-count: (if (is-eq share-amount (get shares investment))
                        (- (get investor-count fund) u1)
                        (get investor-count fund))
                })
            )
            
            ;; Update share data
            (map-set share-prices fund-id
                (merge price-data {
                    total-shares: (- (get total-shares price-data) share-amount)
                })
            )
            
            ;; Update investor registry
            (let
                (
                    (investor-stats (get-investor-stats investor))
                    (profit (if (> net-withdrawal (get amount-invested investment))
                        (- net-withdrawal (get amount-invested investment))
                        u0))
                )
                (map-set investor-registry investor
                    (merge investor-stats {
                        total-returns: (+ (get total-returns investor-stats) profit),
                        active-investments: (if (is-eq share-amount (get shares investment))
                            (- (get active-investments investor-stats) u1)
                            (get active-investments investor-stats))
                    })
                )
            )
            
            ;; Update globals
            (var-set total-aum (- (var-get total-aum) withdrawal-value))
            (var-set platform-fees (+ (var-get platform-fees) management-fee-amount))
            
            (ok net-withdrawal)
        )
    )
)

;; Update fund NAV (Net Asset Value) - Manager only
(define-public (update-nav (fund-id uint) (new-total-value uint))
    (let
        (
            (fund (unwrap! (map-get? funds fund-id) err-not-found))
            (price-data (unwrap! (map-get? share-prices fund-id) err-not-found))
        )
        ;; Validations
        (asserts! (not (var-get paused)) err-paused)
        (asserts! (is-eq tx-sender (get manager fund)) err-unauthorized)
        (asserts! (get is-active fund) err-fund-closed)
        
        ;; Calculate new share price
        (let
            (
                (total-shares (get total-shares price-data))
                (new-price (if (> total-shares u0)
                    (/ (* new-total-value u1000000) total-shares)
                    u1000000))
                (old-value (get total-value fund))
                (performance-change (if (> old-value u0)
                    (if (> new-total-value old-value)
                        (- (/ (* new-total-value u100) old-value) u100)
                        u0)
                    u0))
            )
            ;; Update fund
            (map-set funds fund-id
                (merge fund {
                    total-value: new-total-value,
                    performance: performance-change,
                    high-water-mark: (if (> new-price (get high-water-mark fund))
                        new-price
                        (get high-water-mark fund))
                })
            )
            
            ;; Update share price
            (map-set share-prices fund-id
                (merge price-data {
                    current-price: new-price,
                    last-update: u1
                })
            )
            
            ;; Calculate and distribute performance fee if profitable
            (if (> new-price (get high-water-mark fund))
                (let
                    (
                        (profit (- new-total-value old-value))
                        (perf-fee (calculate-performance-fee profit))
                    )
                    (if (> perf-fee u0)
                        (try! (as-contract (stx-transfer? perf-fee tx-sender (get manager fund))))
                        true
                    )
                    (var-set platform-fees (+ (var-get platform-fees) (/ perf-fee u10)))
                )
                true
            )
            
            ;; Update global AUM
            (var-set total-aum (- (+ (var-get total-aum) new-total-value) old-value))
            
            (ok new-price)
        )
    )
)

;; Emergency withdraw with penalty
(define-public (emergency-withdraw (fund-id uint))
    (let
        (
            (investor tx-sender)
            (investment (unwrap! (map-get? investments { fund-id: fund-id, investor: investor }) err-not-found))
            (price-data (unwrap! (map-get? share-prices fund-id) err-not-found))
            (total-value (calculate-value (get shares investment) (get current-price price-data)))
            (penalty (/ (* total-value emergency-withdrawal-penalty) u10000))
            (net-withdrawal (- total-value penalty))
        )
        ;; Validations
        (asserts! (get is-active investment) err-not-found)
        (asserts! (> (get shares investment) u0) err-invalid-share)
        
        ;; Transfer with penalty
        (try! (as-contract (stx-transfer? net-withdrawal tx-sender investor)))
        
        ;; Mark investment as inactive
        (map-set investments
            { fund-id: fund-id, investor: investor }
            (merge investment {
                shares: u0,
                is-active: false
            })
        )
        
        ;; Update fund
        (match (map-get? funds fund-id)
            fund
            (map-set funds fund-id
                (merge fund {
                    total-value: (- (get total-value fund) total-value),
                    investor-count: (- (get investor-count fund) u1)
                })
            )
            false
        )
        
        ;; Platform receives penalty
        (var-set platform-fees (+ (var-get platform-fees) penalty))
        (var-set total-aum (- (var-get total-aum) total-value))
        
        (ok net-withdrawal)
    )
)

;; Close fund - Manager only
(define-public (close-fund (fund-id uint))
    (let
        (
            (fund (unwrap! (map-get? funds fund-id) err-not-found))
        )
        ;; Validations
        (asserts! (is-eq tx-sender (get manager fund)) err-unauthorized)
        (asserts! (get is-active fund) err-fund-closed)
        (asserts! (is-eq (get investor-count fund) u0) err-invalid-amount)
        
        ;; Close fund
        (map-set funds fund-id
            (merge fund {
                is-active: false
            })
        )
        
        (ok true)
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