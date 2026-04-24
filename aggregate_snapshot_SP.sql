-- ============================================================
-- LOAN PAYMENT REPORTING — MASTER SCRIPT
-- Author  : ru
-- Updated : 2026-04-24
-- Scope   : Jan 2026 – Apr 2026
-- Table   : experiments.agg_loan_payment_reports
-- ============================================================
-- STRUCTURE:
--   PART 1 → Aggregate Query   (test & verify logic only)
--   PART 2 → Snapshot Insert   (standalone one-time refresh)
--   PART 3 → Stored Procedure  (automated scheduled refresh)
-- ============================================================
-- COLUMNS IN AGG TABLE (17 total):
--   Dimensions (GROUP BY): report_type, period_date, bank_name,
--     loan_product_name, loan_product_sk, loan_status,
--     credit_score_band, dpd_bucket
--   Metrics (computed):    total_loans, total_paid, total_expected,
--     total_principal, total_interest, total_penalty,
--     repayment_rate, late_payment_count
--   Audit:                 last_refreshed_at
-- NOTE: loan_product_sk is an identifier only — never summed.
--       snapshot_date removed — last_refreshed_at covers this.
-- ============================================================

-- experiments.agg_loan_payment_reports definition

-- Drop table

-- DROP TABLE experiments.agg_loan_payment_reports;

DROP TABLE experiments.agg_loan_payment_reports;
CREATE TABLE IF NOT EXISTS experiments.agg_loan_payment_reports
(
	report_type VARCHAR(20)   ENCODE lzo
	,period_date DATE   ENCODE az64
	,bank_name VARCHAR(100)   ENCODE lzo
	,loan_product_name VARCHAR(100)   ENCODE lzo
	,loan_product_sk BIGINT   ENCODE az64
	,loan_status VARCHAR(50)   ENCODE lzo
	,credit_score_band VARCHAR(20)   ENCODE lzo
	,dpd_bucket VARCHAR(50)   ENCODE lzo
	,total_loans BIGINT   ENCODE az64
	,total_paid NUMERIC(20,2)   ENCODE az64
	,total_expected NUMERIC(20,2)   ENCODE az64
	,total_principal NUMERIC(20,2)   ENCODE az64
	,total_interest NUMERIC(20,2)   ENCODE az64
	,total_penalty NUMERIC(20,2)   ENCODE az64
	,repayment_rate NUMERIC(10,2)   ENCODE az64
	,late_payment_count BIGINT   ENCODE az64
	,last_refreshed_at TIMESTAMP WITH TIME ZONE  DEFAULT ('now'::text)::timestamp with time zone ENCODE az64
)
DISTSTYLE AUTO
;
ALTER TABLE experiments.agg_loan_payment_reports owner to re_ruth;




-- ============================================================
-- PART 1: AGGREGATE QUERY
-- PURPOSE : Test and verify transformation logic.
--           Run this first to check results before saving.
--           Nothing is stored — output disappears after run.
-- GRAIN   : Daily only (1 grain)
-- ============================================================

WITH base_data AS (
    SELECT
        f.report_date::DATE                                                 AS exact_date,
        db.bank_name,
        dp.loan_product_name,
        dp.loan_product_sk,                    -- identifier only, not a metric
        dl.loan_status,
        f.loan_sk,

        -- How many days past the due date is this payment?
        CASE
            WHEN f.report_date <= f.next_repayment_date                                    THEN 'Current'
            WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN  1 AND  30   THEN '1-30 Days'
            WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN 31 AND  60   THEN '31-60 Days'
            WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN 61 AND  90   THEN '61-90 Days'
            ELSE '90+ Days'
        END                                                                 AS dpd_bucket,

        -- Which credit risk tier does this borrower fall into?
        CASE
            WHEN dl.credit_score >= 800 THEN '800-850'
            WHEN dl.credit_score >= 600 THEN '600-799'
            WHEN dl.credit_score >= 400 THEN '400-599'
            WHEN dl.credit_score >= 200 THEN '200-399'
            ELSE '0-199'
        END                                                                 AS credit_score_band,

        f.total_payment,
        f.total_due_amount

    FROM core.fact_loan_inpayments_hot  f
    JOIN core.dim_loan                  dl ON f.loan_sk          = dl.loan_sk
    JOIN core.dim_bank                  db ON f.bank_sk           = db.bank_sk
    JOIN core.dim_product               dp ON dl.loan_product_sk  = dp.loan_product_sk

    WHERE f.report_date BETWEEN '2026-01-01' AND '2026-04-30'
      AND UPPER(dl.loan_status) NOT IN ('CLOSED', 'SETTLED', 'TERMINATED', 'PAID OFF')
)
SELECT
    'Daily'::VARCHAR                                                            AS report_type,
    exact_date                                                                  AS period_date,
    bank_name,
    loan_product_name,
    loan_product_sk,                           -- shown as-is, no math applied
    loan_status,
    credit_score_band,
    dpd_bucket,
    COUNT(DISTINCT loan_sk)                                                     AS total_loans,
    SUM(total_payment)                                                          AS total_paid,
    SUM(total_due_amount)                                                       AS total_expected,
    ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)    AS repayment_rate
