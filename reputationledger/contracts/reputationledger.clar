;; Reputation Ledger - Decentralized On-Chain Reputation System
;; A production-ready smart contract for building verifiable reputation through endorsements and skill validations

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-amount (err u104))
(define-constant err-self-endorsement (err u105))
(define-constant err-already-endorsed (err u106))
(define-constant err-insufficient-stake (err u107))
(define-constant err-dispute-exists (err u108))
(define-constant err-invalid-dispute (err u109))
(define-constant err-invalid-skill (err u110))

;; Minimum stake required for endorsements (in microSTX)
(define-constant min-endorsement-stake u1000000) ;; 1 STX

;; Data Variables
(define-data-var contract-paused bool false)
(define-data-var total-profiles uint u0)
(define-data-var total-endorsements uint u0)
(define-data-var dispute-resolution-fee uint u500000) ;; 0.5 STX

;; Data Maps

;; User Profile Storage
(define-map profiles
    principal
    {
        reputation-score: uint,
        total-endorsements: uint,
        total-given: uint,
        active-disputes: uint,
        created-at: uint,
        is-verified: bool
    }
)

;; Skill Registry - Maps users to their claimed skills
(define-map user-skills
    { user: principal, skill-id: uint }
    {
        skill-name: (string-ascii 50),
        endorsement-count: uint,
        added-at: uint
    }
)

;; Endorsement Records - Tracks who endorsed whom for what skill
(define-map endorsements
    { endorser: principal, endorsee: principal, skill-id: uint }
    {
        stake-amount: uint,
        timestamp: uint,
        is-active: bool,
        endorsement-message: (string-utf8 280)
    }
)

;; Dispute Records
(define-map disputes
    uint
    {
        initiator: principal,
        defendant: principal,
        skill-id: uint,
        reason: (string-utf8 500),
        stake-amount: uint,
        status: (string-ascii 20),
        created-at: uint,
        resolved-at: (optional uint)
    }
)

(define-data-var dispute-nonce uint u0)

;; Skill Counter for generating unique skill IDs
(define-map skill-counter principal uint)

;; Read-only functions

(define-read-only (get-profile (user principal))
    (ok (map-get? profiles user))
)

(define-read-only (get-skill (user principal) (skill-id uint))
    (ok (map-get? user-skills { user: user, skill-id: skill-id }))
)

(define-read-only (get-endorsement (endorser principal) (endorsee principal) (skill-id uint))
    (ok (map-get? endorsements { endorser: endorser, endorsee: endorsee, skill-id: skill-id }))
)

(define-read-only (get-dispute (dispute-id uint))
    (ok (map-get? disputes dispute-id))
)

(define-read-only (get-contract-stats)
    (ok {
        total-profiles: (var-get total-profiles),
        total-endorsements: (var-get total-endorsements),
        is-paused: (var-get contract-paused),
        dispute-fee: (var-get dispute-resolution-fee)
    })
)

(define-read-only (calculate-reputation-score (user principal))
    (let (
        (profile (unwrap! (map-get? profiles user) (ok u0)))
    )
        (ok (get reputation-score profile))
    )
)

(define-read-only (is-contract-paused)
    (ok (var-get contract-paused))
)

;; Public functions

;; Initialize or update user profile
(define-public (create-profile)
    (let (
        (caller tx-sender)
        (existing-profile (map-get? profiles caller))
    )
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (is-none existing-profile) err-already-exists)
        
        (map-set profiles caller {
            reputation-score: u0,
            total-endorsements: u0,
            total-given: u0,
            active-disputes: u0,
            created-at: stacks-block-height,
            is-verified: false
        })
        
        (var-set total-profiles (+ (var-get total-profiles) u1))
        (ok true)
    )
)

;; Add a skill to user's profile
(define-public (add-skill (skill-name (string-ascii 50)))
    (let (
        (caller tx-sender)
        (current-counter (default-to u0 (map-get? skill-counter caller)))
        (new-skill-id (+ current-counter u1))
        (profile (unwrap! (map-get? profiles caller) err-not-found))
    )
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (> (len skill-name) u0) err-invalid-skill)
        
        (map-set user-skills
            { user: caller, skill-id: new-skill-id }
            {
                skill-name: skill-name,
                endorsement-count: u0,
                added-at: stacks-block-height
            }
        )
        
        (map-set skill-counter caller new-skill-id)
        (ok new-skill-id)
    )
)

