--------------------------------------------------------------------------------------
-- 02_dml_demo.sql
-- CIS 556 Project – DML Demonstration (INSERT, UPDATE, DELETE, UPSERT)
--
-- IMPORTANT:
--   - This script operates ONLY on a small demo table derived from fact_health.
--   - It does NOT modify any of the main fact tables (fact_health, etc.).
--   - The goal is to demonstrate DML skills in a safe, isolated way.
--
-- PREREQUISITES:
--   - Run 01_schema_and_load.sql and load the CSV data first.
--   - Ensure the covid schema and fact_health table are populated.
--------------------------------------------------------------------------------------


--------------------------------------------------------------------------------------
-- 1. Set search_path to the covid schema
--------------------------------------------------------------------------------------

SET search_path = covid, public;


--------------------------------------------------------------------------------------
-- 2. Create a small demo table from real data
--
--    We take a subset of fact_health:
--      - Only rows for USA (iso_code = 'USA')
--      - First 30 days (ordered by date)
--    This keeps the demo small and easy to inspect.
--------------------------------------------------------------------------------------

DROP TABLE IF EXISTS demo_daily_cases;

CREATE TABLE demo_daily_cases AS
SELECT
    country_id,
    date_id,
    iso_code,
    date,
    new_cases,
    total_cases
FROM fact_health
WHERE iso_code = 'USA'
ORDER BY date
LIMIT 30;  -- just a small sample


--------------------------------------------------------------------------------------
-- 3. Add a primary key so we can use UPSERT (ON CONFLICT)
--------------------------------------------------------------------------------------

ALTER TABLE demo_daily_cases
    ADD CONSTRAINT pk_demo_daily_cases
    PRIMARY KEY (country_id, date_id);


--------------------------------------------------------------------------------------
-- 4. UPDATE example
--
--    Scenario:
--      - Treat any missing daily new_cases as 0 in our demo table.
--    Note:
--      - This change is only applied to demo_daily_cases,
--        not to fact_health.
--------------------------------------------------------------------------------------

UPDATE demo_daily_cases
SET new_cases = 0
WHERE new_cases IS NULL;


--------------------------------------------------------------------------------------
-- 5. DELETE example
--
--    Scenario:
--      - Remove rows where total_cases is NULL or 0, simulating
--        a cleanup of obviously invalid or non-informative records.
--------------------------------------------------------------------------------------

DELETE FROM demo_daily_cases
WHERE total_cases IS NULL
   OR total_cases = 0;


--------------------------------------------------------------------------------------
-- 6. INSERT example
--
--    Scenario:
--      - Insert a new synthetic row for USA on a specific date
--        (here we use 2021-01-15 as an example).
--      - We join dim_country and dim_date to get valid IDs.
--------------------------------------------------------------------------------------

INSERT INTO demo_daily_cases (
    country_id, date_id, iso_code, date, new_cases, total_cases
)
SELECT
    c.country_id,
    d.date_id,
    c.iso_code,
    d.date,
    123::NUMERIC      AS new_cases,
    1000000::NUMERIC  AS total_cases
FROM dim_country c
JOIN dim_date d
  ON d.date = DATE '2021-01-15'
WHERE c.iso_code = 'USA'
LIMIT 1;


--------------------------------------------------------------------------------------
-- 7. UPSERT example (INSERT ... ON CONFLICT DO UPDATE)
--
--    Scenario:
--      - Try to insert a row for USA on the same date again,
--        but if it already exists (same country_id, date_id),
--        update new_cases and total_cases instead.
--------------------------------------------------------------------------------------

INSERT INTO demo_daily_cases (
    country_id, date_id, iso_code, date, new_cases, total_cases
)
SELECT
    c.country_id,
    d.date_id,
    c.iso_code,
    d.date,
    200::NUMERIC      AS new_cases,
    1000500::NUMERIC  AS total_cases
FROM dim_country c
JOIN dim_date d
  ON d.date = DATE '2021-01-15'
WHERE c.iso_code = 'USA'
LIMIT 1
ON CONFLICT (country_id, date_id) DO UPDATE
SET
    new_cases   = EXCLUDED.new_cases,
    total_cases = EXCLUDED.total_cases;


--------------------------------------------------------------------------------------
-- 8. SELECT example
--
--    Quick look at the first 10 rows of the demo table
--    to verify the effects of our DML operations.
--------------------------------------------------------------------------------------

SELECT *
FROM demo_daily_cases
ORDER BY date
LIMIT 10;


--------------------------------------------------------------------------------------
-- 9. Clean up (optional)
--
--    If you want each run of this script to be self-contained,
--    you can drop the demo table at the end.
--    Comment this out if you want to inspect the table later.
--------------------------------------------------------------------------------------

DROP TABLE IF EXISTS demo_daily_cases;

--------------------------------------------------------------------------------------
-- End of 02_dml_demo.sql
--------------------------------------------------------------------------------------
