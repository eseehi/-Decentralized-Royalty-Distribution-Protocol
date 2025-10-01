;; Decentralized Royalty Distribution Protocol
;; A smart contract for distributing royalties to multiple beneficiaries

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-percentage (err u103))
(define-constant err-insufficient-balance (err u104))
(define-constant err-no-beneficiaries (err u105))
(define-constant err-already-claimed (err u106))
(define-constant err-nothing-to-claim (err u107))
(define-constant err-invalid-amount (err u108))
(define-constant err-unauthorized (err u109))

;; Data Variables
(define-data-var current-cycle uint u0)
(define-data-var total-deposited uint u0)
(define-data-var protocol-fee-percentage uint u250) ;; 2.5% (basis points: 250/10000)

;; Data Maps
(define-map projects
    { project-id: uint }
    {
        creator: principal,
        name: (string-ascii 50),
        total-beneficiaries: uint,
        total-percentage: uint,
        is-active: bool,
        total-received: uint,
        created-at-cycle: uint
    }
)

(define-map beneficiaries
    { project-id: uint, beneficiary: principal }
    {
        percentage: uint, ;; basis points (e.g., 2500 = 25%)
        total-earned: uint,
        is-active: bool
    }
)

(define-map project-cycle-revenue
    { project-id: uint, cycle: uint }
    {
        amount: uint,
        distributed: bool
    }
)

(define-map beneficiary-claims
    { project-id: uint, beneficiary: principal, cycle: uint }
    {
        amount: uint,
        claimed: bool
    }
)

(define-map project-counter
    { id: uint }
    { count: uint }
)

;; Private Functions
(define-private (get-next-project-id)
    (let ((current (default-to u0 (get count (map-get? project-counter { id: u0 })))))
        (begin
            (map-set project-counter { id: u0 } { count: (+ current u1) })
            (+ current u1)
        )
    )
)

;; Read-Only Functions
(define-read-only (get-project (project-id uint))
    (map-get? projects { project-id: project-id })
)

(define-read-only (get-beneficiary (project-id uint) (beneficiary principal))
    (map-get? beneficiaries { project-id: project-id, beneficiary: beneficiary })
)

(define-read-only (get-current-cycle)
    (var-get current-cycle)
)

(define-read-only (get-cycle-revenue (project-id uint) (cycle uint))
    (map-get? project-cycle-revenue { project-id: project-id, cycle: cycle })
)

(define-read-only (get-claim-status (project-id uint) (beneficiary principal) (cycle uint))
    (map-get? beneficiary-claims { project-id: project-id, beneficiary: beneficiary, cycle: cycle })
)

(define-read-only (calculate-beneficiary-share (project-id uint) (beneficiary principal) (cycle uint))
    (let (
        (revenue-data (get-cycle-revenue project-id cycle))
        (beneficiary-data (get-beneficiary project-id beneficiary))
    )
        (match revenue-data
            revenue
            (match beneficiary-data
                ben-info
                (ok (/ (* (get amount revenue) (get percentage ben-info)) u10000))
                (err err-not-found)
            )
            (err err-not-found)
        )
    )
)

(define-read-only (get-protocol-fee-percentage)
    (var-get protocol-fee-percentage)
)

(define-read-only (get-total-deposited)
    (var-get total-deposited)
)

;; Public Functions

;; Create a new project
(define-public (create-project (name (string-ascii 50)))
    (let (
        (project-id (get-next-project-id))
        (current-cycle-val (var-get current-cycle))
    )
        (begin
            (asserts! (> (len name) u0) err-invalid-amount)
            (map-set projects
                { project-id: project-id }
                {
                    creator: tx-sender,
                    name: name,
                    total-beneficiaries: u0,
                    total-percentage: u0,
                    is-active: true,
                    total-received: u0,
                    created-at-cycle: current-cycle-val
                }
            )
            (ok project-id)
        )
    )
)

;; Add beneficiary to a project
(define-public (add-beneficiary (project-id uint) (beneficiary principal) (percentage uint))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (existing-beneficiary (get-beneficiary project-id beneficiary))
    )
        (begin
            (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
            (asserts! (get is-active project) err-not-found)
            (asserts! (is-none existing-beneficiary) err-already-exists)
            (asserts! (and (> percentage u0) (<= percentage u10000)) err-invalid-percentage)
            (asserts! (<= (+ (get total-percentage project) percentage) u10000) err-invalid-percentage)
            
            (map-set beneficiaries
                { project-id: project-id, beneficiary: beneficiary }
                {
                    percentage: percentage,
                    total-earned: u0,
                    is-active: true
                }
            )
            
            (map-set projects
                { project-id: project-id }
                (merge project {
                    total-beneficiaries: (+ (get total-beneficiaries project) u1),
                    total-percentage: (+ (get total-percentage project) percentage)
                })
            )
            
            (ok true)
        )
    )
)

