CREATE OR REPLACE TABLE `tiki-dwh.commercial.pricing_fact__salesrule_attributes_daily`
PARTITION BY date
CLUSTER BY sr_id
AS
WITH
  daily_segments AS (
    SELECT
      sr_id,
      conditions_config,
      simple_action,
      is_activation,
      min_amount,
      discount_amount,
      discount_max,
      seller_id,
      is_rss,
      coupon_type,
      free_ship_plan_ids,
      -- Use active_from/active_to similar to effective_from/effective_to
      COALESCE(
        active_from,
        TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 365 DAY)
      ) AS active_from,
      COALESCE(active_to, CURRENT_TIMESTAMP()) AS active_to,
      date
    FROM
      `tiki-dwh.commercial.pricing_dim__salesrule_active_period_scd`
    CROSS JOIN
      UNNEST(
        GENERATE_DATE_ARRAY(
          COALESCE(
            DATE(active_from, '+7'),
            CURRENT_DATE('+7') - 365
          ),
          DATE(
            TIMESTAMP_SUB(
              COALESCE(active_to, CURRENT_TIMESTAMP()),
              INTERVAL 1 MICROSECOND
            ),
            '+7'
          ),
          INTERVAL 1 DAY
        )
      ) AS date
  ),

  daily_durations AS (
    -- This CTE calculates the exact duration (in hours) each set of attributes
    -- was active on a specific date, handling changes that happen mid-day.
    SELECT
      sr_id,
      date,
      conditions_config,
      simple_action,
      is_activation,
      min_amount,
      discount_amount,
      discount_max,
      seller_id,
      is_rss,
      coupon_type,
      free_ship_plan_ids,
      TIMESTAMP_DIFF(
        LEAST(
          active_to,
          TIMESTAMP_ADD(TIMESTAMP(date, '+7'), INTERVAL 1 DAY) -- End of the day
        ),
        GREATEST(
          active_from,
          TIMESTAMP(date, '+7') -- Start of the day
        ),
        SECOND
      ) / 3600.0 AS duration_hours
    FROM
      daily_segments
  ),

  aggregated_durations AS (
    -- This sums up durations in case a rule toggles on/off multiple
    -- times with the same attributes within a single day.
    SELECT
      sr_id,
      date,
      conditions_config,
      simple_action,
      is_activation,
      min_amount,
      discount_amount,
      discount_max,
      seller_id,
      is_rss,
      coupon_type,
      free_ship_plan_ids,
      SUM(duration_hours) AS total_duration_hours
    FROM
      daily_durations
    GROUP BY all
  ),

  final_daily_rule AS (
    -- This selects the single set of attributes that was active for the
    -- longest duration for each sr_id on each date.
    SELECT
      sr_id,
      date,
      conditions_config,
      simple_action,
      is_activation,
      min_amount,
      discount_amount,
      discount_max,
      seller_id,
      is_rss,
      coupon_type,
      free_ship_plan_ids,
    FROM
      aggregated_durations
    QUALIFY
      ROW_NUMBER() OVER (
        PARTITION BY
          sr_id,
          date
        ORDER BY
          -- Order by duration descending to get the dominant one
          total_duration_hours DESC,
          -- Add tie-breakers, similar to 'sale_price ASC' in your example
          discount_amount ASC,
          discount_max ASC,
          simple_action ASC
      ) = 1
  )

-- Final selection, filtered for the last year
SELECT
  *
FROM
  final_daily_rule
WHERE
  date >= CURRENT_DATE('+7') - 365;