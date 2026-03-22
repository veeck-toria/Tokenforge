;; Tokenforge - Bitcoin Asset Tokenization Bridge
;; Fractionalizes real-world and digital BTC-denominated assets into Stacks tokens
;; Version: 1.0.0

;; ===========================
;; Constants
;; ===========================

(define-constant CONTRACT-OWNER tx-sender)
(define-constant ERR-NOT-OWNER (err u100))
(define-constant ERR-NOT-AUTHORIZED (err u101))
(define-constant ERR-ASSET-NOT-FOUND (err u102))
(define-constant ERR-ASSET-ALREADY-EXISTS (err u103))
(define-constant ERR-INSUFFICIENT-BALANCE (err u104))
(define-constant ERR-INVALID-AMOUNT (err u105))
(define-constant ERR-ASSET-FROZEN (err u106))
(define-constant ERR-ASSET-NOT-FROZEN (err u107))
(define-constant ERR-BRIDGE-PAUSED (err u108))
(define-constant ERR-INVALID-PRICE (err u109))
(define-constant ERR-EXCEEDS-SUPPLY (err u110))
(define-constant ERR-ALREADY-REDEEMED (err u111))
(define-constant ERR-REDEMPTION-NOT-FOUND (err u112))
(define-constant ERR-REDEMPTION-PENDING (err u113))
(define-constant ERR-ORACLE-STALE (err u114))
(define-constant ERR-INVALID-METADATA (err u115))
(define-constant ERR-TRANSFER-BLOCKED (err u116))
(define-constant ERR-ZERO-ADDRESS (err u117))

;; Asset types
(define-constant ASSET-TYPE-REAL-WORLD u1)    ;; Real-world BTC-denominated assets
(define-constant ASSET-TYPE-DIGITAL u2)        ;; Digital BTC-denominated assets
(define-constant ASSET-TYPE-FUND u3)           ;; BTC fund/index tokens

;; Redemption statuses
(define-constant REDEMPTION-STATUS-PENDING u1)
(define-constant REDEMPTION-STATUS-APPROVED u2)
(define-constant REDEMPTION-STATUS-COMPLETED u3)
(define-constant REDEMPTION-STATUS-REJECTED u4)

;; Fee basis points denominator (10000 = 100%)
(define-constant FEE-DENOMINATOR u10000)

;; Max oracle staleness in blocks (~24 hours at ~10 min/block)
(define-constant MAX-ORACLE-AGE u144)

;; ===========================
;; Data Variables
;; ===========================

(define-data-var bridge-paused bool false)
(define-data-var next-asset-id uint u1)
(define-data-var next-redemption-id uint u1)
(define-data-var treasury-address principal CONTRACT-OWNER)
(define-data-var mint-fee-bps uint u50)      ;; 0.5% mint fee
(define-data-var redeem-fee-bps uint u75)    ;; 0.75% redeem fee
(define-data-var transfer-fee-bps uint u10)  ;; 0.1% transfer fee
(define-data-var total-assets-registered uint u0)
(define-data-var total-value-locked uint u0) ;; in satoshis

;; ===========================
;; Data Maps
;; ===========================

;; Registered tokenized assets
(define-map assets
  { asset-id: uint }
  {
    name: (string-ascii 64),
    symbol: (string-ascii 16),
    asset-type: uint,
    total-supply: uint,          ;; total fractions minted
    max-supply: uint,            ;; maximum fractions allowed
    btc-value-sats: uint,        ;; total BTC value in satoshis
    fraction-decimals: uint,     ;; decimal places for fractions
    issuer: principal,           ;; original issuer
    custodian: principal,        ;; custodian/oracle address
    is-frozen: bool,             ;; freeze transfers
    is-redeemable: bool,         ;; allow redemptions
    created-at: uint,            ;; stacks-block-height at creation
    last-price-update: uint,     ;; stacks-block-height of last price update
    metadata-uri: (string-ascii 256)
  }
)

;; Token balances: asset-id + holder -> balance
(define-map balances
  { asset-id: uint, holder: principal }
  { amount: uint }
)

;; Transfer allowances: asset-id + owner + spender -> allowance
(define-map allowances
  { asset-id: uint, owner: principal, spender: principal }
  { amount: uint }
)

