;; title: glucose-testing-coordinator
;; version: 1.0.0
;; summary: Hospital bedside glucose meter management and quality control system
;; description: Manage bedside meters, train nursing staff, conduct competency assessments, monitor quality control, and ensure accurate results

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-not-certified (err u103))
(define-constant err-meter-inactive (err u104))
(define-constant err-qc-failed (err u105))
(define-constant err-qc-expired (err u106))
(define-constant err-already-exists (err u107))
(define-constant err-invalid-value (err u108))
(define-constant err-certification-expired (err u109))

;; QC Status
(define-constant qc-passed u1)
(define-constant qc-failed u2)
(define-constant qc-pending u3)

;; Meter Status
(define-constant meter-active u1)
(define-constant meter-inactive u2)
(define-constant meter-maintenance u3)

;; Data Variables
(define-data-var meter-counter uint u0)
(define-data-var operator-counter uint u0)
(define-data-var qc-test-counter uint u0)
(define-data-var patient-test-counter uint u0)
(define-data-var certification-validity-period uint u8760) ;; ~365 days in blocks
(define-data-var qc-validity-period uint u144) ;; ~24 hours in blocks
(define-data-var training-required-score uint u80) ;; 80% passing score

;; Data Maps
(define-map glucose-meters
  { meter-id: uint }
  {
    serial-number: (string-ascii 50),
    location: (string-ascii 100),
    manufacturer: (string-ascii 50),
    model: (string-ascii 50),
    registered-at: uint,
    last-calibration: uint,
    last-qc: (optional uint),
    status: uint,
    total-tests: uint
  }
)

(define-map operators
  { operator-id: uint }
  {
    staff-id: (string-ascii 50),
    name: (string-ascii 100),
    principal: principal,
    training-completed: bool,
    training-date: (optional uint),
    competency-assessed: bool,
    competency-date: (optional uint),
    certification-expiry: (optional uint),
    total-tests-performed: uint,
    registered-at: uint
  }
)

(define-map training-records
  { operator-id: uint, training-session: uint }
  {
    instructor: principal,
    training-date: uint,
    assessment-score: uint,
    passed: bool,
    notes: (string-ascii 200)
  }
)

(define-map qc-results
  { qc-test-id: uint }
  {
    meter-id: uint,
    operator-id: uint,
    test-date: uint,
    control-level: (string-ascii 20),
    expected-min: uint,
    expected-max: uint,
    actual-value: uint,
    result: uint,
    notes: (string-ascii 200)
  }
)

(define-map patient-tests
  { test-id: uint }
  {
    patient-id: (string-ascii 50),
    operator-id: uint,
    meter-id: uint,
    test-date: uint,
    glucose-value: uint,
    qc-test-id: (optional uint),
    notes: (string-ascii 200)
  }
)

(define-map operator-by-principal
  { principal: principal }
  { operator-id: uint }
)

(define-map meter-qc-status
  { meter-id: uint }
  { last-qc-date: uint, last-qc-result: uint }
)

;; Private Functions

;; Check if caller is contract owner
(define-private (is-contract-owner)
  (is-eq tx-sender contract-owner)
)

;; Check if operator is certified and current
(define-private (is-operator-certified (operator-id uint))
  (let
    (
      (operator (unwrap! (map-get? operators { operator-id: operator-id }) false))
      (expiry (unwrap! (get certification-expiry operator) false))
    )
    (and
      (get competency-assessed operator)
      (> expiry block-height)
    )
  )
)

;; Check if meter has valid QC
(define-private (has-valid-qc (meter-id uint))
  (match (map-get? meter-qc-status { meter-id: meter-id })
    qc-status
      (and
        (is-eq (get last-qc-result qc-status) qc-passed)
        (> (+ (get last-qc-date qc-status) (var-get qc-validity-period)) block-height)
      )
    false
  )
)

;; Validate glucose value is within reasonable range
(define-private (is-valid-glucose-value (value uint))
  (and (>= value u20) (<= value u600))
)

;; Public Functions

