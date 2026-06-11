const { Pool } = require("pg");

const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  ssl: { rejectUnauthorized: false },
  max: 2,
});

function minAgo(ts) {
  if (!ts) return null;
  return Math.round((Date.now() - new Date(ts).getTime()) / 60000);
}

// Read-only state endpoint. GET with ?token=ESTADO_TOKEN.
// Returns latest location (+zona, freshness) and latest health metrics.
module.exports = async (req, res) => {
  const q = req.query || {};
  const h = req.headers || {};
  const incoming = String(
    q.token || (h["authorization"] || "").replace(/^Bearer\s+/i, "") || h["x-token"] || ""
  ).trim();
  const expected = (process.env.ESTADO_TOKEN || "").trim();
  if (!expected || incoming !== expected) {
    res.status(401).send("unauthorized");
    return;
  }

  const client = await pool.connect();
  try {
    const loc = await client.query(
      `SELECT ts, lat, lon, acc, speed, batt, zona, source
       FROM ubicaciones
       WHERE lat IS NOT NULL
       ORDER BY ts DESC LIMIT 1`
    );
    // last value per health metric in the last 24h (salud table may not exist yet)
    const vit = {};
    try {
      const salud = await client.query(
        `SELECT DISTINCT ON (metric) metric, value, unit, ts
         FROM salud
         WHERE ts > NOW() - INTERVAL 24 hours
         ORDER BY metric, ts DESC`
      );
      for (const r of salud.rows) {
        vit[r.metric] = { value: r.value, unit: r.unit, min_ago: minAgo(r.ts) };
      }
    } catch (e) {
      // salud table not created yet; no vitals
    }
    const l = loc.rows[0] || null;
    res.status(200).json({
      ok: true,
      now: new Date().toISOString(),
      ubicacion: l
        ? {
            zona: l.zona,
            lat: l.lat,
            lon: l.lon,
            acc: l.acc,
            speed: l.speed,
            batt: l.batt,
            source: l.source,
            min_ago: minAgo(l.ts),
            ts: l.ts,
          }
        : null,
      vitales: vit,
    });
  } catch (err) {
    console.error("estado " + err.message);
    res.status(500).send("db_error");
  } finally {
    client.release();
  }
};