;; Redemption requests
(define-map redemptions
  { redemption-id: uint }
  {
    asset-id: uint,
    requester: principal,
    fraction-amount: uint,
    btc-destination: (string-ascii 90), ;; BTC address for redemption
    status: uint,
    requested-at: uint,
    processed-at: uint,
    btc-tx-id: (string-ascii 64),        ;; BTC transaction ID when completed
    fee-paid: uint
  }
)

;; Pending redemptions per user per asset
(define-map user-pending-redemptions
  { asset-id: uint, requester: principal }
  { redemption-id: uint }
)

;; Authorized operators (can act on behalf of any user for specific assets)
(define-map asset-operators
  { asset-id: uint, operator: principal }
  { authorized: bool }
)

;; Whitelist for assets that require KYC
(define-map kyc-whitelist
  { asset-id: uint, user: principal }
  { approved: bool, approved-at: uint }
)

;; Whether an asset requires KYC
(define-map asset-requires-kyc
  { asset-id: uint }
  { required: bool }
)

;; Cumulative fees collected per asset
(define-map asset-fees-collected
  { asset-id: uint }
  { mint-fees: uint, redeem-fees: uint, transfer-fees: uint }
)

;; Custodian BTC price oracles
(define-map btc-price-oracle
  { asset-id: uint }
  {
    price-per-fraction-sats: uint,
    updated-at: uint,
    updater: principal
  }
)

;; ===========================
;; Private Helpers
;; ===========================

(define-private (is-owner)
  (is-eq tx-sender CONTRACT-OWNER)
)

(define-private (is-asset-custodian (asset-id uint))
  (match (map-get? assets { asset-id: asset-id })
    asset (is-eq tx-sender (get custodian asset))
    false
  )
)

(define-private (is-asset-issuer (asset-id uint))
  (match (map-get? assets { asset-id: asset-id })
    asset (is-eq tx-sender (get issuer asset))
    false
  )
)

(define-private (asset-exists (asset-id uint))
  (is-some (map-get? assets { asset-id: asset-id }))
)

(define-private (get-balance (asset-id uint) (holder principal))
  (default-to u0
    (get amount (map-get? balances { asset-id: asset-id, holder: holder }))
  )
)

(define-private (calculate-fee (amount uint) (fee-bps uint))
  (/ (* amount fee-bps) FEE-DENOMINATOR)
)

(define-private (is-kyc-approved (asset-id uint) (user principal))
  (match (map-get? asset-requires-kyc { asset-id: asset-id })
    kyc-config
      (if (get required kyc-config)
        (match (map-get? kyc-whitelist { asset-id: asset-id, user: user })
          entry (get approved entry)
          false
        )
        true
      )
    true
  )
)

(define-private (is-bridge-active)
  (not (var-get bridge-paused))
)

(define-private (credit-balance (asset-id uint) (recipient principal) (amount uint))
  (let ((current-balance (get-balance asset-id recipient)))
    (map-set balances
      { asset-id: asset-id, holder: recipient }
      { amount: (+ current-balance amount) }
    )
  )
)

(define-private (debit-balance (asset-id uint) (sender principal) (amount uint))
  (let ((current-balance (get-balance asset-id sender)))
    (asserts! (>= current-balance amount) ERR-INSUFFICIENT-BALANCE)
    (map-set balances
      { asset-id: asset-id, holder: sender }
      { amount: (- current-balance amount) }
    )
    (ok true)
  )
)

(define-private (record-fee (asset-id uint) (fee-type (string-ascii 8)) (amount uint))
  (let (
    (current (default-to
      { mint-fees: u0, redeem-fees: u0, transfer-fees: u0 }
      (map-get? asset-fees-collected { asset-id: asset-id })
    ))
  )
    (if (is-eq fee-type "mint")
      (map-set asset-fees-collected { asset-id: asset-id }
        (merge current { mint-fees: (+ (get mint-fees current) amount) }))
      (if (is-eq fee-type "redeem")
        (map-set asset-fees-collected { asset-id: asset-id }
          (merge current { redeem-fees: (+ (get redeem-fees current) amount) }))
        (map-set asset-fees-collected { asset-id: asset-id }
          (merge current { transfer-fees: (+ (get transfer-fees current) amount) }))
      )
    )
  )
)

;; ===========================
;; Read-Only Functions
;; ===========================

;; Get asset details
(define-read-only (get-asset (asset-id uint))
  (map-get? assets { asset-id: asset-id })
)

