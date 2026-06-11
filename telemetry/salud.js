const { Pool } = require("pg");

const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  ssl: { rejectUnauthorized: false },
  max: 3,
});

// metric_key -> { valueKey, timeKey, unit }
const SIMPLE = {
  heart_rate: { v: "bpm", t: "time", u: "bpm" },
  resting_heart_rate: { v: "bpm", t: "time", u: "bpm" },
  heart_rate_variability: { v: "rmssd_millis", t: "time", u: "ms" },
  steps: { v: "count", t: "end_time", u: "count" },
  distance: { v: "meters", t: "end_time", u: "m" },
  active_calories: { v: "calories", t: "end_time", u: "kcal" },
  total_calories: { v: "calories", t: "end_time", u: "kcal" },
  oxygen_saturation: { v: "percentage", t: "time", u: "%" },
  respiratory_rate: { v: "rate", t: "time", u: "rpm" },
  body_temperature: { v: "celsius", t: "time", u: "C" },
  skin_temperature: { v: "delta_celsius", t: "time", u: "dC" },
  weight: { v: "kilograms", t: "time", u: "kg" },
  height: { v: "meters", t: "time", u: "m" },
  vo2_max: { v: "ml_per_kg_per_min", t: "time", u: "ml/kg/min" },
  blood_glucose: { v: "mmol_per_liter", t: "time", u: "mmol/L" },
  basal_metabolic_rate: { v: "watts", t: "time", u: "W" },
  body_fat: { v: "percentage", t: "time", u: "%" },
  lean_body_mass: { v: "kilograms", t: "time", u: "kg" },
  bone_mass: { v: "kilograms", t: "time", u: "kg" },
  hydration: { v: "liters", t: "end_time", u: "L" },
};

let tableReady = false;
async function ensureTable(client) {
  if (tableReady) return;
  await client.query(`
    CREATE TABLE IF NOT EXISTS salud (
      id SERIAL PRIMARY KEY,
      ts TIMESTAMPTZ,
      metric TEXT,
      value DOUBLE PRECISION,
      unit TEXT,
      extra JSONB,
      source TEXT DEFAULT 'health_connect',
      created_at TIMESTAMPTZ DEFAULT NOW()
    )
  `);
  await client.query(`
    CREATE UNIQUE INDEX IF NOT EXISTS salud_uniq ON salud (metric, ts, value)
  `).catch(() => {});
  tableReady = true;
}

function toDate(s) {
  if (!s) return null;
  const d = new Date(s);
  return isNaN(d.getTime()) ? null : d;
}

module.exports = async (req, res) => {
  const TOKEN = process.env.TELEMETRIA_TOKEN;
  const qtoken = (req.query && req.query.token) || "";
  const body = req.body && typeof req.body === "object" ? req.body : {};
  const btoken = body.token || "";
  const h = req.headers || {};
  const auth = h.authorization || h.Authorization || "";
  const htoken = String(auth).replace(/^Bearer\s+/i, "") || h["x-auth-token"] || h["x-token"] || "";
  console.log("salud_diag " + JSON.stringify({
    ct: h["content-type"] || null,
    hasQ: !!qtoken, hasB: !!btoken, hasH: !!htoken,
    bodyType: typeof req.body,
    bodyKeys: (req.body && typeof req.body === "object") ? Object.keys(req.body).slice(0,15) : null,
    authPrefix: auth ? String(auth).slice(0,10) : null
  }));
  if (![String(qtoken), String(btoken), String(htoken)].includes(String(TOKEN))) {
    res.status(401).send("unauthorized");
    return;
  }


  const rows = []; // [ts, metric, value, unit, extraJsonOrNull]

  for (const [metric, cfg] of Object.entries(SIMPLE)) {
    const arr = body[metric];
    if (!Array.isArray(arr)) continue;
    for (const r of arr) {
      const val = r[cfg.v];
      const ts = toDate(r[cfg.t]);
      if (val == null || ts == null) continue;
      rows.push([ts, metric, Number(val), cfg.u, null]);
    }
  }

  if (Array.isArray(body.sleep)) {
    for (const r of body.sleep) {
      const ts = toDate(r.session_end_time);
      if (ts == null) continue;
      rows.push([ts, "sleep", Number(r.duration_seconds) || null, "s",
        JSON.stringify({ stages: r.stages || null })]);
    }
  }

  if (Array.isArray(body.blood_pressure)) {
    for (const r of body.blood_pressure) {
      const ts = toDate(r.time);
      if (ts == null) continue;
      rows.push([ts, "blood_pressure", Number(r.systolic) || null, "mmHg",
        JSON.stringify({ diastolic: r.diastolic })]);
    }
  }

  if (Array.isArray(body.exercise)) {
    for (const r of body.exercise) {
      const ts = toDate(r.end_time);
      if (ts == null) continue;
      rows.push([ts, "exercise", Number(r.duration_seconds) || null, "s",
        JSON.stringify({ type: r.type, distance_meters: r.distance_meters,
          steps: r.steps, start_time: r.start_time })]);
    }
  }

  if (rows.length === 0) {
    res.status(200).json({ ok: true, inserted: 0, note: "no parsable records" });
    return;
  }

  const client = await pool.connect();
  try {
    await ensureTable(client);
    let inserted = 0;
    for (const [ts, metric, value, unit, extra] of rows) {
      const r = await client.query(
        `INSERT INTO salud (ts, metric, value, unit, extra)
         VALUES ($1,$2,$3,$4,$5)
         ON CONFLICT (metric, ts, value) DO NOTHING`,
        [ts, metric, value, unit, extra]
      );
      inserted += r.rowCount;
    }
    res.status(200).json({ ok: true, received: rows.length, inserted });
  } catch (err) {
    console.error(err.message);
    res.status(500).send("db_error");
  } finally {
    client.release();
  }
};
