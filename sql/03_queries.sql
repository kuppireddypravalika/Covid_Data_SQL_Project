--------------------------------------------------------------------------------------
-- 03_queries.sql
-- CIS 556 Project – Main Analytical Queries over COVID Schema
--
-- This file collects all of the main SELECT queries we used to explore the
-- COVID-19 Impact dataset and our star-schema design. Each query is written
-- to answer a specific question about the data while also demonstrating one
-- or more SQL features from CIS 556 (joins, subqueries, set operations,
-- window functions, CTEs, and materialized views).
--
-- The queries are numbered Q1–Q26 and ordered from simpler to more advanced.
-- We added comments above each query so the file is self-documented and easy
-- for the instructor to reproduce and understand.
--------------------------------------------------------------------------------------

SET search_path = covid, public;

--------------------------------------------------------------------------------------
-- Q1. Simple filtering + LIKE + ORDER BY
--
-- In this first query we do a very basic sanity check on the dim_country table.
-- We select all countries whose name starts with the letter 'C' and sort them
-- by population in descending order. This lets us quickly confirm that the
-- dimension is populated correctly, that country names and continents look
-- reasonable, and that simple WHERE + LIKE + ORDER BY logic works as expected.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT location,
       continent,
       population
FROM dim_country
WHERE location LIKE 'C%'
ORDER BY population DESC;


--------------------------------------------------------------------------------------
-- Q2. Top 10 countries by cumulative cases (latest date)
--
-- Here we find the top 10 countries by total_cases on the latest date in the
-- dataset. We join fact_health with dim_country and dim_date, filter to the
-- maximum date, order by total_cases in descending order, and keep only the
-- first ten rows. This is a classic “top-N” query and gives us a quick snapshot
-- of which countries have the highest case counts at the end of the time range.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT c.location,
       h.total_cases
FROM fact_health h
JOIN dim_country c ON h.country_id = c.country_id
JOIN dim_date d    ON h.date_id    = d.date_id
WHERE d.date = (SELECT MAX(date) FROM dim_date)
ORDER BY h.total_cases DESC
LIMIT 10;


--------------------------------------------------------------------------------------
-- Q3. Daily time series for one country (USA)
--
-- This query pulls out the daily time series of new cases and new deaths for
-- the United States. We join fact_health with dim_date and dim_country so we
-- can filter by ISO code 'USA' and sort by calendar date. This is useful both
-- as a sanity check on the joins and as a way to inspect the trajectory of the
-- pandemic in a single country over time.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT d.date,
       h.new_cases,
       h.new_deaths
FROM fact_health h
JOIN dim_date d    ON h.date_id    = d.date_id
JOIN dim_country c ON h.country_id = c.country_id
WHERE c.iso_code = 'USA'
ORDER BY d.date;


--------------------------------------------------------------------------------------
-- Q4. Latest global totals (most recent date)
--
-- In this query we want to know the total global number of cases and deaths on
-- the most recent date available. We first compute the maximum date in dim_date
-- using a small CTE, then we sum total_cases and total_deaths across all
-- countries for that date. This gives us a global “snapshot” and also confirms
-- that our fact_health table aggregates cleanly across countries.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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


--------------------------------------------------------------------------------------
-- Q5. Vaccination doses as % of population (latest date)
--
-- This query looks at vaccine coverage by computing total_vaccinations as a
-- percentage of population on the latest date. We join fact_vaccination to
-- dim_country and dim_date, restrict to the maximum date, and then calculate
-- (total_vaccinations / population) * 100. Sorting by this percentage helps us
-- see which countries appear to have the highest doses-per-population in the
-- dataset, rather than just looking at raw counts.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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


--------------------------------------------------------------------------------------
-- Q6. Countries with zero vaccinations recorded
--
-- In this query we start from dim_country and left join to fact_vaccination to
-- find countries that never have any total_vaccinations recorded. We group by
-- country and sum total_vaccinations, treating NULL as 0 with COALESCE. If the
-- sum is zero, we list the country. This helps us identify places where the
-- vaccination data is completely missing or zero in this dataset.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT c.location
FROM dim_country c
LEFT JOIN fact_vaccination v
       ON c.country_id = v.country_id
GROUP BY c.country_id, c.location
HAVING COALESCE(SUM(v.total_vaccinations), 0) = 0
ORDER BY c.location;