;; Get token balance for a holder
(define-read-only (get-token-balance (asset-id uint) (holder principal))
  (get-balance asset-id holder)
)

;; Get transfer allowance
(define-read-only (get-allowance (asset-id uint) (owner principal) (spender principal))
  (default-to u0
    (get amount (map-get? allowances { asset-id: asset-id, owner: owner, spender: spender }))
  )
)

;; Get redemption request details
(define-read-only (get-redemption (redemption-id uint))
  (map-get? redemptions { redemption-id: redemption-id })
)

;; Get user pending redemption for an asset
(define-read-only (get-pending-redemption (asset-id uint) (requester principal))
  (map-get? user-pending-redemptions { asset-id: asset-id, requester: requester })
)

;; Get oracle price info
(define-read-only (get-oracle-price (asset-id uint))
  (map-get? btc-price-oracle { asset-id: asset-id })
)

;; Check if oracle price is fresh
(define-read-only (is-price-fresh (asset-id uint))
  (match (map-get? btc-price-oracle { asset-id: asset-id })
    oracle-data
      (<= (- stacks-block-height (get updated-at oracle-data)) MAX-ORACLE-AGE)
    false
  )
)

;; Get fees collected for an asset
(define-read-only (get-fees-collected (asset-id uint))
  (default-to
    { mint-fees: u0, redeem-fees: u0, transfer-fees: u0 }
    (map-get? asset-fees-collected { asset-id: asset-id })
  )
)

;; Check KYC status
(define-read-only (get-kyc-status (asset-id uint) (user principal))
  (is-kyc-approved asset-id user)
)

;; Check if asset operator is authorized
(define-read-only (is-operator-authorized (asset-id uint) (operator principal))
  (default-to false
    (get authorized (map-get? asset-operators { asset-id: asset-id, operator: operator }))
  )
)

;; Get bridge status
(define-read-only (get-bridge-status)
  {
    paused: (var-get bridge-paused),
    total-assets: (var-get total-assets-registered),
    total-value-locked-sats: (var-get total-value-locked),
    mint-fee-bps: (var-get mint-fee-bps),
    redeem-fee-bps: (var-get redeem-fee-bps),
    transfer-fee-bps: (var-get transfer-fee-bps),
    treasury: (var-get treasury-address)
  }
)

;; Calculate mint fee for a given amount
(define-read-only (estimate-mint-fee (amount uint))
  (calculate-fee amount (var-get mint-fee-bps))
)

;; Calculate redeem fee for a given amount
(define-read-only (estimate-redeem-fee (amount uint))
  (calculate-fee amount (var-get redeem-fee-bps))
)

;; Calculate transfer fee for a given amount
(define-read-only (estimate-transfer-fee (amount uint))
  (calculate-fee amount (var-get transfer-fee-bps))
)

;; Get value of fractions in satoshis
(define-read-only (get-fraction-value-sats (asset-id uint) (fraction-amount uint))
  (match (map-get? btc-price-oracle { asset-id: asset-id })
    oracle-data
      (some (* fraction-amount (get price-per-fraction-sats oracle-data)))
    none
  )
)

;; Get next asset ID
(define-read-only (get-next-asset-id)
  (var-get next-asset-id)
)

;; Get next redemption ID
(define-read-only (get-next-redemption-id)
  (var-get next-redemption-id)
)

;; ===========================
;; Asset Registration
;; ===========================