FROM base_data
GROUP BY 1, 2, 3, 4, 5, 6, 7, 8        -- 8 dimensions including loan_product_sk
ORDER BY bank_name, loan_product_name, period_date;




-- ============================================================
-- PART 2: SNAPSHOT INSERT
-- PURPOSE : Standalone version of the refresh.
--           Run manually when you need a one-off reload
--           without calling the full stored procedure.
-- GRAIN   : Daily + Weekly + Monthly (3 grains)
-- STEP 1  : DELETE clears old data for the window
-- STEP 2  : INSERT saves fresh calculations permanently
-- ============================================================

-- STEP 1: Clear the date window to avoid duplicate rows on re-run
DELETE FROM experiments.agg_loan_payment_reports
WHERE period_date BETWEEN '2026-01-01' AND '2026-04-30';

-- STEP 2: Calculate all 3 grains and insert in one statement
-- NOTE: No semicolon anywhere inside this INSERT block
INSERT INTO experiments.agg_loan_payment_reports (
    report_type, period_date, bank_name, loan_product_name, loan_product_sk,
    loan_status, credit_score_band, dpd_bucket,
    total_loans, total_paid, total_expected,
    total_principal, total_interest, total_penalty,
    repayment_rate, late_payment_count, last_refreshed_at
)
WITH base_data AS (
    SELECT
        f.report_date::DATE                                                 AS exact_date,
        db.bank_name,
        dp.loan_product_name,
        dp.loan_product_sk,                    -- identifier only, not a metric
        dl.loan_status,
        f.loan_sk,

        CASE
            WHEN f.report_date <= f.next_repayment_date                                    THEN 'Current'
            WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN  1 AND  30   THEN '1-30 Days'
            WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN 31 AND  60   THEN '31-60 Days'
            WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN 61 AND  90   THEN '61-90 Days'
            ELSE '90+ Days'
        END                                                                 AS dpd_bucket,

        CASE
            WHEN dl.credit_score >= 800 THEN '800-850'
            WHEN dl.credit_score >= 600 THEN '600-799'
            WHEN dl.credit_score >= 400 THEN '400-599'
            WHEN dl.credit_score >= 200 THEN '200-399'
            ELSE '0-199'
        END                                                                 AS credit_score_band,

        f.total_payment,
        f.total_due_amount,
        f.outstanding_principal,
        f.outstanding_interest,
        f.outstanding_penalty,
        CASE WHEN f.report_date > f.next_repayment_date THEN 1 ELSE 0 END  AS is_late

    FROM core.fact_loan_inpayments_hot  f
    JOIN core.dim_loan                  dl ON f.loan_sk          = dl.loan_sk
    JOIN core.dim_bank                  db ON f.bank_sk           = db.bank_sk
    JOIN core.dim_product               dp ON dl.loan_product_sk  = dp.loan_product_sk

    WHERE f.report_date BETWEEN '2026-01-01' AND '2026-04-30'
      AND UPPER(dl.loan_status) NOT IN ('CLOSED', 'SETTLED', 'TERMINATED', 'PAID OFF')
),
aggregated_results AS (

    -- GRAIN 1: Daily — one row per exact calendar day
    SELECT
        'Daily'::VARCHAR,
        exact_date,
        bank_name, loan_product_name, loan_product_sk,
        loan_status, credit_score_band, dpd_bucket,
        COUNT(DISTINCT loan_sk)::BIGINT,
        SUM(total_payment)::NUMERIC,
        SUM(total_due_amount)::NUMERIC,
        SUM(outstanding_principal)::NUMERIC,
        SUM(outstanding_interest)::NUMERIC,
        SUM(outstanding_penalty)::NUMERIC,
        ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)::NUMERIC,
        SUM(is_late)::BIGINT
    FROM base_data
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8        -- 8 dimensions

    UNION ALL

    -- GRAIN 2: Weekly — DATE_TRUNC collapses all 7 days to the Monday of that week
    SELECT
        'Weekly'::VARCHAR,
        DATE_TRUNC('week', exact_date)::DATE,
        bank_name, loan_product_name, loan_product_sk,
        loan_status, credit_score_band, dpd_bucket,
        COUNT(DISTINCT loan_sk)::BIGINT,
        SUM(total_payment)::NUMERIC,
        SUM(total_due_amount)::NUMERIC,
        SUM(outstanding_principal)::NUMERIC,
        SUM(outstanding_interest)::NUMERIC,
        SUM(outstanding_penalty)::NUMERIC,
        ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)::NUMERIC,
        SUM(is_late)::BIGINT
    FROM base_data
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8        -- 8 dimensions

    UNION ALL

    -- GRAIN 3: Monthly — DATE_TRUNC collapses all days in a month to the 1st
    SELECT
        'Monthly'::VARCHAR,
        DATE_TRUNC('month', exact_date)::DATE,
        bank_name, loan_product_name, loan_product_sk,
        loan_status, credit_score_band, dpd_bucket,
        COUNT(DISTINCT loan_sk)::BIGINT,
        SUM(total_payment)::NUMERIC,
        SUM(total_due_amount)::NUMERIC,
        SUM(outstanding_principal)::NUMERIC,
        SUM(outstanding_interest)::NUMERIC,
        SUM(outstanding_penalty)::NUMERIC,
        ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)::NUMERIC,
        SUM(is_late)::BIGINT
    FROM base_data
    GROUP BY 1, 2, 3, 4, 5, 6, 7, 8        -- 8 dimensions

)
SELECT *, CURRENT_TIMESTAMP::TIMESTAMPTZ FROM aggregated_results;