;; Endorse another user's skill with stake
(define-public (endorse-skill (endorsee principal) (skill-id uint) (stake-amount uint) (message (string-utf8 280)))
    (let (
        (endorser tx-sender)
        (skill-data (unwrap! (map-get? user-skills { user: endorsee, skill-id: skill-id }) err-not-found))
        (endorser-profile (unwrap! (map-get? profiles endorser) err-not-found))
        (endorsee-profile (unwrap! (map-get? profiles endorsee) err-not-found))
        (existing-endorsement (map-get? endorsements { endorser: endorser, endorsee: endorsee, skill-id: skill-id }))
    )
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (not (is-eq endorser endorsee)) err-self-endorsement)
        (asserts! (>= stake-amount min-endorsement-stake) err-insufficient-stake)
        (asserts! (is-none existing-endorsement) err-already-endorsed)
        
        ;; Transfer stake to contract
        (try! (stx-transfer? stake-amount endorser (as-contract tx-sender)))
        
        ;; Record endorsement
        (map-set endorsements
            { endorser: endorser, endorsee: endorsee, skill-id: skill-id }
            {
                stake-amount: stake-amount,
                timestamp: stacks-block-height,
                is-active: true,
                endorsement-message: message
            }
        )
        
        ;; Update skill endorsement count
        (map-set user-skills
            { user: endorsee, skill-id: skill-id }
            (merge skill-data { endorsement-count: (+ (get endorsement-count skill-data) u1) })
        )
        
        ;; Update profiles with optimized calculation
        (map-set profiles endorsee
            (merge endorsee-profile {
                reputation-score: (+ (get reputation-score endorsee-profile) (/ stake-amount u100000)),
                total-endorsements: (+ (get total-endorsements endorsee-profile) u1)
            })
        )
        
        (map-set profiles endorser
            (merge endorser-profile {
                total-given: (+ (get total-given endorser-profile) u1)
            })
        )
        
        (var-set total-endorsements (+ (var-get total-endorsements) u1))
        (ok true)
    )
)

;; Challenge an endorsement through dispute mechanism
(define-public (create-dispute (defendant principal) (skill-id uint) (reason (string-utf8 500)))
    (let (
        (initiator tx-sender)
        (endorsement-data (unwrap! (map-get? endorsements { endorser: initiator, endorsee: defendant, skill-id: skill-id }) err-not-found))
        (defendant-profile (unwrap! (map-get? profiles defendant) err-not-found))
        (dispute-id (+ (var-get dispute-nonce) u1))
        (dispute-fee (var-get dispute-resolution-fee))
    )
        (asserts! (not (var-get contract-paused)) err-unauthorized)
        (asserts! (get is-active endorsement-data) err-invalid-dispute)
        
        ;; Pay dispute fee
        (try! (stx-transfer? dispute-fee initiator (as-contract tx-sender)))
        
        ;; Create dispute record
        (map-set disputes dispute-id {
            initiator: initiator,
            defendant: defendant,
            skill-id: skill-id,
            reason: reason,
            stake-amount: (get stake-amount endorsement-data),
            status: "pending",
            created-at: stacks-block-height,
            resolved-at: none
        })
        
        ;; Update defendant's active disputes count
        (map-set profiles defendant
            (merge defendant-profile {
                active-disputes: (+ (get active-disputes defendant-profile) u1)
            })
        )
        
        (var-set dispute-nonce dispute-id)
        (ok dispute-id)
    )
)