;; Register a new tokenized asset
(define-public (register-asset
  (name (string-ascii 64))
  (symbol (string-ascii 16))
  (asset-type uint)
  (max-supply uint)
  (btc-value-sats uint)
  (fraction-decimals uint)
  (custodian principal)
  (is-redeemable bool)
  (metadata-uri (string-ascii 256))
)
  (let (
    (asset-id (var-get next-asset-id))
  )
    (asserts! (is-bridge-active) ERR-BRIDGE-PAUSED)
    (asserts! (> (len name) u0) ERR-INVALID-METADATA)
    (asserts! (> (len symbol) u0) ERR-INVALID-METADATA)
    (asserts! (> max-supply u0) ERR-INVALID-AMOUNT)
    (asserts! (> btc-value-sats u0) ERR-INVALID-PRICE)
    (asserts! (or (is-eq asset-type ASSET-TYPE-REAL-WORLD)
                  (is-eq asset-type ASSET-TYPE-DIGITAL)
                  (is-eq asset-type ASSET-TYPE-FUND))
              ERR-INVALID-METADATA)
    (asserts! (not (is-eq custodian (as-contract tx-sender))) ERR-ZERO-ADDRESS)

    (map-set assets
      { asset-id: asset-id }
      {
        name: name,
        symbol: symbol,
        asset-type: asset-type,
        total-supply: u0,
        max-supply: max-supply,
        btc-value-sats: btc-value-sats,
        fraction-decimals: fraction-decimals,
        issuer: tx-sender,
        custodian: custodian,
        is-frozen: false,
        is-redeemable: is-redeemable,
        created-at: stacks-block-height,
        last-price-update: stacks-block-height,
        metadata-uri: metadata-uri
      }
    )

    (map-set asset-requires-kyc { asset-id: asset-id } { required: false })
    (var-set next-asset-id (+ asset-id u1))
    (var-set total-assets-registered (+ (var-get total-assets-registered) u1))
    (var-set total-value-locked (+ (var-get total-value-locked) btc-value-sats))

    (ok asset-id)
  )
)

;; Update asset metadata URI (issuer or owner only)
(define-public (update-asset-metadata (asset-id uint) (metadata-uri (string-ascii 256)))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (or (is-owner) (is-eq tx-sender (get issuer asset))) ERR-NOT-AUTHORIZED)
    (map-set assets { asset-id: asset-id }
      (merge asset { metadata-uri: metadata-uri })
    )
    (ok true)
  )
)

;; Update asset max supply (owner only)
(define-public (update-max-supply (asset-id uint) (new-max-supply uint))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (> new-max-supply (get total-supply asset)) ERR-INVALID-AMOUNT)
    (map-set assets { asset-id: asset-id }
      (merge asset { max-supply: new-max-supply })
    )
    (ok true)
  )
)

;; ===========================
;; Oracle / Price Updates
;; ===========================

;; Update BTC price per fraction (custodian only)
(define-public (update-oracle-price (asset-id uint) (price-per-fraction-sats uint))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (is-bridge-active) ERR-BRIDGE-PAUSED)
    (asserts! (or (is-asset-custodian asset-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (> price-per-fraction-sats u0) ERR-INVALID-PRICE)

    (map-set btc-price-oracle
      { asset-id: asset-id }
      {
        price-per-fraction-sats: price-per-fraction-sats,
        updated-at: stacks-block-height,
        updater: tx-sender
      }
    )
    (map-set assets { asset-id: asset-id }
      (merge asset { last-price-update: stacks-block-height })
    )
    (ok true)
  )
)

;; ===========================
;; Minting
;; ===========================

;; Mint fractions of a tokenized asset (custodian or owner)
(define-public (mint-fractions
  (asset-id uint)
  (recipient principal)
  (amount uint)
)
  (let (
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND))
    (fee (calculate-fee amount (var-get mint-fee-bps)))
    (net-amount (- amount fee))
  )
    (asserts! (is-bridge-active) ERR-BRIDGE-PAUSED)
    (asserts! (or (is-asset-custodian asset-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get is-frozen asset)) ERR-ASSET-FROZEN)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (<= (+ (get total-supply asset) amount) (get max-supply asset)) ERR-EXCEEDS-SUPPLY)
    (asserts! (not (is-eq recipient (as-contract tx-sender))) ERR-ZERO-ADDRESS)
    (asserts! (is-kyc-approved asset-id recipient) ERR-NOT-AUTHORIZED)

    ;; Credit net amount to recipient
    (credit-balance asset-id recipient net-amount)

    ;; Credit fees to treasury
    (if (> fee u0)
      (begin
        (credit-balance asset-id (var-get treasury-address) fee)
        (record-fee asset-id "mint" fee)
      )
      true
    )

    ;; Update total supply
    (map-set assets { asset-id: asset-id }
      (merge asset { total-supply: (+ (get total-supply asset) amount) })
    )

    (ok net-amount)
  )
)

;; ===========================
;; Burning
;; ===========================