-- ============================================================
-- PART 3: STORED PROCEDURE
-- PURPOSE : Automated, logged, scheduled refresh.
--           Wraps Part 2 logic with start/success/fail logging.
--           Run on a schedule (e.g. daily via pg_cron or dbt).
-- CALL    : CALL experiments.sp_refresh_loan_payments_ru();
-- ============================================================

CREATE OR REPLACE PROCEDURE experiments.sp_refresh_loan_payments_ru()
LANGUAGE plpgsql
AS $$
DECLARE
    v_started_at    TIMESTAMPTZ := CURRENT_TIMESTAMP;
    v_session_id    VARCHAR(64) := pg_backend_pid()::VARCHAR;
    v_rows_inserted INT         := 0;
    v_schema        VARCHAR(50) := 'experiments';
    v_table         VARCHAR(50) := 'agg_loan_payment_reports';
BEGIN

    -- --------------------------------------------------------
    -- STEP 1: LOG START
    -- --------------------------------------------------------
    INSERT INTO experiments.procedure_logs_ru (
        procedure_name, status, message,
        executed_by, session_id, started_at,
        target_schema, target_table
    )
    VALUES (
        'sp_refresh_loan_payments_ru', 'RUNNING',
        'Snapshot Refresh: Jan–Apr 2026',
        current_user, v_session_id, v_started_at,
        v_schema, v_table
    );

    -- --------------------------------------------------------
    -- STEP 2: DELETE old snapshot window
    -- Prevents duplicate rows if procedure is re-run
    -- --------------------------------------------------------
    DELETE FROM experiments.agg_loan_payment_reports
    WHERE period_date BETWEEN '2026-01-01' AND '2026-04-30';

    -- --------------------------------------------------------
    -- STEP 3: CALCULATE + INSERT (3 grains in one statement)
    -- No semicolon until the final SELECT ends
    -- --------------------------------------------------------
    INSERT INTO experiments.agg_loan_payment_reports (
        report_type, period_date, bank_name, loan_product_name, loan_product_sk,
        loan_status, credit_score_band, dpd_bucket,
        total_loans, total_paid, total_expected,
        total_principal, total_interest, total_penalty,
        repayment_rate, late_payment_count, last_refreshed_at
    )
    WITH base_data AS (
        SELECT
            f.report_date::DATE                                                 AS exact_date,
            db.bank_name,
            dp.loan_product_name,
            dp.loan_product_sk,                -- identifier only, not a metric
            dl.loan_status,
            f.loan_sk,

            CASE
                WHEN f.report_date <= f.next_repayment_date                                    THEN 'Current'
                WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN  1 AND  30   THEN '1-30 Days'
                WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN 31 AND  60   THEN '31-60 Days'
                WHEN (f.report_date::DATE - f.next_repayment_date::DATE) BETWEEN 61 AND  90   THEN '61-90 Days'
                ELSE '90+ Days'
            END                                                                 AS dpd_bucket,

            CASE
                WHEN dl.credit_score >= 800 THEN '800-850'
                WHEN dl.credit_score >= 600 THEN '600-799'
                WHEN dl.credit_score >= 400 THEN '400-599'
                WHEN dl.credit_score >= 200 THEN '200-399'
                ELSE '0-199'
            END                                                                 AS credit_score_band,

            f.total_payment,
            f.total_due_amount,
            f.outstanding_principal,
            f.outstanding_interest,
            f.outstanding_penalty,
            CASE WHEN f.report_date > f.next_repayment_date THEN 1 ELSE 0 END  AS is_late

        FROM core.fact_loan_inpayments_hot  f
        JOIN core.dim_loan                  dl ON f.loan_sk          = dl.loan_sk
        JOIN core.dim_bank                  db ON f.bank_sk           = db.bank_sk
        JOIN core.dim_product               dp ON dl.loan_product_sk  = dp.loan_product_sk

        WHERE f.report_date BETWEEN '2026-01-01' AND '2026-04-30'
          AND UPPER(dl.loan_status) NOT IN ('CLOSED', 'SETTLED', 'TERMINATED', 'PAID OFF')
    ),
    aggregated_results AS (

        -- GRAIN 1: Daily
        SELECT
            'Daily'::VARCHAR,
            exact_date,
            bank_name, loan_product_name, loan_product_sk,
            loan_status, credit_score_band, dpd_bucket,
            COUNT(DISTINCT loan_sk)::BIGINT,
            SUM(total_payment)::NUMERIC,
            SUM(total_due_amount)::NUMERIC,
            SUM(outstanding_principal)::NUMERIC,
            SUM(outstanding_interest)::NUMERIC,
            SUM(outstanding_penalty)::NUMERIC,
            ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)::NUMERIC,
            SUM(is_late)::BIGINT
        FROM base_data
        GROUP BY 1, 2, 3, 4, 5, 6, 7, 8

        UNION ALL

        -- GRAIN 2: Weekly
        SELECT
            'Weekly'::VARCHAR,
            DATE_TRUNC('week', exact_date)::DATE,
            bank_name, loan_product_name, loan_product_sk,
            loan_status, credit_score_band, dpd_bucket,
            COUNT(DISTINCT loan_sk)::BIGINT,
            SUM(total_payment)::NUMERIC,
            SUM(total_due_amount)::NUMERIC,
            SUM(outstanding_principal)::NUMERIC,
            SUM(outstanding_interest)::NUMERIC,
            SUM(outstanding_penalty)::NUMERIC,
            ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)::NUMERIC,
            SUM(is_late)::BIGINT
        FROM base_data
        GROUP BY 1, 2, 3, 4, 5, 6, 7, 8

        UNION ALL

        -- GRAIN 3: Monthly
        SELECT
            'Monthly'::VARCHAR,
            DATE_TRUNC('month', exact_date)::DATE,
            bank_name, loan_product_name, loan_product_sk,
            loan_status, credit_score_band, dpd_bucket,
            COUNT(DISTINCT loan_sk)::BIGINT,
            SUM(total_payment)::NUMERIC,
            SUM(total_due_amount)::NUMERIC,
            SUM(outstanding_principal)::NUMERIC,
            SUM(outstanding_interest)::NUMERIC,
            SUM(outstanding_penalty)::NUMERIC,
            ROUND((SUM(total_payment) / NULLIF(SUM(total_due_amount), 0)) * 100, 2)::NUMERIC,
            SUM(is_late)::BIGINT
        FROM base_data
        GROUP BY 1, 2, 3, 4, 5, 6, 7, 8

    )
    SELECT *, CURRENT_TIMESTAMP::TIMESTAMPTZ FROM aggregated_results;

    GET DIAGNOSTICS v_rows_inserted = ROW_COUNT;

    -- --------------------------------------------------------
    -- STEP 4: LOG SUCCESS
    -- --------------------------------------------------------
    UPDATE experiments.procedure_logs_ru
    SET
        status   = 'SUCCESS',
        message  = 'Refresh complete. Rows inserted: ' || v_rows_inserted,
        ended_at = CURRENT_TIMESTAMP
    WHERE procedure_name = 'sp_refresh_loan_payments_ru'
      AND session_id     = v_session_id;

-- --------------------------------------------------------
-- EXCEPTION: Log the error and re-raise
-- --------------------------------------------------------
EXCEPTION
    WHEN OTHERS THEN
        INSERT INTO experiments.procedure_logs_ru (
            procedure_name, status, message, started_at, ended_at
        )
        VALUES (
            'sp_refresh_loan_payments_ru', 'FAILED',
            SQLERRM, v_started_at, CURRENT_TIMESTAMP
        );
        RAISE EXCEPTION 'Procedure sp_refresh_loan_payments_ru failed: %', SQLERRM;

END;
$$;


-- ============================================================
-- RUN THE PROCEDURE
-- ============================================================
CALL experiments.sp_refresh_loan_payments_ru();


-- ============================================================
-- VERIFY RESULTS
-- ============================================================
SELECT *
FROM experiments.agg_loan_payment_reports
WHERE report_type = 'Monthly'
ORDER BY bank_name, loan_product_name, loan_product_sk, period_date, credit_score_band;