;; Register a new glucose meter
(define-public (register-meter
  (serial-number (string-ascii 50))
  (location (string-ascii 100))
  (manufacturer (string-ascii 50))
  (model (string-ascii 50))
  )
  (let
    (
      (meter-id (+ (var-get meter-counter) u1))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (map-set glucose-meters
      { meter-id: meter-id }
      {
        serial-number: serial-number,
        location: location,
        manufacturer: manufacturer,
        model: model,
        registered-at: block-height,
        last-calibration: block-height,
        last-qc: none,
        status: meter-active,
        total-tests: u0
      }
    )
    (var-set meter-counter meter-id)
    (ok meter-id)
  )
)

;; Register a new operator
(define-public (register-operator
  (staff-id (string-ascii 50))
  (name (string-ascii 100))
  (operator-principal principal)
  )
  (let
    (
      (operator-id (+ (var-get operator-counter) u1))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (is-none (map-get? operator-by-principal { principal: operator-principal })) err-already-exists)
    (map-set operators
      { operator-id: operator-id }
      {
        staff-id: staff-id,
        name: name,
        principal: operator-principal,
        training-completed: false,
        training-date: none,
        competency-assessed: false,
        competency-date: none,
        certification-expiry: none,
        total-tests-performed: u0,
        registered-at: block-height
      }
    )
    (map-set operator-by-principal
      { principal: operator-principal }
      { operator-id: operator-id }
    )
    (var-set operator-counter operator-id)
    (ok operator-id)
  )
)

;; Record training completion
(define-public (record-training
  (operator-id uint)
  (training-session uint)
  (assessment-score uint)
  (notes (string-ascii 200))
  )
  (let
    (
      (operator (unwrap! (map-get? operators { operator-id: operator-id }) err-not-found))
      (passed (>= assessment-score (var-get training-required-score)))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (<= assessment-score u100) err-invalid-value)
    
    ;; Record training
    (map-set training-records
      { operator-id: operator-id, training-session: training-session }
      {
        instructor: tx-sender,
        training-date: block-height,
        assessment-score: assessment-score,
        passed: passed,
        notes: notes
      }
    )
    
    ;; Update operator if passed
    (if passed
      (map-set operators
        { operator-id: operator-id }
        (merge operator {
          training-completed: true,
          training-date: (some block-height)
        })
      )
      true
    )
    
    (ok passed)
  )
)

;; Conduct competency assessment
(define-public (conduct-competency-assessment
  (operator-id uint)
  (assessment-score uint)
  )
  (let
    (
      (operator (unwrap! (map-get? operators { operator-id: operator-id }) err-not-found))
      (passed (>= assessment-score (var-get training-required-score)))
      (expiry (+ block-height (var-get certification-validity-period)))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (get training-completed operator) err-not-certified)
    (asserts! (<= assessment-score u100) err-invalid-value)
    
    (if passed
      (begin
        (map-set operators
          { operator-id: operator-id }
          (merge operator {
            competency-assessed: true,
            competency-date: (some block-height),
            certification-expiry: (some expiry)
          })
        )
        (ok true)
      )
      (ok false)
    )
  )
)

;; Record QC test result
(define-public (record-qc-result
  (meter-id uint)
  (control-level (string-ascii 20))
  (expected-min uint)
  (expected-max uint)
  (actual-value uint)
  (notes (string-ascii 200))
  )
  (let
    (
      (qc-test-id (+ (var-get qc-test-counter) u1))
      (meter (unwrap! (map-get? glucose-meters { meter-id: meter-id }) err-not-found))
      (operator-lookup (unwrap! (map-get? operator-by-principal { principal: tx-sender }) err-unauthorized))
      (operator-id (get operator-id operator-lookup))
      (passed (and (>= actual-value expected-min) (<= actual-value expected-max)))
      (result (if passed qc-passed qc-failed))
    )
    (asserts! (is-eq (get status meter) meter-active) err-meter-inactive)
    (asserts! (is-operator-certified operator-id) err-certification-expired)
    
    ;; Record QC result
    (map-set qc-results
      { qc-test-id: qc-test-id }
      {
        meter-id: meter-id,
        operator-id: operator-id,
        test-date: block-height,
        control-level: control-level,
        expected-min: expected-min,
        expected-max: expected-max,
        actual-value: actual-value,
        result: result,
        notes: notes
      }
    )
    
    ;; Update meter QC status
    (map-set meter-qc-status
      { meter-id: meter-id }
      { last-qc-date: block-height, last-qc-result: result }
    )
    
    ;; Update meter last QC
    (map-set glucose-meters
      { meter-id: meter-id }
      (merge meter { last-qc: (some block-height) })
    )
    
    (var-set qc-test-counter qc-test-id)
    (ok { qc-test-id: qc-test-id, passed: passed })
  )
)

;; Record patient test
(define-public (record-patient-test
  (patient-id (string-ascii 50))
  (meter-id uint)
  (glucose-value uint)
  (notes (string-ascii 200))
  )
  (let
    (
      (test-id (+ (var-get patient-test-counter) u1))
      (meter (unwrap! (map-get? glucose-meters { meter-id: meter-id }) err-not-found))
      (operator-lookup (unwrap! (map-get? operator-by-principal { principal: tx-sender }) err-unauthorized))
      (operator-id (get operator-id operator-lookup))
      (operator (unwrap! (map-get? operators { operator-id: operator-id }) err-not-found))
    )
    (asserts! (is-eq (get status meter) meter-active) err-meter-inactive)
    (asserts! (is-operator-certified operator-id) err-certification-expired)
    (asserts! (has-valid-qc meter-id) err-qc-expired)
    (asserts! (is-valid-glucose-value glucose-value) err-invalid-value)
    
    ;; Record patient test
    (map-set patient-tests
      { test-id: test-id }
      {
        patient-id: patient-id,
        operator-id: operator-id,
        meter-id: meter-id,
        test-date: block-height,
        glucose-value: glucose-value,
        qc-test-id: none,
        notes: notes
      }
    )
    
    ;; Update meter test count
    (map-set glucose-meters
      { meter-id: meter-id }
      (merge meter { total-tests: (+ (get total-tests meter) u1) })
    )
    
    ;; Update operator test count
    (map-set operators
      { operator-id: operator-id }
      (merge operator { total-tests-performed: (+ (get total-tests-performed operator) u1) })
    )
    
    (var-set patient-test-counter test-id)
    (ok test-id)
  )
)

;; Renew operator certification
(define-public (renew-certification (operator-id uint))
  (let
    (
      (operator (unwrap! (map-get? operators { operator-id: operator-id }) err-not-found))
      (new-expiry (+ block-height (var-get certification-validity-period)))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (asserts! (get competency-assessed operator) err-not-certified)
    (map-set operators
      { operator-id: operator-id }
      (merge operator { certification-expiry: (some new-expiry) })
    )
    (ok true)
  )
)

;; Deactivate meter
(define-public (deactivate-meter (meter-id uint))
  (let
    (
      (meter (unwrap! (map-get? glucose-meters { meter-id: meter-id }) err-not-found))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (map-set glucose-meters
      { meter-id: meter-id }
      (merge meter { status: meter-inactive })
    )
    (ok true)
  )
)

;; Reactivate meter
(define-public (reactivate-meter (meter-id uint))
  (let
    (
      (meter (unwrap! (map-get? glucose-meters { meter-id: meter-id }) err-not-found))
    )
    (asserts! (is-contract-owner) err-owner-only)
    (map-set glucose-meters
      { meter-id: meter-id }
      (merge meter {
        status: meter-active,
        last-calibration: block-height
      })
    )
    (ok true)
  )
)

;; Read-Only Functions

;; Get meter details
(define-read-only (get-meter-details (meter-id uint))
  (map-get? glucose-meters { meter-id: meter-id })
)

;; Get operator details
(define-read-only (get-operator-details (operator-id uint))
  (map-get? operators { operator-id: operator-id })
)

;; Get operator by principal
(define-read-only (get-operator-by-principal (operator-principal principal))
  (map-get? operator-by-principal { principal: operator-principal })
)

;; Get QC result
(define-read-only (get-qc-result (qc-test-id uint))
  (map-get? qc-results { qc-test-id: qc-test-id })
)

;; Get patient test
(define-read-only (get-patient-test (test-id uint))
  (map-get? patient-tests { test-id: test-id })
)

;; Get meter QC status
(define-read-only (get-meter-qc-status (meter-id uint))
  (map-get? meter-qc-status { meter-id: meter-id })
)

;; Get training record
(define-read-only (get-training-record (operator-id uint) (training-session uint))
  (map-get? training-records { operator-id: operator-id, training-session: training-session })
)

;; Check if operator is currently certified
(define-read-only (check-operator-certification (operator-id uint))
  (ok (is-operator-certified operator-id))
)

;; Check if meter has valid QC
(define-read-only (check-meter-qc-valid (meter-id uint))
  (ok (has-valid-qc meter-id))
)

;; Get total counts
(define-read-only (get-system-stats)
  (ok {
    total-meters: (var-get meter-counter),
    total-operators: (var-get operator-counter),
    total-qc-tests: (var-get qc-test-counter),
    total-patient-tests: (var-get patient-test-counter)
  })
)

;; Get configuration
(define-read-only (get-system-configuration)
  (ok {
    certification-validity: (var-get certification-validity-period),
    qc-validity: (var-get qc-validity-period),
    training-passing-score: (var-get training-required-score)
  })
)