;; Update beneficiary percentage
(define-public (update-beneficiary-percentage (project-id uint) (beneficiary principal) (new-percentage uint))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (beneficiary-data (unwrap! (get-beneficiary project-id beneficiary) err-not-found))
        (old-percentage (get percentage beneficiary-data))
        (new-total (+ (- (get total-percentage project) old-percentage) new-percentage))
    )
        (begin
            (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
            (asserts! (and (> new-percentage u0) (<= new-percentage u10000)) err-invalid-percentage)
            (asserts! (<= new-total u10000) err-invalid-percentage)
            
            (map-set beneficiaries
                { project-id: project-id, beneficiary: beneficiary }
                (merge beneficiary-data { percentage: new-percentage })
            )
            
            (map-set projects
                { project-id: project-id }
                (merge project { total-percentage: new-total })
            )
            
            (ok true)
        )
    )
)

;; Deposit royalties for a project
(define-public (deposit-royalties (project-id uint) (amount uint))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (current-cycle-val (var-get current-cycle))
        (protocol-fee (/ (* amount (var-get protocol-fee-percentage)) u10000))
        (net-amount (- amount protocol-fee))
    )
        (begin
            (asserts! (get is-active project) err-not-found)
            (asserts! (> amount u0) err-invalid-amount)
            (asserts! (> (get total-beneficiaries project) u0) err-no-beneficiaries)
            
            ;; Transfer tokens from sender to contract
            (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
            
            ;; Transfer protocol fee to contract owner
            (try! (as-contract (stx-transfer? protocol-fee tx-sender contract-owner)))
            
            ;; Record cycle revenue
            (map-set project-cycle-revenue
                { project-id: project-id, cycle: current-cycle-val }
                {
                    amount: net-amount,
                    distributed: false
                }
            )
            
            ;; Update project stats
            (map-set projects
                { project-id: project-id }
                (merge project {
                    total-received: (+ (get total-received project) net-amount)
                })
            )
            
            (var-set total-deposited (+ (var-get total-deposited) amount))
            
            (ok net-amount)
        )
    )
)

;; Claim royalties for a beneficiary
(define-public (claim-royalties (project-id uint) (cycle uint))
    (let (
        (beneficiary-data (unwrap! (get-beneficiary project-id tx-sender) err-not-found))
        (revenue-data (unwrap! (get-cycle-revenue project-id cycle) err-not-found))
        (existing-claim (get-claim-status project-id tx-sender cycle))
        (share-amount (/ (* (get amount revenue-data) (get percentage beneficiary-data)) u10000))
    )
        (begin
            (asserts! (get is-active beneficiary-data) err-unauthorized)
            (asserts! (> share-amount u0) err-nothing-to-claim)
            (asserts! (is-none existing-claim) err-already-claimed)
            
            ;; Record the claim
            (map-set beneficiary-claims
                { project-id: project-id, beneficiary: tx-sender, cycle: cycle }
                {
                    amount: share-amount,
                    claimed: true
                }
            )
            
            ;; Update beneficiary total earned
            (map-set beneficiaries
                { project-id: project-id, beneficiary: tx-sender }
                (merge beneficiary-data {
                    total-earned: (+ (get total-earned beneficiary-data) share-amount)
                })
            )
            
            ;; Transfer royalties to beneficiary
            (try! (as-contract (stx-transfer? share-amount tx-sender tx-sender)))
            
            (ok share-amount)
        )
    )
)

;; Advance to next cycle (can be called by anyone to progress the protocol)
(define-public (advance-cycle)
    (begin
        (var-set current-cycle (+ (var-get current-cycle) u1))
        (ok (var-get current-cycle))
    )
)

;; Remove beneficiary (only project creator)
(define-public (remove-beneficiary (project-id uint) (beneficiary principal))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
        (beneficiary-data (unwrap! (get-beneficiary project-id beneficiary) err-not-found))
    )
        (begin
            (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
            
            (map-set beneficiaries
                { project-id: project-id, beneficiary: beneficiary }
                (merge beneficiary-data { is-active: false })
            )
            
            (map-set projects
                { project-id: project-id }
                (merge project {
                    total-beneficiaries: (- (get total-beneficiaries project) u1),
                    total-percentage: (- (get total-percentage project) (get percentage beneficiary-data))
                })
            )
            
            (ok true)
        )
    )
)

;; Update protocol fee (only contract owner)
(define-public (update-protocol-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (<= new-fee u1000) err-invalid-percentage) ;; Max 10%
        (var-set protocol-fee-percentage new-fee)
        (ok true)
    )
)

;; Deactivate project (only project creator)
(define-public (deactivate-project (project-id uint))
    (let (
        (project (unwrap! (get-project project-id) err-not-found))
    )
        (begin
            (asserts! (is-eq tx-sender (get creator project)) err-unauthorized)
            
            (map-set projects
                { project-id: project-id }
                (merge project { is-active: false })
            )
            
            (ok true)
        )
    )
)