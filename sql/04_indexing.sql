----------------------------------------------------------------------
-- 04_indexing_and_optimization.sql
-- CIS 556 term project – indexing + optimization + benchmarks
--
-- Run AFTER:
--   01_schema_and_load.sql    (schema + data)
--   All CSVs have been loaded into the fact and dimension tables
--   03_queries.sql is available as the main query workload
--
-- This file:
--   1. Drops any custom secondary indexes we create (so it's re-runnable).
--   2. Updates statistics (ANALYZE).
--   3. Runs EXPLAIN ANALYZE for selected queries from 03_queries.sql
--      BEFORE indexing (baseline runtime).
--   4. Creates secondary B-tree indexes guided by query patterns.
--   5. Runs EXPLAIN ANALYZE for the same queries AFTER indexing.
--
-- In the report:
--   • For each benchmark query (Q2, Q3, Q4, Q5, Q11, Q12, Q13, Q15, Q18, Q20)
--     record the "Execution Time" from the BEFORE and AFTER sections.
--   • Optionally comment on plan changes (Seq Scan → Index Scan, etc.).
----------------------------------------------------------------------

SET search_path = covid, public;

----------------------------------------------------------------------
-- 0. DROP CUSTOM INDEXES (SAFE RESET)
--    PostgreSQL already created indexes for:
--      - PRIMARY KEY (country_id, date_id) on fact tables
--      - UNIQUE(iso_code) on dim_country
--      - UNIQUE(date) on dim_date
--    We DO NOT drop those. We only drop the extra secondary indexes
--    we define in this file so we can reproduce "no index" baselines.
----------------------------------------------------------------------

DROP INDEX IF EXISTS idx_health_date;
DROP INDEX IF EXISTS idx_vacc_date;
DROP INDEX IF EXISTS idx_policy_date;
DROP INDEX IF EXISTS idx_testing_date;
DROP INDEX IF EXISTS idx_health_date_totalcases;
DROP INDEX IF EXISTS idx_vacc_country_date_desc;
DROP INDEX IF EXISTS idx_dim_date_year_date;

----------------------------------------------------------------------
-- 1. ANALYZE BEFORE ANY NEW INDEXES
--    Make sure the optimizer has up-to-date stats even in the
--    "no extra index" baseline case.
----------------------------------------------------------------------

ANALYZE VERBOSE dim_country;
ANALYZE VERBOSE dim_date;
ANALYZE VERBOSE fact_health;
ANALYZE VERBOSE fact_testing;
ANALYZE VERBOSE fact_vaccination;
ANALYZE VERBOSE fact_policy;

----------------------------------------------------------------------
-- 2. BASELINE EXPLAIN ANALYZE (BEFORE INDEX CREATION)
--
-- Benchmark queries from 03_queries.sql:
--   Q2  – Top 10 countries by total cases (latest date)
--   Q3  – USA daily series (new cases / deaths)
--   Q4  – Latest global totals of cases and deaths
--   Q5  – Vaccination doses as % of population (latest date)
--   Q11 – Latest vaccination total per country (latest_vacc pattern)
--   Q13 – 7-day rolling average of new cases for India
--   Q15 – Spike detection: new_cases > mean + 3*stddev per country
--   Q12 – Global new cases per day, top 30 days
--   Q18 – Per-continent average new cases and stringency
--   Q20 – USA 2021: cases, vaccinations, and policy side by side
--
-- For each query below:
--   • Run EXPLAIN ANALYZE
--   • Copy the "Execution Time" into the "Before indexing" column
--     in your report table.
----------------------------------------------------------------------

------------------------------------------------------------
-- Q2 baseline – Top 10 countries by cumulative cases (latest date)
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT c.location,
       h.total_cases
FROM fact_health h
JOIN dim_country c ON h.country_id = c.country_id
JOIN dim_date d    ON h.date_id    = d.date_id
WHERE d.date = (SELECT MAX(date) FROM dim_date)
ORDER BY h.total_cases DESC
LIMIT 10;


------------------------------------------------------------
-- Q3 baseline – Daily series for one country (USA)
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       h.new_deaths
FROM fact_health h
JOIN dim_date d    ON h.date_id    = d.date_id
JOIN dim_country c ON h.country_id = c.country_id
WHERE c.iso_code = 'USA'
ORDER BY d.date;


------------------------------------------------------------
-- Q4 baseline – Latest global totals (most recent date)
------------------------------------------------------------
EXPLAIN ANALYZE
WITH last_date AS (
    SELECT MAX(date) AS date
    FROM dim_date
)
SELECT d.date,
       SUM(h.total_cases)  AS total_cases,
       SUM(h.total_deaths) AS total_deaths
FROM fact_health h
JOIN dim_date d ON h.date_id = d.date_id
WHERE d.date = (SELECT date FROM last_date)
GROUP BY d.date;


------------------------------------------------------------
-- Q5 baseline – Vaccination doses as % of population (latest date)
------------------------------------------------------------
EXPLAIN ANALYZE
WITH last_date AS (
    SELECT MAX(date) AS date
    FROM dim_date
)
SELECT c.location,
       v.total_vaccinations,
       c.population,
       (v.total_vaccinations::numeric / NULLIF(c.population, 0) * 100)
         AS pct_doses_per_pop
FROM fact_vaccination v
JOIN dim_country c ON v.country_id = c.country_id
JOIN dim_date d    ON v.date_id    = d.date_id
WHERE d.date = (SELECT date FROM last_date)
ORDER BY pct_doses_per_pop DESC NULLS LAST
LIMIT 20;


------------------------------------------------------------
-- Q11 baseline – Latest vaccination total per country
------------------------------------------------------------
EXPLAIN ANALYZE
WITH latest_vacc AS (
    SELECT country_id,
           MAX(date_id) AS max_date_id
    FROM fact_vaccination
    GROUP BY country_id
)
SELECT c.location,
       d.date AS latest_vacc_date,
       v.total_vaccinations
FROM dim_country c
LEFT JOIN latest_vacc lv
       ON c.country_id = lv.country_id
LEFT JOIN fact_vaccination v
       ON c.country_id = v.country_id
      AND v.date_id     = lv.max_date_id
LEFT JOIN dim_date d
       ON v.date_id = d.date_id
ORDER BY v.total_vaccinations DESC NULLS LAST,
         c.location;


------------------------------------------------------------
-- Q13 baseline – 7-day rolling average of new cases for India
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       AVG(h.new_cases) OVER (
           ORDER BY d.date
           ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
       ) AS rolling7_new_cases
FROM fact_health h
JOIN dim_date d    ON h.date_id    = d.date_id
JOIN dim_country c ON h.country_id = c.country_id
WHERE c.iso_code = 'IND'
ORDER BY d.date;


------------------------------------------------------------
-- Q15 baseline – Spike detection: new_cases > mean + 3*stddev per country
------------------------------------------------------------
EXPLAIN ANALYZE
WITH stats AS (
    SELECT country_id,
           AVG(new_cases)         AS mu,
           STDDEV_POP(new_cases)  AS sigma
    FROM fact_health
    WHERE new_cases IS NOT NULL
    GROUP BY country_id
)
SELECT c.location,
       d.date,
       h.new_cases,
       s.mu,
       s.sigma
FROM fact_health h
JOIN stats s       ON h.country_id = s.country_id
JOIN dim_country c ON h.country_id = c.country_id
JOIN dim_date d    ON h.date_id    = d.date_id
WHERE h.new_cases IS NOT NULL
  AND s.sigma IS NOT NULL
  AND h.new_cases > (s.mu + 3 * s.sigma)
ORDER BY h.new_cases DESC
LIMIT 200;


------------------------------------------------------------
-- Q12 baseline – Global new cases per day, top 30 days
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       SUM(h.new_cases) AS global_new_cases
FROM fact_health h
JOIN dim_date d ON h.date_id = d.date_id
GROUP BY d.date
ORDER BY global_new_cases DESC
LIMIT 30;


------------------------------------------------------------
-- Q18 baseline – Per-continent average new cases and stringency
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT t.continent,
       t.avg_new_cases,
       t.avg_stringency
FROM (
    SELECT c.continent,
           AVG(h.new_cases)        AS avg_new_cases,
           AVG(p.stringency_index) AS avg_stringency
    FROM dim_country c
    JOIN fact_health h
         ON c.country_id = h.country_id
    LEFT JOIN fact_policy p
         ON h.country_id = p.country_id
        AND h.date_id    = p.date_id
    WHERE c.continent IS NOT NULL
    GROUP BY c.continent
) AS t
ORDER BY t.avg_new_cases DESC;


------------------------------------------------------------
-- Q20 baseline – USA 2021: cases, vaccinations, and policy
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       v.new_vaccinations,
       p.stringency_index
FROM dim_country c
JOIN fact_health h
     ON c.country_id = h.country_id
JOIN dim_date d
     ON h.date_id = d.date_id
LEFT JOIN fact_vaccination v
       ON h.country_id = v.country_id
      AND h.date_id    = v.date_id
LEFT JOIN fact_policy p
       ON h.country_id = p.country_id
      AND h.date_id    = p.date_id
WHERE c.iso_code = 'USA'
  AND d.year = 2021
ORDER BY d.date;


----------------------------------------------------------------------
-- 3. CREATE SECONDARY INDEXES (PHYSICAL DESIGN)
--
-- Index choices are based on:
--   • Date-heavy aggregation / grouping (Q2, Q4, Q5, Q12, Q15, Q18, Q20)
--   • "Latest per country" pattern on vaccinations (Q11)
--   • Year filter on dim_date for 2021 (Q20)
--   • Overall size of the fact tables.
--
-- All indexes are B-tree (default in PostgreSQL), matching the
-- CIS 556 indexing lectures.
----------------------------------------------------------------------

----------------------------------------------------------------------
-- 3.1. Date-based indexes on large fact tables
--      Used frequently in joins / grouping on date_id
----------------------------------------------------------------------

CREATE INDEX idx_health_date
    ON fact_health (date_id);

CREATE INDEX idx_vacc_date
    ON fact_vaccination (date_id);

CREATE INDEX idx_policy_date
    ON fact_policy (date_id);

CREATE INDEX idx_testing_date
    ON fact_testing (date_id);


----------------------------------------------------------------------
-- 3.2. Composite index for "top total_cases on a given date"
--      Pattern: Q2 → WHERE date = X ORDER BY total_cases DESC LIMIT N
----------------------------------------------------------------------

CREATE INDEX idx_health_date_totalcases
    ON fact_health (date_id, total_cases DESC);


----------------------------------------------------------------------
-- 3.3. Composite index for "latest vaccination per country"
--      Pattern: Q11 → MAX(date_id) per country_id
----------------------------------------------------------------------

CREATE INDEX idx_vacc_country_date_desc
    ON fact_vaccination (country_id, date_id DESC);


----------------------------------------------------------------------
-- 3.4. Year-based filter on dim_date
--      Pattern: Q20 → WHERE d.year = 2021 ORDER BY d.date
----------------------------------------------------------------------

CREATE INDEX idx_dim_date_year_date
    ON dim_date (year, date);


----------------------------------------------------------------------
-- 3.5. ANALYZE AFTER INDEX CREATION
--      Let the optimizer learn about the new indexes.
----------------------------------------------------------------------

ANALYZE VERBOSE fact_health;
ANALYZE VERBOSE fact_vaccination;
ANALYZE VERBOSE fact_policy;
ANALYZE VERBOSE fact_testing;
ANALYZE VERBOSE dim_date;

----------------------------------------------------------------------
-- 4. EXPLAIN ANALYZE AFTER INDEXES
--
-- Run the SAME benchmark queries again (Q2, Q3, Q4, Q5, Q11, Q13, Q15,
-- Q12, Q18, Q20) and collect the "Execution Time" for the AFTER column
-- in your report table.
----------------------------------------------------------------------

------------------------------------------------------------
-- Q2 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT c.location,
       h.total_cases
FROM fact_health h
JOIN dim_country c ON h.country_id = c.country_id
JOIN dim_date d    ON h.date_id    = d.date_id
WHERE d.date = (SELECT MAX(date) FROM dim_date)
ORDER BY h.total_cases DESC
LIMIT 10;


------------------------------------------------------------
-- Q3 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       h.new_deaths
FROM fact_health h
JOIN dim_date d    ON h.date_id    = d.date_id
JOIN dim_country c ON h.country_id = c.country_id
WHERE c.iso_code = 'USA'
ORDER BY d.date;


------------------------------------------------------------
-- Q4 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
WITH last_date AS (
    SELECT MAX(date) AS date
    FROM dim_date
)
SELECT d.date,
       SUM(h.total_cases)  AS total_cases,
       SUM(h.total_deaths) AS total_deaths
FROM fact_health h
JOIN dim_date d ON h.date_id = d.date_id
WHERE d.date = (SELECT date FROM last_date)
GROUP BY d.date;


------------------------------------------------------------
-- Q5 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
WITH last_date AS (
    SELECT MAX(date) AS date
    FROM dim_date
)
SELECT c.location,
       v.total_vaccinations,
       c.population,
       (v.total_vaccinations::numeric / NULLIF(c.population, 0) * 100)
         AS pct_doses_per_pop
FROM fact_vaccination v
JOIN dim_country c ON v.country_id = c.country_id
JOIN dim_date d    ON v.date_id    = d.date_id
WHERE d.date = (SELECT date FROM last_date)
ORDER BY pct_doses_per_pop DESC NULLS LAST
LIMIT 20;


------------------------------------------------------------
-- Q11 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
WITH latest_vacc AS (
    SELECT country_id,
           MAX(date_id) AS max_date_id
    FROM fact_vaccination
    GROUP BY country_id
)
SELECT c.location,
       d.date AS latest_vacc_date,
       v.total_vaccinations
FROM dim_country c
LEFT JOIN latest_vacc lv
       ON c.country_id = lv.country_id
LEFT JOIN fact_vaccination v
       ON c.country_id = v.country_id
      AND v.date_id     = lv.max_date_id
LEFT JOIN dim_date d
       ON v.date_id = d.date_id
ORDER BY v.total_vaccinations DESC NULLS LAST,
         c.location;


------------------------------------------------------------
-- Q13 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       AVG(h.new_cases) OVER (
           ORDER BY d.date
           ROWS BETWEEN 6 PRECEDING AND CURRENT ROW
       ) AS rolling7_new_cases
FROM fact_health h
JOIN dim_date d    ON h.date_id    = d.date_id
JOIN dim_country c ON h.country_id = c.country_id
WHERE c.iso_code = 'IND'
ORDER BY d.date;


------------------------------------------------------------
-- Q15 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
WITH stats AS (
    SELECT country_id,
           AVG(new_cases)         AS mu,
           STDDEV_POP(new_cases)  AS sigma
    FROM fact_health
    WHERE new_cases IS NOT NULL
    GROUP BY country_id
)
SELECT c.location,
       d.date,
       h.new_cases,
       s.mu,
       s.sigma
FROM fact_health h
JOIN stats s       ON h.country_id = s.country_id
JOIN dim_country c ON h.country_id = c.country_id
JOIN dim_date d    ON h.date_id    = d.date_id
WHERE h.new_cases IS NOT NULL
  AND s.sigma IS NOT NULL
  AND h.new_cases > (s.mu + 3 * s.sigma)
ORDER BY h.new_cases DESC
LIMIT 200;


------------------------------------------------------------
-- Q12 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       SUM(h.new_cases) AS global_new_cases
FROM fact_health h
JOIN dim_date d ON h.date_id = d.date_id
GROUP BY d.date
ORDER BY global_new_cases DESC
LIMIT 30;


------------------------------------------------------------
-- Q18 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT t.continent,
       t.avg_new_cases,
       t.avg_stringency
FROM (
    SELECT c.continent,
           AVG(h.new_cases)        AS avg_new_cases,
           AVG(p.stringency_index) AS avg_stringency
    FROM dim_country c
    JOIN fact_health h
         ON c.country_id = h.country_id
    LEFT JOIN fact_policy p
         ON h.country_id = p.country_id
        AND h.date_id    = p.date_id
    WHERE c.continent IS NOT NULL
    GROUP BY c.continent
) AS t
ORDER BY t.avg_new_cases DESC;


------------------------------------------------------------
-- Q20 after indexing
------------------------------------------------------------
EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       v.new_vaccinations,
       p.stringency_index
FROM dim_country c
JOIN fact_health h
     ON c.country_id = h.country_id
JOIN dim_date d
     ON h.date_id = d.date_id
LEFT JOIN fact_vaccination v
       ON h.country_id = v.country_id
      AND h.date_id    = v.date_id
LEFT JOIN fact_policy p
       ON h.country_id = p.country_id
      AND h.date_id    = p.date_id
WHERE c.iso_code = 'USA'
  AND d.year = 2021
ORDER BY d.date;

-- End of 04_indexing_and_optimization.sql