;; Burn fractions (holder can burn their own, custodian/owner can burn from any)
(define-public (burn-fractions (asset-id uint) (from principal) (amount uint))
  (let (
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND))
  )
    (asserts! (is-bridge-active) ERR-BRIDGE-PAUSED)
    (asserts! (or
      (is-eq tx-sender from)
      (is-asset-custodian asset-id)
      (is-owner)
    ) ERR-NOT-AUTHORIZED)
    (asserts! (not (get is-frozen asset)) ERR-ASSET-FROZEN)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)

    (try! (debit-balance asset-id from amount))

    ;; Update total supply
    (map-set assets { asset-id: asset-id }
      (merge asset { total-supply: (- (get total-supply asset) amount) })
    )

    (ok true)
  )
)

;; ===========================
;; Transfers
;; ===========================

;; Transfer fractions between holders
(define-public (transfer-fractions
  (asset-id uint)
  (from principal)
  (to principal)
  (amount uint)
)
  (let (
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND))
    (fee (calculate-fee amount (var-get transfer-fee-bps)))
    (net-amount (- amount fee))
  )
    (asserts! (is-bridge-active) ERR-BRIDGE-PAUSED)
    (asserts! (not (get is-frozen asset)) ERR-ASSET-FROZEN)
    (asserts! (> amount u0) ERR-INVALID-AMOUNT)
    (asserts! (not (is-eq to (as-contract tx-sender))) ERR-ZERO-ADDRESS)
    (asserts! (is-kyc-approved asset-id to) ERR-NOT-AUTHORIZED)

    ;; Verify sender authorization
    (asserts! (or
      (is-eq tx-sender from)
      (>= (get-allowance asset-id from tx-sender) amount)
      (is-operator-authorized asset-id tx-sender)
    ) ERR-NOT-AUTHORIZED)

    ;; Consume allowance if using delegated spend (not direct and not operator)
    (if (and
      (not (is-eq tx-sender from))
      (not (is-operator-authorized asset-id tx-sender))
    )
      (let ((current-allowance (get-allowance asset-id from tx-sender)))
        (map-set allowances
          { asset-id: asset-id, owner: from, spender: tx-sender }
          { amount: (- current-allowance amount) }
        )
      )
      true
    )

    ;; Debit sender
    (try! (debit-balance asset-id from amount))

    ;; Credit recipient net amount
    (credit-balance asset-id to net-amount)

    ;; Credit fees to treasury
    (if (> fee u0)
      (begin
        (credit-balance asset-id (var-get treasury-address) fee)
        (record-fee asset-id "transfer" fee)
      )
      true
    )

    (ok net-amount)
  )
)

;; Approve spender allowance
(define-public (approve-spender
  (asset-id uint)
  (spender principal)
  (amount uint)
)
  (begin
    (asserts! (asset-exists asset-id) ERR-ASSET-NOT-FOUND)
    (asserts! (not (is-eq spender (as-contract tx-sender))) ERR-ZERO-ADDRESS)
    (map-set allowances
      { asset-id: asset-id, owner: tx-sender, spender: spender }
      { amount: amount }
    )
    (ok true)
  )
)

;; Revoke spender allowance
(define-public (revoke-spender (asset-id uint) (spender principal))
  (begin
    (asserts! (asset-exists asset-id) ERR-ASSET-NOT-FOUND)
    (map-set allowances
      { asset-id: asset-id, owner: tx-sender, spender: spender }
      { amount: u0 }
    )
    (ok true)
  )
)

;; ===========================
;; Redemptions
;; ===========================

;; Request redemption of fractions back to BTC
(define-public (request-redemption
  (asset-id uint)
  (fraction-amount uint)
  (btc-destination (string-ascii 90))
)
  (let (
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND))
    (redemption-id (var-get next-redemption-id))
    (fee (calculate-fee fraction-amount (var-get redeem-fee-bps)))
    (net-fractions (- fraction-amount fee))
  )
    (asserts! (is-bridge-active) ERR-BRIDGE-PAUSED)
    (asserts! (get is-redeemable asset) ERR-NOT-AUTHORIZED)
    (asserts! (not (get is-frozen asset)) ERR-ASSET-FROZEN)
    (asserts! (> fraction-amount u0) ERR-INVALID-AMOUNT)
    (asserts! (> (len btc-destination) u0) ERR-INVALID-METADATA)
    (asserts! (is-none (map-get? user-pending-redemptions { asset-id: asset-id, requester: tx-sender }))
              ERR-REDEMPTION-PENDING)
    (asserts! (is-kyc-approved asset-id tx-sender) ERR-NOT-AUTHORIZED)

    ;; Lock fractions by debiting from holder
    (try! (debit-balance asset-id tx-sender fraction-amount))

    ;; Send fee fractions to treasury
    (if (> fee u0)
      (begin
        (credit-balance asset-id (var-get treasury-address) fee)
        (record-fee asset-id "redeem" fee)
      )
      true
    )

    ;; Create redemption record
    (map-set redemptions
      { redemption-id: redemption-id }
      {
        asset-id: asset-id,
        requester: tx-sender,
        fraction-amount: net-fractions,
        btc-destination: btc-destination,
        status: REDEMPTION-STATUS-PENDING,
        requested-at: stacks-block-height,
        processed-at: u0,
        btc-tx-id: "",
        fee-paid: fee
      }
    )

    (map-set user-pending-redemptions
      { asset-id: asset-id, requester: tx-sender }
      { redemption-id: redemption-id }
    )

    (var-set next-redemption-id (+ redemption-id u1))

    (ok redemption-id)
  )
)