--------------------------------------------------------------------------------------
-- Q7. Countries that have health data but NO vaccination records
--
-- Here we mix EXISTS and NOT EXISTS to check data coverage between two fact
-- tables. Starting from dim_country, we use EXISTS to require that a country
-- appears in fact_health at least once, and NOT EXISTS to ensure that the same
-- country never appears in fact_vaccination. The result is the set of countries
-- where we have case data but no vaccination data at all.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT c.location
FROM dim_country c
WHERE EXISTS (
    SELECT 1
    FROM fact_health h
    WHERE h.country_id = c.country_id
)
  AND NOT EXISTS (
    SELECT 1
    FROM fact_vaccination v
    WHERE v.country_id = c.country_id
)
ORDER BY c.location;


--------------------------------------------------------------------------------------
-- Q8. Countries whose population is larger than ANY European country
--
-- This query uses a quantified subquery to compare populations. In the outer
-- query we consider all countries, and in the subquery we select populations
-- of European countries. The condition population > ANY (subquery) returns
-- countries whose population is greater than at least one European country.
-- This is mostly a practice query for the ANY operator rather than a core
-- analysis, but it demonstrates the pattern clearly.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT location,
       continent,
       population
FROM dim_country
WHERE population > ANY (
    SELECT population
    FROM dim_country
    WHERE continent = 'Europe'
)
ORDER BY population DESC
LIMIT 20;


--------------------------------------------------------------------------------------
-- Q9. Countries that reached the global maximum of daily new cases
--
-- In this query we use the ALL operator to find countries that hold the record
-- for the highest single-day new_cases. For each country we compute its own
-- MAX(new_cases), then in the HAVING clause we compare that value against all
-- other countries’ maxima using >= ALL (SELECT MAX(...) GROUP BY country_id).
-- The resulting country or countries are those with the absolute worst spike
-- in daily cases in the entire dataset.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT c.location,
       MAX(h.new_cases) AS max_new_cases
FROM fact_health h
JOIN dim_country c ON h.country_id = c.country_id
GROUP BY c.location
HAVING MAX(h.new_cases) >= ALL (
    SELECT MAX(h2.new_cases)
    FROM fact_health h2
    GROUP BY h2.country_id
)
ORDER BY max_new_cases DESC;


--------------------------------------------------------------------------------------
-- Q10. Countries in top-20 by cases OR top-20 by deaths (UNION)
--
-- This query builds two ranked lists for the latest date: one for the top 20
-- countries by total_cases and one for the top 20 by total_deaths. We then
-- take the UNION of these two lists to get countries that belong to at least
-- one of the rankings. Each row includes a “reason” column indicating whether
-- it came from the cases list or the deaths list. This showcases the UNION
-- operator and gives a combined view of the worst-affected countries.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
WITH last_date AS (
    SELECT MAX(date) AS date
    FROM dim_date
),
top_cases AS (
    SELECT c.location,
           h.total_cases,
           h.total_deaths,
           'cases' AS reason
    FROM fact_health h
    JOIN dim_country c ON h.country_id = c.country_id
    JOIN dim_date d    ON h.date_id    = d.date_id
    WHERE d.date = (SELECT date FROM last_date)
    ORDER BY h.total_cases DESC
    LIMIT 20
),
top_deaths AS (
    SELECT c.location,
           h.total_cases,
           h.total_deaths,
           'deaths' AS reason
    FROM fact_health h
    JOIN dim_country c ON h.country_id = c.country_id
    JOIN dim_date d    ON h.date_id    = d.date_id
    WHERE d.date = (SELECT date FROM last_date)
    ORDER BY h.total_deaths DESC
    LIMIT 20
)
SELECT *
FROM top_cases
UNION
SELECT *
FROM top_deaths
ORDER BY total_cases DESC NULLS LAST;


--------------------------------------------------------------------------------------
-- Q11. Latest vaccination total per country (outer joins + CTE)
--
-- Here we want to see, for each country, the date of its latest vaccination
-- record (if any) and the corresponding total_vaccinations. We first compute
-- max(date_id) per country in a CTE, then join that result back to
-- fact_vaccination, dim_date, and dim_country using LEFT JOINs. Countries
-- without any vaccination rows still appear with NULLs, giving a global
-- snapshot of the most recent vaccination status per country.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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


