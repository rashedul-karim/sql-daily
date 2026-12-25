/*
  Problem : Each ground radar site sends a heartbeat every 10 minutes.
            Report every hour, per site, with fewer than 3 heartbeats.
            Hours with zero heartbeats must appear too.
  Why     : GROUP BY only returns hours that have rows. A full outage has no
            rows, so it vanishes from the report. The worst hour is the one
            you never see. Fix: build the expected grid first, then LEFT JOIN.
  Engine  : SQL Server 2022 (GENERATE_SERIES and DATE_BUCKET).
            GENERATE_SERIES needs database compatibility level 160.
  Data    : Fictional air wing sensor sites. Not real.
*/

DROP TABLE IF EXISTS dbo.heartbeat;
DROP TABLE IF EXISTS dbo.sensor_site;

CREATE TABLE dbo.sensor_site (
    site_id   varchar(5)  NOT NULL PRIMARY KEY,
    site_name varchar(30) NOT NULL
);

CREATE TABLE dbo.heartbeat (
    site_id varchar(5)   NOT NULL REFERENCES dbo.sensor_site (site_id),
    beat_ts datetime2(0) NOT NULL,
    CONSTRAINT pk_heartbeat PRIMARY KEY (site_id, beat_ts)
);

INSERT INTO dbo.sensor_site (site_id, site_name)
VALUES ('GR-1', 'North ridge'), ('GR-2', 'Coastal'), ('GR-3', 'Hill post');

-- 36 beats per site: every 10 minutes from 00:00 to 05:50.
INSERT INTO dbo.heartbeat (site_id, beat_ts)
SELECT s.site_id,
       DATEADD(MINUTE, 10 * g.value, CAST('2026-04-01T00:00:00' AS datetime2(0)))
FROM dbo.sensor_site AS s
CROSS JOIN GENERATE_SERIES(0, 35) AS g;

-- Break the feed on purpose.
DELETE FROM dbo.heartbeat                        -- GR-2: full outage 02:00-02:59
WHERE site_id = 'GR-2' AND beat_ts >= '2026-04-01T02:00:00' AND beat_ts < '2026-04-01T03:00:00';

DELETE FROM dbo.heartbeat                        -- GR-1: only 2 beats at 04:00
WHERE site_id = 'GR-1'
  AND beat_ts IN ('2026-04-01T04:10:00', '2026-04-01T04:30:00',
                  '2026-04-01T04:40:00', '2026-04-01T04:50:00');

DELETE FROM dbo.heartbeat                        -- GR-3: silent from 04:00
WHERE site_id = 'GR-3' AND beat_ts >= '2026-04-01T04:00:00';

-- Solution
DECLARE @from  datetime2(0) = '2026-04-01T00:00:00',
        @hours int          = 6;

WITH hours AS (                                  -- the expected grid: 6 hours
    SELECT DATEADD(HOUR, value, @from) AS hour_start
    FROM GENERATE_SERIES(0, @hours - 1)
),
beats AS (                                       -- what actually arrived
    SELECT site_id,
           DATE_BUCKET(HOUR, 1, beat_ts, @from) AS hour_start,
           COUNT(*)                             AS beats
    FROM dbo.heartbeat
    WHERE beat_ts >= @from
      AND beat_ts <  DATEADD(HOUR, @hours, @from)   -- sargable range
    GROUP BY site_id, DATE_BUCKET(HOUR, 1, beat_ts, @from)
)
SELECT s.site_id,
       h.hour_start,
       COALESCE(b.beats, 0)                                 AS beats,
       CASE WHEN b.beats IS NULL THEN 'NO SIGNAL'
            ELSE 'DEGRADED' END                             AS status
FROM dbo.sensor_site AS s
CROSS JOIN hours AS h                            -- every site x every hour
LEFT JOIN beats AS b
       ON b.site_id    = s.site_id
      AND b.hour_start = h.hour_start
WHERE COALESCE(b.beats, 0) < 3
ORDER BY s.site_id, h.hour_start;

-- Common mistake: group the raw table and filter.
--   SELECT site_id, DATE_BUCKET(HOUR, 1, beat_ts) AS hour_start, COUNT(*) AS beats
--   FROM dbo.heartbeat
--   GROUP BY site_id, DATE_BUCKET(HOUR, 1, beat_ts)
--   HAVING COUNT(*) < 3;
-- Returns only GR-1 04:00. The three NO SIGNAL hours have no rows to count.
--
-- Before 2022: build the hour grid with a numbers table or a recursive CTE,
-- and bucket with DATEADD(HOUR, DATEDIFF(HOUR, @from, beat_ts), @from).

/*
Expected:

site_id  hour_start           beats  status
-------  -------------------  -----  ---------
GR-1     2026-04-01 04:00:00  2      DEGRADED
GR-2     2026-04-01 02:00:00  0      NO SIGNAL
GR-3     2026-04-01 04:00:00  0      NO SIGNAL
GR-3     2026-04-01 05:00:00  0      NO SIGNAL
*/