;; Approve and process a redemption request (custodian or owner)
(define-public (process-redemption
  (redemption-id uint)
  (btc-tx-id (string-ascii 64))
  (approved bool)
)
  (let (
    (redemption (unwrap! (map-get? redemptions { redemption-id: redemption-id }) ERR-REDEMPTION-NOT-FOUND))
    (asset-id (get asset-id redemption))
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND))
  )
    (asserts! (or (is-asset-custodian asset-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status redemption) REDEMPTION-STATUS-PENDING) ERR-ALREADY-REDEEMED)

    (if approved
      (begin
        ;; Mark as completed and burn the fractions from total supply
        (map-set redemptions { redemption-id: redemption-id }
          (merge redemption {
            status: REDEMPTION-STATUS-COMPLETED,
            processed-at: stacks-block-height,
            btc-tx-id: btc-tx-id
          })
        )
        (map-set assets { asset-id: asset-id }
          (merge asset {
            total-supply: (- (get total-supply asset) (get fraction-amount redemption))
          })
        )
      )
      (begin
        ;; Rejected - refund fractions back to requester
        (map-set redemptions { redemption-id: redemption-id }
          (merge redemption {
            status: REDEMPTION-STATUS-REJECTED,
            processed-at: stacks-block-height
          })
        )
        (credit-balance asset-id (get requester redemption) (get fraction-amount redemption))
      )
    )

    ;; Clear pending redemption entry
    (map-delete user-pending-redemptions
      { asset-id: asset-id, requester: (get requester redemption) }
    )

    (ok approved)
  )
)

;; Cancel a pending redemption (requester or owner)
(define-public (cancel-redemption (redemption-id uint))
  (let (
    (redemption (unwrap! (map-get? redemptions { redemption-id: redemption-id }) ERR-REDEMPTION-NOT-FOUND))
    (asset-id (get asset-id redemption))
  )
    (asserts! (or (is-eq tx-sender (get requester redemption)) (is-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (is-eq (get status redemption) REDEMPTION-STATUS-PENDING) ERR-ALREADY-REDEEMED)

    ;; Refund fractions (net of fee already sent to treasury)
    (credit-balance asset-id (get requester redemption) (get fraction-amount redemption))

    (map-set redemptions { redemption-id: redemption-id }
      (merge redemption {
        status: REDEMPTION-STATUS-REJECTED,
        processed-at: stacks-block-height
      })
    )

    (map-delete user-pending-redemptions
      { asset-id: asset-id, requester: (get requester redemption) }
    )

    (ok true)
  )
)

;; ===========================
;; KYC Management
;; ===========================

;; Enable or disable KYC requirement for an asset
(define-public (set-asset-kyc-required (asset-id uint) (required bool))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (or (is-owner) (is-eq tx-sender (get issuer asset))) ERR-NOT-AUTHORIZED)
    (map-set asset-requires-kyc { asset-id: asset-id } { required: required })
    (ok true)
  )
)