--------------------------------------------------------------------------------------
-- Q12. Global new cases per day (top 30 days)
--
-- This query finds the “worst” days of the pandemic globally in terms of total
-- new cases. We join fact_health with dim_date, sum new_cases across all
-- countries per date, and then sort by that sum in descending order. Taking
-- the top 30 dates reveals when worldwide infections peaked. This is also
-- a good candidate for index testing on fact_health(date_id).
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT d.date,
       SUM(h.new_cases) AS global_new_cases
FROM fact_health h
JOIN dim_date d ON h.date_id = d.date_id
GROUP BY d.date
ORDER BY global_new_cases DESC
LIMIT 30;


--------------------------------------------------------------------------------------
-- Q13. 7-day rolling average of new cases for India (window function)
--
-- In this query we compute a 7-day rolling average of new_cases for India.
-- We order rows by date and use AVG(new_cases) OVER (ROWS BETWEEN 6 PRECEDING
-- AND CURRENT ROW) to smooth daily fluctuations. The output shows both the
-- raw new_cases values and the rolling average, which looks similar to
-- the charts shown in many COVID tracking dashboards.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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


--------------------------------------------------------------------------------------
-- Q14. Percent change in daily cases vs prior day (per country)
--
-- This query uses the LAG window function to compare each day’s new_cases to
-- the previous day for each country. We compute prev_new_cases with LAG(), and
-- then calculate a percent change when the previous day is greater than zero.
-- This makes it much easier to see sudden spikes or drops in reported cases,
-- instead of just looking at raw counts.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT c.location,
       d.date,
       h.new_cases,
       LAG(h.new_cases) OVER (
           PARTITION BY h.country_id
           ORDER BY d.date
       ) AS prev_new_cases,
       CASE
           WHEN LAG(h.new_cases) OVER (
                    PARTITION BY h.country_id
                    ORDER BY d.date
                ) > 0
           THEN (h.new_cases::numeric
                 / LAG(h.new_cases) OVER (
                       PARTITION BY h.country_id
                       ORDER BY d.date
                   ) - 1) * 100
       END AS pct_change
FROM fact_health h
JOIN dim_date d    ON h.date_id    = d.date_id
JOIN dim_country c ON h.country_id = c.country_id
ORDER BY c.location, d.date;
-- For interactive use we might filter to one country or one continent
-- to make the output easier to read.


--------------------------------------------------------------------------------------
-- Q15. Spike detection: new_cases > mean + 3 * stddev per country
--
-- Here we implement a very simple anomaly detection rule. In a CTE we compute
-- the average (mu) and population standard deviation (sigma) of new_cases for
-- each country. We then join this back to fact_health and filter for rows where
-- new_cases is greater than mu + 3 * sigma. These “3-sigma” days are treated
-- as spikes that are unusually high compared to the country’s normal variation.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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


--------------------------------------------------------------------------------------
-- Q16. Pre/post vaccination comparison (30 days before vs 30 days after)
--
-- This query looks at how average new_cases change around the time that
-- vaccinations start in each country. In the first CTE we find the earliest
-- date where total_vaccinations > 0 for each country. Then we compute the
-- average new_cases in the 30 days before that date and the 30 days after it
-- in two separate CTEs. Finally, we join them together and calculate the
-- difference (pre minus post), which suggests how much case counts dropped
-- after vaccination began.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
WITH first_vacc AS (
    SELECT v.country_id,
           MIN(d.date) AS first_vacc_date
    FROM fact_vaccination v
    JOIN dim_date d ON v.date_id = d.date_id
    WHERE v.total_vaccinations > 0
    GROUP BY v.country_id
),
pre AS (
    SELECT h.country_id,
           AVG(h.new_cases) AS avg_pre_30
    FROM first_vacc fv
    JOIN fact_health h ON h.country_id = fv.country_id
    JOIN dim_date d    ON h.date_id    = d.date_id
    WHERE d.date BETWEEN fv.first_vacc_date - INTERVAL '30 days'
                     AND fv.first_vacc_date - INTERVAL '1 day'
    GROUP BY h.country_id
),
post AS (
    SELECT h.country_id,
           AVG(h.new_cases) AS avg_post_30
    FROM first_vacc fv
    JOIN fact_health h ON h.country_id = fv.country_id
    JOIN dim_date d    ON h.date_id    = d.date_id
    WHERE d.date BETWEEN fv.first_vacc_date
                     AND fv.first_vacc_date + INTERVAL '30 days'
    GROUP BY h.country_id
)
SELECT c.location,
       pre.avg_pre_30,
       post.avg_post_30,
       pre.avg_pre_30 - post.avg_post_30 AS drop
