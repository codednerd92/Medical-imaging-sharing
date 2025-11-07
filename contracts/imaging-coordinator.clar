;; Medical Imaging Sharing - Imaging Coordinator Contract
;; Manages secure sharing of medical imaging studies between healthcare facilities

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-params (err u103))
(define-constant err-access-denied (err u104))
(define-constant err-expired (err u105))
(define-constant err-incompatible-format (err u106))

;; Imaging modality types
(define-constant modality-xray u1)
(define-constant modality-mri u2)
(define-constant modality-ct u3)
(define-constant modality-ultrasound u4)
(define-constant modality-pet u5)

;; Study status
(define-constant status-active u1)
(define-constant status-archived u2)
(define-constant status-transferred u3)

;; Transfer request status
(define-constant transfer-pending u1)
(define-constant transfer-approved u2)
(define-constant transfer-rejected u3)
(define-constant transfer-completed u4)

;; Data Variables
(define-data-var study-nonce uint u0)
(define-data-var transfer-request-nonce uint u0)
(define-data-var access-log-nonce uint u0)

;; Data Maps

;; Imaging study registry
(define-map imaging-studies
    { study-id: uint }
    {
        patient-hash: (buff 32),
        originating-facility: principal,
        modality: uint,
        study-date: uint,
        study-hash: (buff 32),
        status: uint,
        created-at: uint,
        metadata-uri: (string-ascii 256)
    }
)

;; Access permissions for imaging studies
(define-map study-access-permissions
    { study-id: uint, accessor: principal }
    {
        granted-by: principal,
        granted-at: uint,
        expires-at: uint,
        access-level: uint,
        is-active: bool
    }
)

;; Facility format capabilities
(define-map facility-capabilities
    { facility: principal, format-type: (string-ascii 64) }
    {
        supported: bool,
        verified-at: uint,
        verification-authority: principal
    }
)

;; Transfer requests between facilities
(define-map transfer-requests
    { request-id: uint }
    {
        study-id: uint,
        requesting-facility: principal,
        source-facility: principal,
        requested-at: uint,
        status: uint,
        resolved-at: uint,
        resolved-by: principal
    }
)

;; Access audit log
(define-map access-logs
    { log-id: uint }
    {
        study-id: uint,
        accessor: principal,
        access-type: (string-ascii 64),
        accessed-at: uint,
        ip-hash: (buff 32)
    }
)

;; Facility registration
(define-map registered-facilities
    { facility: principal }
    {
        facility-name: (string-ascii 128),
        facility-type: (string-ascii 64),
        registered-at: uint,
        is-active: bool,
        license-number: (string-ascii 128)
    }
)

;; Patient consent registry
(define-map patient-consents
    { patient-hash: (buff 32), facility: principal }
    {
        consent-given: bool,
        consented-at: uint,
        expires-at: uint
    }
)

;; Read-only functions

;; Get imaging study details
(define-read-only (get-imaging-study (study-id uint))
    (map-get? imaging-studies { study-id: study-id })
)

;; Check if accessor has permission to view study
(define-read-only (has-study-access (study-id uint) (accessor principal))
    (match (map-get? study-access-permissions { study-id: study-id, accessor: accessor })
        permission (and 
            (get is-active permission)
            (< block-height (get expires-at permission))
        )
        false
    )
)

;; Get facility capabilities for a format
(define-read-only (get-facility-capability (facility principal) (format-type (string-ascii 64)))
    (map-get? facility-capabilities { facility: facility, format-type: format-type })
)

;; Get transfer request details
(define-read-only (get-transfer-request (request-id uint))
    (map-get? transfer-requests { request-id: request-id })
)

;; Get facility registration details
(define-read-only (get-facility-info (facility principal))
    (map-get? registered-facilities { facility: facility })
)

;; Check patient consent
(define-read-only (has-patient-consent (patient-hash (buff 32)) (facility principal))
    (match (map-get? patient-consents { patient-hash: patient-hash, facility: facility })
        consent (and 
            (get consent-given consent)
            (< block-height (get expires-at consent))
        )
        false
    )
)

