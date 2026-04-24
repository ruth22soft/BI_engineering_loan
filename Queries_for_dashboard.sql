--Queries--
--Query 1.1 – Repayment Rate by DPD Bucket (Overall)
SELECT 
    dpd_bucket,
    SUM(total_loans) AS total_loans,
    ROUND(SUM(total_paid), 2) AS total_paid,
    ROUND(SUM(total_expected), 2) AS total_expected,
    ROUND(SUM(total_paid) / NULLIF(SUM(total_expected), 0) * 100, 2) AS repayment_rate_percent
FROM experiments.agg_loan_payment_reports
WHERE report_type = 'Monthly'   -- use 'Daily' or 'Weekly' as needed
  AND period_date = '2026-04-01'   -- latest month in your window
GROUP BY dpd_bucket
ORDER BY 
    CASE dpd_bucket 
        WHEN 'Current' THEN 1
        WHEN '1-30 Days' THEN 2
        WHEN '31-60 Days' THEN 3
        WHEN '61-90 Days' THEN 4
        ELSE 5
    END;

--Repayment rate by credit score band
SELECT 
    credit_score_band,
    SUM(total_loans) AS total_loans,
    ROUND(SUM(total_paid), 2) AS total_paid,
    ROUND(SUM(total_expected), 2) AS total_expected,
    ROUND(SUM(total_paid) / NULLIF(SUM(total_expected), 0) * 100, 2) AS repayment_rate_percent
FROM experiments.agg_loan_payment_reports
WHERE report_type = 'Monthly'
  AND period_date = '2026-04-01'
GROUP BY credit_score_band
ORDER BY 
    CASE credit_score_band
        WHEN '800-850' THEN 1
        WHEN '600-799' THEN 2
        WHEN '400-599' THEN 3
        WHEN '200-399' THEN 4
        ELSE 5
    END;


--Loan volume by credit score band
SELECT 
    credit_score_band,
    SUM(total_loans) AS loan_count,
    ROUND(SUM(total_expected), 0) AS total_exposure_usd
FROM experiments.agg_loan_payment_reports
WHERE report_type = 'Monthly'
  AND period_date = '2026-04-01'
GROUP BY credit_score_band
ORDER BY loan_count DESC;

--worest performing product in the lowest credit band

SELECT 
    loan_product_name,
    SUM(total_loans) AS loans,
    ROUND(SUM(total_paid) / NULLIF(SUM(total_expected), 0) * 100, 2) AS repay_rate
FROM experiments.agg_loan_payment_reports
WHERE report_type = 'Monthly'
  AND period_date = '2026-04-01'
  AND credit_score_band IN ('200-399', '0-199')
GROUP BY loan_product_name
HAVING SUM(total_loans) > 50
ORDER BY repay_rate ASC
LIMIT 5;

--Top 5 products with high repayment rate
SELECT 
    loan_product_name,
    SUM(total_loans) AS total_loans,
    ROUND(SUM(total_paid), 2) AS total_paid,
    ROUND(SUM(total_expected), 2) AS total_expected,
    ROUND(SUM(total_paid) / NULLIF(SUM(total_expected), 0) * 100, 2) AS repayment_rate_percent
FROM experiments.agg_loan_payment_reports
WHERE report_type = 'Monthly'
  AND period_date = '2026-04-01'          -- latest month in your data
GROUP BY loan_product_name
HAVING SUM(total_loans) >= 50             -- ignore very small segments
ORDER BY repayment_rate_percent DESC
LIMIT 5;

