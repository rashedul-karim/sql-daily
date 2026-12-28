/*
  Problem : Tool control at shift end. Which tools are still checked out at
            18:00, who has them, and which aircraft cannot be released?
  Why     : A tool left in an engine bay is a foreign object damage (FOD) risk.
            No aircraft is signed off while a tool issued against it is missing.
            The data is an event log (OUT / IN), so you need the LAST event per
            tool and the columns from that same row.
  Engine  : Oracle 23ai (multi-row VALUES, DROP TABLE IF EXISTS).
            KEEP (DENSE_RANK LAST) itself works on Oracle 9i and later.
  Data    : Fictional air wing tool crib. Not real.
*/

DROP TABLE IF EXISTS tool_events PURGE;
DROP TABLE IF EXISTS tools PURGE;

CREATE TABLE tools (
    tool_id    VARCHAR2(5)  PRIMARY KEY,
    tool_name  VARCHAR2(40) NOT NULL
);

CREATE TABLE tool_events (
    event_id       NUMBER       PRIMARY KEY,
    tool_id        VARCHAR2(5)  NOT NULL REFERENCES tools,
    event_type     VARCHAR2(3)  NOT NULL CHECK (event_type IN ('OUT', 'IN')),
    event_ts       TIMESTAMP    NOT NULL,
    tech_id        VARCHAR2(8)  NOT NULL,
    aircraft_tail  VARCHAR2(8)  NOT NULL
);

INSERT INTO tools VALUES
('T01', 'Torque wrench 10-50 Nm'),
('T02', 'Safety wire pliers'),
('T03', 'Borescope'),
('T04', 'Rivet gun'),
('T05', 'Inspection mirror');

INSERT INTO tool_events VALUES
( 1, 'T01', 'OUT', TIMESTAMP '2026-03-10 08:05:00', 'TECH07', 'AW-101'),
( 2, 'T01', 'IN',  TIMESTAMP '2026-03-10 11:40:00', 'TECH07', 'AW-101'),
( 3, 'T02', 'OUT', TIMESTAMP '2026-03-10 09:00:00', 'TECH12', 'AW-104'),
( 4, 'T03', 'OUT', TIMESTAMP '2026-03-10 09:30:00', 'TECH03', 'AW-101'),
( 5, 'T03', 'IN',  TIMESTAMP '2026-03-10 12:10:00', 'TECH03', 'AW-101'),
( 6, 'T03', 'OUT', TIMESTAMP '2026-03-10 13:00:00', 'TECH09', 'AW-107'),
( 7, 'T04', 'OUT', TIMESTAMP '2026-03-10 14:15:00', 'TECH12', 'AW-104'),
( 8, 'T01', 'OUT', TIMESTAMP '2026-03-10 15:20:00', 'TECH05', 'AW-107'),
( 9, 'T01', 'IN',  TIMESTAMP '2026-03-10 17:45:00', 'TECH05', 'AW-107'),
(10, 'T05', 'OUT', TIMESTAMP '2026-03-10 17:50:00', 'TECH03', 'AW-101'),
(11, 'T05', 'IN',  TIMESTAMP '2026-03-10 18:20:00', 'TECH03', 'AW-101');
-- Event 11 is after the 18:00 cut-off. (A comment after the semicolon on the
-- same line stops SQL*Plus from seeing the end of the statement.)
COMMIT;

-- Query 1: tools still out at the 18:00 cut-off.
-- KEEP (DENSE_RANK LAST ORDER BY ...) returns the value from the last row
-- in that order. event_id breaks ties if two events share a timestamp.
SELECT t.tool_id,
       t.tool_name,
       MAX(e.tech_id)       KEEP (DENSE_RANK LAST ORDER BY e.event_ts, e.event_id) AS held_by,
       MAX(e.aircraft_tail) KEEP (DENSE_RANK LAST ORDER BY e.event_ts, e.event_id) AS aircraft,
       TO_CHAR(MAX(e.event_ts), 'HH24:MI')                                        AS out_since
FROM   tools t
JOIN   tool_events e ON e.tool_id = t.tool_id
WHERE  e.event_ts < TIMESTAMP '2026-03-10 18:00:00'
GROUP  BY t.tool_id, t.tool_name
HAVING MAX(e.event_type) KEEP (DENSE_RANK LAST ORDER BY e.event_ts, e.event_id) = 'OUT'
ORDER  BY t.tool_id;

-- Query 2: aircraft on hold, with the tools that block release.
WITH open_tools AS (
    SELECT e.tool_id,
           MAX(e.aircraft_tail) KEEP (DENSE_RANK LAST ORDER BY e.event_ts, e.event_id) AS aircraft
    FROM   tool_events e
    WHERE  e.event_ts < TIMESTAMP '2026-03-10 18:00:00'
    GROUP  BY e.tool_id
    HAVING MAX(e.event_type) KEEP (DENSE_RANK LAST ORDER BY e.event_ts, e.event_id) = 'OUT'
)
SELECT aircraft,
       COUNT(*)                                          AS open_tools,
       LISTAGG(tool_id, ', ') WITHIN GROUP (ORDER BY tool_id) AS tool_list
FROM   open_tools
GROUP  BY aircraft
ORDER  BY aircraft;

-- Common mistake: plain MAX() on each column.
--   SELECT tool_id, MAX(event_type), MAX(tech_id), MAX(event_ts)
--   FROM tool_events GROUP BY tool_id;
-- MAX(event_type) is 'OUT' for every tool that was ever issued ('OUT' > 'IN').
-- MAX(tech_id) is the highest ID, not the last holder. For T01 it returns
-- OUT / TECH07, but T01 is back in the crib and TECH05 had it last.
-- Each MAX() picks from a different row. KEEP ties them to one row.
--
-- Second mistake: no cut-off filter. T05 came back at 18:20, so a report run
-- later in the evening hides that it was missing at shift change.
--
-- Alternative: ROW_NUMBER() OVER (PARTITION BY tool_id ORDER BY event_ts DESC,
-- event_id DESC) = 1 in a subquery. Same result, one more pass over the data.

/*
Expected (Query 1):

TOOL_ID  TOOL_NAME           HELD_BY  AIRCRAFT  OUT_SINCE
-------  ------------------  -------  --------  ---------
T02      Safety wire pliers  TECH12   AW-104    09:00
T03      Borescope           TECH09   AW-107    13:00
T04      Rivet gun           TECH12   AW-104    14:15
T05      Inspection mirror   TECH03   AW-101    17:50

Expected (Query 2):

AIRCRAFT  OPEN_TOOLS  TOOL_LIST
--------  ----------  ---------
AW-101             1  T05
AW-104             2  T02, T04
AW-107             1  T03
*/