FROM pre
JOIN post USING (country_id)
JOIN dim_country c USING (country_id)
ORDER BY drop DESC
LIMIT 50;


--------------------------------------------------------------------------------------
-- Q17. Recursive CTE for date series + USA daily cases
--
-- In this query we use a recursive CTE to generate a continuous series of dates
-- from the minimum date in dim_date to the maximum date. We then left join this
-- generated calendar with dim_date, fact_health, and dim_country (filtered to
-- USA) to get one row per calendar day, even if some days are missing in the
-- fact table. Any missing days show up with usa_new_cases = 0. This pattern is
-- useful whenever we want a complete time axis for plotting or analysis.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
WITH RECURSIVE date_series AS (
    SELECT (SELECT MIN(date) FROM dim_date) AS dt
    UNION ALL
    SELECT (dt + INTERVAL '1 day')::date
    FROM date_series
    WHERE dt + INTERVAL '1 day' <= (SELECT MAX(date) FROM dim_date)
)
SELECT ds.dt AS date,
       COALESCE(SUM(h.new_cases), 0) AS usa_new_cases
FROM date_series ds
LEFT JOIN dim_date d
       ON d.date = ds.dt
LEFT JOIN fact_health h
       ON h.date_id = d.date_id
LEFT JOIN dim_country c
       ON c.country_id = h.country_id
      AND c.iso_code = 'USA'
GROUP BY ds.dt
ORDER BY ds.dt
LIMIT 300;   -- limit for display; remove LIMIT for full series.


--------------------------------------------------------------------------------------
-- Q18. Per-continent average new cases and stringency
--
-- This query aggregates the data at the continent level to see how average
-- new_cases and average stringency_index compare across regions. We join
-- dim_country with fact_health and left join fact_policy to get stringency
-- values. For each continent we compute the average of new_cases and
-- stringency_index. This gives a high-level view of how strict different
-- regions were and how that relates to case intensity.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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


--------------------------------------------------------------------------------------
-- Q19. Average policy stringency vs average new cases per country
--
-- Here we compute two long-run averages per country: the average stringency
-- index and the average number of new cases. We join fact_policy and
-- fact_health on (country_id, date_id), then join dim_country for names, and
-- group by country. Sorting by avg_new_cases gives us a way to compare how
-- strict different countries were on average and how that roughly relates to
-- their case levels.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
SELECT c.location,
       AVG(p.stringency_index) AS avg_stringency,
       AVG(h.new_cases)        AS avg_new_cases
FROM fact_policy p
JOIN fact_health h  ON p.country_id = h.country_id
                    AND p.date_id    = h.date_id
JOIN dim_country c  ON p.country_id = c.country_id
GROUP BY c.location
ORDER BY avg_new_cases DESC
LIMIT 50;


--------------------------------------------------------------------------------------
-- Q20. Multi-fact join for USA in 2021 (cases, vaccinations, policy)
--
-- This query combines three different fact tables for the USA in a single
-- year (2021): new_cases from fact_health, new_vaccinations from
-- fact_vaccination, and stringency_index from fact_policy. By aligning
-- everything on (country_id, date_id) and filtering on ISO code and year, we
-- get a daily panel where we can see how cases, vaccinations, and government
-- response evolved side by side. This is very similar to a small dashboard.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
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
-- Later, in the indexing section, this query is a great example to test
-- composite indexes on (country_id, date_id) in the fact tables.


--------------------------------------------------------------------------------------
-- Q21. Materialized view for combined modeling dataset
--
-- This statement creates a materialized view called mv_model_ready that joins
-- fact_health, fact_vaccination, fact_policy, dim_country, and dim_date into
-- one wide table. Each row corresponds to a (country, date) combination with
-- new_cases, total_cases, vaccination metrics, and stringency_index. The idea
-- is that downstream tools (Python, R, etc.) can use this view directly for
-- modeling without having to repeat all of the joins every time.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
CREATE MATERIALIZED VIEW IF NOT EXISTS mv_model_ready AS
SELECT c.iso_code,
       d.date,
       h.new_cases,
       h.total_cases,
       v.new_vaccinations,
       v.total_vaccinations,
       p.stringency_index
FROM fact_health h
LEFT JOIN fact_vaccination v
       ON h.country_id = v.country_id
      AND h.date_id    = v.date_id
LEFT JOIN fact_policy p
       ON h.country_id = p.country_id
      AND h.date_id    = p.date_id
