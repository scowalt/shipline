UPDATE OR IGNORE tracking_events
SET occurred_at = substr(occurred_at, 1, 19) || (
  WITH zone (hours, observes) AS (
    SELECT
      CASE
        WHEN location LIKE '%, __' AND substr(location, -2) IN ('AL','AR','IL','IA','KS','LA','MN','MS','MO','NE','ND','OK','SD','TN','TX','WI') THEN -6
        WHEN location LIKE '%, __' AND substr(location, -2) IN ('CO','ID','MT','NM','UT','WY','AZ') THEN -7
        WHEN location LIKE '%, __' AND substr(location, -2) IN ('CA','NV','OR','WA') THEN -8
        WHEN location LIKE '%, __' AND substr(location, -2) = 'AK' THEN -9
        WHEN location LIKE '%, __' AND substr(location, -2) IN ('HI','AS') THEN -10
        WHEN location LIKE '%, __' AND substr(location, -2) IN ('PR','VI') THEN -4
        WHEN location LIKE '%, __' AND substr(location, -2) IN ('GU','MP') THEN 10
        ELSE -5
      END,
      NOT ifnull(location LIKE '%, __' AND substr(location, -2) IN ('AZ','HI','AS','PR','VI','GU','MP'), 0)
  ),
  shifted (hours) AS (
    SELECT hours + CASE
      WHEN observes
        AND substr(occurred_at, 1, 19) >= date(substr(occurred_at, 1, 4) || '-03-01', 'weekday 0', '+7 days') || 'T02:00:00'
        AND substr(occurred_at, 1, 19) < date(substr(occurred_at, 1, 4) || '-11-01', 'weekday 0') || 'T02:00:00'
      THEN 1 ELSE 0 END
    FROM zone
  )
  SELECT CASE WHEN hours < 0 THEN '-' ELSE '+' END || printf('%02d', abs(hours)) || ':00' FROM shifted
)
WHERE occurred_at GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]';

DELETE FROM tracking_events
WHERE occurred_at GLOB '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]T[0-9][0-9]:[0-9][0-9]:[0-9][0-9]';