;; Resolve dispute (contract owner only for this version - could be DAO in future)
(define-public (resolve-dispute (dispute-id uint) (in-favor-of-initiator bool))
    (let (
        (dispute-data (unwrap! (map-get? disputes dispute-id) err-not-found))
        (initiator (get initiator dispute-data))
        (defendant (get defendant dispute-data))
        (skill-id (get skill-id dispute-data))
        (stake-amount (get stake-amount dispute-data))
        (defendant-profile (unwrap! (map-get? profiles defendant) err-not-found))
        (skill-data (unwrap! (map-get? user-skills { user: defendant, skill-id: skill-id }) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (is-eq (get status dispute-data) "pending") err-invalid-dispute)
        
        (if in-favor-of-initiator
            (begin
                ;; Return stake to initiator
                (try! (as-contract (stx-transfer? stake-amount tx-sender initiator)))
                
                ;; Deactivate endorsement
                (map-set endorsements
                    { endorser: initiator, endorsee: defendant, skill-id: skill-id }
                    (merge (unwrap-panic (map-get? endorsements { endorser: initiator, endorsee: defendant, skill-id: skill-id }))
                        { is-active: false }
                    )
                )
                
                ;; Update skill endorsement count
                (map-set user-skills
                    { user: defendant, skill-id: skill-id }
                    (merge skill-data {
                        endorsement-count: (if (> (get endorsement-count skill-data) u0)
                            (- (get endorsement-count skill-data) u1)
                            u0
                        )
                    })
                )
                
                ;; Penalize defendant's reputation
                (map-set profiles defendant
                    (merge defendant-profile {
                        reputation-score: (if (> (get reputation-score defendant-profile) (/ stake-amount u50000))
                            (- (get reputation-score defendant-profile) (/ stake-amount u50000))
                            u0
                        ),
                        active-disputes: (if (> (get active-disputes defendant-profile) u0)
                            (- (get active-disputes defendant-profile) u1)
                            u0
                        )
                    })
                )
            )
            (begin
                ;; Dispute rejected - defendant keeps reputation, initiator loses dispute fee
                (map-set profiles defendant
                    (merge defendant-profile {
                        active-disputes: (if (> (get active-disputes defendant-profile) u0)
                            (- (get active-disputes defendant-profile) u1)
                            u0
                        )
                    })
                )
            )
        )
        
        ;; Mark dispute as resolved
        (map-set disputes dispute-id
            (merge dispute-data {
                status: "resolved",
                resolved-at: (some stacks-block-height)
            })
        )
        
        (ok true)
    )
)

;; Withdraw stake from endorsement (only if no active disputes)
(define-public (withdraw-endorsement (endorsee principal) (skill-id uint))
    (let (
        (endorser tx-sender)
        (endorsement-data (unwrap! (map-get? endorsements { endorser: endorser, endorsee: endorsee, skill-id: skill-id }) err-not-found))
        (endorsee-profile (unwrap! (map-get? profiles endorsee) err-not-found))
        (skill-data (unwrap! (map-get? user-skills { user: endorsee, skill-id: skill-id }) err-not-found))
        (stake-amount (get stake-amount endorsement-data))
    )
        (asserts! (get is-active endorsement-data) err-invalid-dispute)
        (asserts! (is-eq (get active-disputes endorsee-profile) u0) err-dispute-exists)
        
        ;; Return stake to endorser
        (try! (as-contract (stx-transfer? stake-amount tx-sender endorser)))
        
        ;; Deactivate endorsement
        (map-set endorsements
            { endorser: endorser, endorsee: endorsee, skill-id: skill-id }
            (merge endorsement-data { is-active: false })
        )
        
        ;; Update skill endorsement count
        (map-set user-skills
            { user: endorsee, skill-id: skill-id }
            (merge skill-data {
                endorsement-count: (if (> (get endorsement-count skill-data) u0)
                    (- (get endorsement-count skill-data) u1)
                    u0
                )
            })
        )
        
        ;; Adjust reputation score
        (map-set profiles endorsee
            (merge endorsee-profile {
                reputation-score: (if (> (get reputation-score endorsee-profile) (/ stake-amount u100000))
                    (- (get reputation-score endorsee-profile) (/ stake-amount u100000))
                    u0
                ),
                total-endorsements: (if (> (get total-endorsements endorsee-profile) u0)
                    (- (get total-endorsements endorsee-profile) u1)
                    u0
                )
            })
        )
        
        (ok true)
    )
)

;; Admin Functions

(define-public (toggle-contract-pause)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set contract-paused (not (var-get contract-paused)))
        (ok (var-get contract-paused))
    )
)

(define-public (update-dispute-fee (new-fee uint))
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (asserts! (> new-fee u0) err-invalid-amount)
        (var-set dispute-resolution-fee new-fee)
        (ok true)
    )
)

(define-public (verify-profile (user principal))
    (let (
        (profile (unwrap! (map-get? profiles user) err-not-found))
    )
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (map-set profiles user (merge profile { is-verified: true }))
        (ok true)
    )
)