JOIN dim_country c ON h.country_id = c.country_id
JOIN dim_date d    ON h.date_id    = d.date_id;
-- For a quick check we can run:
--   SELECT * FROM mv_model_ready LIMIT 100;
-- and optionally use EXPLAIN ANALYZE to test performance.


--------------------------------------------------------------------------------------
-- Q22. Export model-ready table to CSV (psql only)
--
-- This is not a standard SQL query but a psql meta-command. After mv_model_ready
-- has been created and populated, we can use \copy to export it to a CSV file
-- for external analysis in Python, R, or Excel. This command should be run in
-- a psql terminal, not in the pgAdmin Query Tool.
--------------------------------------------------------------------------------------
-- \copy (SELECT * FROM mv_model_ready)
--   TO 'C:\path\to\mv_model_ready.csv' CSV HEADER;


--------------------------------------------------------------------------------------
-- Q23. NATURAL JOIN example for USA daily new cases
--
-- This small query shows how NATURAL JOIN behaves with our schema. NATURAL JOIN
-- automatically joins on all columns that share the same name in both tables.
-- Here we use it between fact_health and dim_country and then filter on
-- location = 'United States'. While NATURAL JOIN is not recommended for large
-- production systems, it is a nice quick demo showing how the table schemas
-- line up via common column names.
--------------------------------------------------------------------------------------
SELECT
    location,
    date,
    new_cases
FROM fact_health
NATURAL JOIN dim_country
WHERE location = 'United States'
ORDER BY date DESC
LIMIT 10;


--------------------------------------------------------------------------------------
-- Q24. Countries with health data but NO vaccination data (EXCEPT)
--
-- This query is an alternative way to express the idea from Q7 using a set
-- operation. We first build a DISTINCT list of countries that appear in
-- fact_health, then EXCEPT the list of countries that appear in
-- fact_vaccination. The result is the set of countries where we have case
-- data but no vaccination data, written using EXCEPT instead of NOT EXISTS.
--------------------------------------------------------------------------------------
SELECT DISTINCT c.location
FROM dim_country c
JOIN fact_health h ON c.country_id = h.country_id

EXCEPT

SELECT DISTINCT c.location
FROM dim_country c
JOIN fact_vaccination v ON c.country_id = v.country_id
ORDER BY location;


--------------------------------------------------------------------------------------
-- Q25. Countries that have BOTH testing and vaccination data (INTERSECT)
--
-- Here we find the intersection of two sets of countries: those that appear in
-- fact_testing and those that appear in fact_vaccination. We create each set
-- as a DISTINCT list of country names and then use INTERSECT to keep only the
-- countries that are in both lists. This demonstrates the INTERSECT operator
-- and also highlights where the data is relatively complete for both testing
-- and vaccination.
--------------------------------------------------------------------------------------
SELECT DISTINCT c.location
FROM dim_country c
JOIN fact_testing t ON c.country_id = t.country_id

INTERSECT

SELECT DISTINCT c.location
FROM dim_country c
JOIN fact_vaccination v ON c.country_id = v.country_id
ORDER BY location;


--------------------------------------------------------------------------------------
-- Q26. Countries with missing testing data on the latest date
--      and comparison to global average tests on that date
--
-- This final query uses a scalar subquery in the SELECT list. We fix the latest
-- date in a CTE, then find all rows in fact_testing where new_tests is NULL on
-- that date. For each of those countries we also compute the global average
-- new_tests on the same date using a subquery. The result shows which countries
-- are missing testing data when it matters and how that compares to the global
-- level of testing that day.
--------------------------------------------------------------------------------------
-- EXPLAIN ANALYZE
WITH last_date AS (
    SELECT MAX(date) AS date FROM dim_date
)
SELECT
    c.location,
    d.date,
    t.new_tests,
    (
        SELECT AVG(t2.new_tests)
        FROM fact_testing t2
        JOIN dim_date d2 ON t2.date_id = d2.date_id
        WHERE d2.date = (SELECT date FROM last_date)
    ) AS global_avg_new_tests
FROM fact_testing t
JOIN dim_date d    ON t.date_id    = d.date_id
JOIN dim_country c ON t.country_id = c.country_id
WHERE d.date = (SELECT date FROM last_date)
  AND t.new_tests IS NULL
ORDER BY c.location;

--------------------------------------------------------------------------------------
-- End of 03_queries.sql
--------------------------------------------------------------------------------------