;; Get access log entry
(define-read-only (get-access-log (log-id uint))
    (map-get? access-logs { log-id: log-id })
)

;; Public functions

;; Register a healthcare facility
(define-public (register-facility 
    (facility-name (string-ascii 128))
    (facility-type (string-ascii 64))
    (license-number (string-ascii 128))
)
    (let
        (
            (facility tx-sender)
        )
        (asserts! (is-none (map-get? registered-facilities { facility: facility })) err-already-exists)
        (ok (map-set registered-facilities
            { facility: facility }
            {
                facility-name: facility-name,
                facility-type: facility-type,
                registered-at: block-height,
                is-active: true,
                license-number: license-number
            }
        ))
    )
)

;; Register a new imaging study
(define-public (register-imaging-study
    (patient-hash (buff 32))
    (modality uint)
    (study-date uint)
    (study-hash (buff 32))
    (metadata-uri (string-ascii 256))
)
    (let
        (
            (new-study-id (+ (var-get study-nonce) u1))
            (facility tx-sender)
        )
        (asserts! (is-some (map-get? registered-facilities { facility: facility })) err-unauthorized)
        (asserts! (<= modality modality-pet) err-invalid-params)
        (asserts! (> modality u0) err-invalid-params)
        
        (map-set imaging-studies
            { study-id: new-study-id }
            {
                patient-hash: patient-hash,
                originating-facility: facility,
                modality: modality,
                study-date: study-date,
                study-hash: study-hash,
                status: status-active,
                created-at: block-height,
                metadata-uri: metadata-uri
            }
        )
        
        ;; Grant access to originating facility
        (map-set study-access-permissions
            { study-id: new-study-id, accessor: facility }
            {
                granted-by: facility,
                granted-at: block-height,
                expires-at: (+ block-height u52560), ;; ~1 year
                access-level: u3, ;; Full access
                is-active: true
            }
        )
        
        (var-set study-nonce new-study-id)
        (ok new-study-id)
    )
)

;; Grant access to a study
(define-public (grant-study-access
    (study-id uint)
    (accessor principal)
    (access-duration uint)
    (access-level uint)
)
    (let
        (
            (study (unwrap! (map-get? imaging-studies { study-id: study-id }) err-not-found))
            (granter tx-sender)
        )
        ;; Verify granter has access or is originating facility
        (asserts! (or 
            (is-eq granter (get originating-facility study))
            (has-study-access study-id granter)
        ) err-unauthorized)
        
        (ok (map-set study-access-permissions
            { study-id: study-id, accessor: accessor }
            {
                granted-by: granter,
                granted-at: block-height,
                expires-at: (+ block-height access-duration),
                access-level: access-level,
                is-active: true
            }
        ))
    )
)

;; Revoke access to a study
(define-public (revoke-study-access (study-id uint) (accessor principal))
    (let
        (
            (study (unwrap! (map-get? imaging-studies { study-id: study-id }) err-not-found))
            (permission (unwrap! (map-get? study-access-permissions { study-id: study-id, accessor: accessor }) err-not-found))
            (revoker tx-sender)
        )
        ;; Only originating facility or granter can revoke
        (asserts! (or
            (is-eq revoker (get originating-facility study))
            (is-eq revoker (get granted-by permission))
        ) err-unauthorized)
        
        (ok (map-set study-access-permissions
            { study-id: study-id, accessor: accessor }
            (merge permission { is-active: false })
        ))
    )
)

;; Register facility format capability
(define-public (register-format-capability 
    (format-type (string-ascii 64))
    (supported bool)
)
    (let
        (
            (facility tx-sender)
        )
        (asserts! (is-some (map-get? registered-facilities { facility: facility })) err-unauthorized)
        
        (ok (map-set facility-capabilities
            { facility: facility, format-type: format-type }
            {
                supported: supported,
                verified-at: block-height,
                verification-authority: facility
            }
        ))
    )
)