;; Approve KYC for a user on an asset (custodian or owner)
(define-public (approve-kyc (asset-id uint) (user principal))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (or (is-asset-custodian asset-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (map-set kyc-whitelist
      { asset-id: asset-id, user: user }
      { approved: true, approved-at: stacks-block-height }
    )
    (ok true)
  )
)

;; Revoke KYC for a user on an asset (custodian or owner)
(define-public (revoke-kyc (asset-id uint) (user principal))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (or (is-asset-custodian asset-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (map-set kyc-whitelist
      { asset-id: asset-id, user: user }
      { approved: false, approved-at: stacks-block-height }
    )
    (ok true)
  )
)

;; ===========================
;; Operator Management
;; ===========================

;; Authorize or deauthorize a global operator for a specific asset
(define-public (set-asset-operator (asset-id uint) (operator principal) (authorized bool))
  (begin
    (asserts! (asset-exists asset-id) ERR-ASSET-NOT-FOUND)
    (asserts! (or (is-owner) (is-asset-custodian asset-id)) ERR-NOT-AUTHORIZED)
    (asserts! (not (is-eq operator (as-contract tx-sender))) ERR-ZERO-ADDRESS)
    (map-set asset-operators
      { asset-id: asset-id, operator: operator }
      { authorized: authorized }
    )
    (ok true)
  )
)

;; ===========================
;; Asset Freeze / Unfreeze
;; ===========================

;; Freeze an asset (halt all transfers and mints)
(define-public (freeze-asset (asset-id uint))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (or (is-owner) (is-asset-custodian asset-id)) ERR-NOT-AUTHORIZED)
    (asserts! (not (get is-frozen asset)) ERR-ASSET-FROZEN)
    (map-set assets { asset-id: asset-id }
      (merge asset { is-frozen: true })
    )
    (ok true)
  )
)

;; Unfreeze an asset
(define-public (unfreeze-asset (asset-id uint))
  (let ((asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND)))
    (asserts! (or (is-owner) (is-asset-custodian asset-id)) ERR-NOT-AUTHORIZED)
    (asserts! (get is-frozen asset) ERR-ASSET-NOT-FROZEN)
    (map-set assets { asset-id: asset-id }
      (merge asset { is-frozen: false })
    )
    (ok true)
  )
)

;; ===========================
;; Admin Functions
;; ===========================

;; Pause the entire bridge
(define-public (pause-bridge)
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set bridge-paused true)
    (ok true)
  )
)

;; Resume the bridge
(define-public (resume-bridge)
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (var-set bridge-paused false)
    (ok true)
  )
)

;; Update treasury address
(define-public (set-treasury (new-treasury principal))
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    (asserts! (not (is-eq new-treasury (as-contract tx-sender))) ERR-ZERO-ADDRESS)
    (var-set treasury-address new-treasury)
    (ok true)
  )
)

;; Update fee rates in basis points (owner only, max 5% each)
(define-public (set-fees
  (new-mint-fee-bps uint)
  (new-redeem-fee-bps uint)
  (new-transfer-fee-bps uint)
)
  (begin
    (asserts! (is-owner) ERR-NOT-OWNER)
    ;; Cap all fees at 5% (500 bps)
    (asserts! (<= new-mint-fee-bps u500) ERR-INVALID-AMOUNT)
    (asserts! (<= new-redeem-fee-bps u500) ERR-INVALID-AMOUNT)
    (asserts! (<= new-transfer-fee-bps u500) ERR-INVALID-AMOUNT)
    (var-set mint-fee-bps new-mint-fee-bps)
    (var-set redeem-fee-bps new-redeem-fee-bps)
    (var-set transfer-fee-bps new-transfer-fee-bps)
    (ok true)
  )
)

;; Update total BTC value for an asset and adjust global TVL (custodian or owner)
(define-public (update-tvl (asset-id uint) (new-btc-value-sats uint))
  (let (
    (asset (unwrap! (map-get? assets { asset-id: asset-id }) ERR-ASSET-NOT-FOUND))
    (old-value (get btc-value-sats asset))
  )
    (asserts! (or (is-asset-custodian asset-id) (is-owner)) ERR-NOT-AUTHORIZED)
    (asserts! (> new-btc-value-sats u0) ERR-INVALID-PRICE)

    (map-set assets { asset-id: asset-id }
      (merge asset { btc-value-sats: new-btc-value-sats })
    )

    ;; Adjust global TVL tracking
    (if (> new-btc-value-sats old-value)
      (var-set total-value-locked (+ (var-get total-value-locked) (- new-btc-value-sats old-value)))
      (var-set total-value-locked (- (var-get total-value-locked) (- old-value new-btc-value-sats)))
    )

    (ok true)
  )
)