;; Request transfer of imaging study
(define-public (request-study-transfer (study-id uint))
    (let
        (
            (study (unwrap! (map-get? imaging-studies { study-id: study-id }) err-not-found))
            (requesting-facility tx-sender)
            (new-request-id (+ (var-get transfer-request-nonce) u1))
        )
        (asserts! (is-some (map-get? registered-facilities { facility: requesting-facility })) err-unauthorized)
        
        (map-set transfer-requests
            { request-id: new-request-id }
            {
                study-id: study-id,
                requesting-facility: requesting-facility,
                source-facility: (get originating-facility study),
                requested-at: block-height,
                status: transfer-pending,
                resolved-at: u0,
                resolved-by: tx-sender
            }
        )
        
        (var-set transfer-request-nonce new-request-id)
        (ok new-request-id)
    )
)

;; Approve transfer request
(define-public (approve-transfer-request (request-id uint) (access-duration uint))
    (let
        (
            (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-not-found))
            (study (unwrap! (map-get? imaging-studies { study-id: (get study-id request) }) err-not-found))
            (approver tx-sender)
        )
        ;; Only source facility can approve
        (asserts! (is-eq approver (get source-facility request)) err-unauthorized)
        (asserts! (is-eq (get status request) transfer-pending) err-invalid-params)
        
        ;; Grant access to requesting facility
        (try! (grant-study-access 
            (get study-id request)
            (get requesting-facility request)
            access-duration
            u2 ;; Read access
        ))
        
        ;; Update request status
        (ok (map-set transfer-requests
            { request-id: request-id }
            (merge request {
                status: transfer-approved,
                resolved-at: block-height,
                resolved-by: approver
            })
        ))
    )
)

;; Reject transfer request
(define-public (reject-transfer-request (request-id uint))
    (let
        (
            (request (unwrap! (map-get? transfer-requests { request-id: request-id }) err-not-found))
            (rejecter tx-sender)
        )
        ;; Only source facility can reject
        (asserts! (is-eq rejecter (get source-facility request)) err-unauthorized)
        (asserts! (is-eq (get status request) transfer-pending) err-invalid-params)
        
        (ok (map-set transfer-requests
            { request-id: request-id }
            (merge request {
                status: transfer-rejected,
                resolved-at: block-height,
                resolved-by: rejecter
            })
        ))
    )
)

;; Log access to imaging study
(define-public (log-study-access
    (study-id uint)
    (access-type (string-ascii 64))
    (ip-hash (buff 32))
)
    (let
        (
            (accessor tx-sender)
            (new-log-id (+ (var-get access-log-nonce) u1))
        )
        ;; Verify accessor has permission
        (asserts! (has-study-access study-id accessor) err-access-denied)
        
        (map-set access-logs
            { log-id: new-log-id }
            {
                study-id: study-id,
                accessor: accessor,
                access-type: access-type,
                accessed-at: block-height,
                ip-hash: ip-hash
            }
        )
        
        (var-set access-log-nonce new-log-id)
        (ok new-log-id)
    )
)

;; Record patient consent
(define-public (record-patient-consent
    (patient-hash (buff 32))
    (consent-given bool)
    (duration uint)
)
    (let
        (
            (facility tx-sender)
        )
        (asserts! (is-some (map-get? registered-facilities { facility: facility })) err-unauthorized)
        
        (ok (map-set patient-consents
            { patient-hash: patient-hash, facility: facility }
            {
                consent-given: consent-given,
                consented-at: block-height,
                expires-at: (+ block-height duration)
            }
        ))
    )
)

;; Update study status
(define-public (update-study-status (study-id uint) (new-status uint))
    (let
        (
            (study (unwrap! (map-get? imaging-studies { study-id: study-id }) err-not-found))
            (updater tx-sender)
        )
        ;; Only originating facility can update status
        (asserts! (is-eq updater (get originating-facility study)) err-unauthorized)
        (asserts! (<= new-status status-transferred) err-invalid-params)
        (asserts! (> new-status u0) err-invalid-params)
        
        (ok (map-set imaging-studies
            { study-id: study-id }
            (merge study { status: new-status })
        ))
    )
)

