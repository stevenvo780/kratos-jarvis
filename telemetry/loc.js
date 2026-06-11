const { Pool } = require("pg");

const pool = new Pool({
  connectionString: process.env.DATABASE_URL,
  ssl: { rejectUnauthorized: false },
  max: 3,
});

// Haversine distance in meters
function distM(lat1, lon1, lat2, lon2) {
  const R = 6371000;
  const dLat = ((lat2 - lat1) * Math.PI) / 180;
  const dLon = ((lon2 - lon1) * Math.PI) / 180;
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos((lat1 * Math.PI) / 180) *
      Math.cos((lat2 * Math.PI) / 180) *
      Math.sin(dLon / 2) ** 2;
  return R * 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
}

// Zones: [name, lat, lon, radiusMeters]
const ZONAS = [
  ["ZoneA", 0.0000, 0.0000, 500],
  ["ZoneB", 0.0000, 0.0000, 3000],
];

function detectarZona(lat, lon) {
  if (lat == null || lon == null) return null;
  // Casa via env vars (set CASA_LAT + CASA_LON in Vercel dashboard)
  const casaLat = parseFloat(process.env.CASA_LAT || "0");
  const casaLon = parseFloat(process.env.CASA_LON || "0");
  if (casaLat !== 0 && distM(lat, lon, casaLat, casaLon) < 400) return "Casa";
  for (const [nombre, zLat, zLon, radio] of ZONAS) {
    if (distM(lat, lon, zLat, zLon) < radio) return nombre;
  }
  return "Tránsito";
}

let tableReady = false;
async function ensureTable(client) {
  if (tableReady) return;
  await client.query(`
    CREATE TABLE IF NOT EXISTS ubicaciones (
      id SERIAL PRIMARY KEY,
      ts TIMESTAMPTZ,
      tipo TEXT,
      lat DOUBLE PRECISION,
      lon DOUBLE PRECISION,
      acc REAL,
      speed REAL,
      batt SMALLINT,
      hr SMALLINT,
      steps INTEGER,
      spo2 SMALLINT,
      stress SMALLINT,
      sleep REAL,
      source TEXT,
      zona TEXT,
      created_at TIMESTAMPTZ DEFAULT NOW()
    )
  `);
  // Add zona column if it doesn't exist yet (for existing tables)
  await client.query(`
    ALTER TABLE ubicaciones ADD COLUMN IF NOT EXISTS zona TEXT
  `).catch(() => {});
  tableReady = true;
}


// ---- Health Connect auto-routing (bridge app posts to /api/loc by mistake) ----
const SALUD_SIMPLE = {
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
const HEALTH_KEYS = [...Object.keys(SALUD_SIMPLE), "sleep", "blood_pressure", "exercise"];
let saludReady = false;
async function ensureSalud(client) {
  if (saludReady) return;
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
  await client.query(
    `CREATE UNIQUE INDEX IF NOT EXISTS salud_uniq ON salud (metric, ts, value)`
  ).catch(() => {});
  saludReady = true;
}
function toDateH(x) {
  if (!x) return null;
  const d = new Date(x);
  return isNaN(d.getTime()) ? null : d;
}
function isHealthPayload(b) {
  return b && typeof b === "object" && b.lat == null && b.lon == null &&
    HEALTH_KEYS.some((k) => Array.isArray(b[k]));
}
async function handleHealth(body, res) {
  const rows = [];
  for (const [metric, cfg] of Object.entries(SALUD_SIMPLE)) {
    const arr = body[metric];
    if (!Array.isArray(arr)) continue;
    for (const r of arr) {
      const val = r[cfg.v];
      const ts = toDateH(r[cfg.t]);
      if (val == null || ts == null) continue;
      rows.push([ts, metric, Number(val), cfg.u, null]);
    }
  }
  if (Array.isArray(body.sleep)) {
    for (const r of body.sleep) {
      const ts = toDateH(r.session_end_time);
      if (ts == null) continue;
      rows.push([ts, "sleep", Number(r.duration_seconds) || null, "s",
        JSON.stringify({ stages: r.stages || null })]);
    }
  }
  if (Array.isArray(body.blood_pressure)) {
    for (const r of body.blood_pressure) {
      const ts = toDateH(r.time);
      if (ts == null) continue;
      rows.push([ts, "blood_pressure", Number(r.systolic) || null, "mmHg",
        JSON.stringify({ diastolic: r.diastolic })]);
    }
  }
  if (Array.isArray(body.exercise)) {
    for (const r of body.exercise) {
      const ts = toDateH(r.end_time);
      if (ts == null) continue;
      rows.push([ts, "exercise", Number(r.duration_seconds) || null, "s",
        JSON.stringify({ type: r.type, distance_meters: r.distance_meters,
          steps: r.steps, start_time: r.start_time })]);
    }
  }
  if (rows.length === 0) {
    res.status(200).json({ ok: true, routed: "salud", inserted: 0, note: "no parsable records" });
    return;
  }
  const client = await pool.connect();
  try {
    await ensureSalud(client);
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
    res.status(200).json({ ok: true, routed: "salud", received: rows.length, inserted });
  } catch (err) {
    console.error("health_route " + err.message);
    res.status(500).send("db_error");
  } finally {
    client.release();
  }
}

module.exports = async (req, res) => {
  let body = req.body || {};
  if (typeof body === "string") {
    try { body = JSON.parse(body); } catch { body = Object.fromEntries(new URLSearchParams(body)); }
  }
  const q = req.query || {};
  const p = { ...q, ...body };

  const TOKEN = process.env.TELEMETRIA_TOKEN;
  const h = req.headers || {};
  const candidates = [
    p.token, q.token,
    (h["authorization"] || "").replace(/^Bearer\s+/i, ""),
    h["x-token"], h["x-api-key"], h["x-webhook-token"], h["x-webhook-secret"], h["x-auth-token"],
  ].map((v) => (v == null ? "" : String(v).trim()));
  const incomingToken = candidates.find((v) => v !== "") || "";
  if (incomingToken !== TOKEN) {
    console.log("AUTH_FAIL method=%s headerKeys=%j queryKeys=%j bodyKeys=%j authPrefix=%s",
      req.method,
      Object.keys(h),
      Object.keys(q),
      body && typeof body === "object" ? Object.keys(body) : typeof body,
      String(h["authorization"] || "").slice(0, 12));
    res.status(401).send("unauthorized");
    return;
  }


  if (isHealthPayload(body)) {
    return await handleHealth(body, res);
  }

  const num = (v) => {
    if (v == null || v === "") return null;
    const n = Number(v);
    return Number.isFinite(n) ? n : null;
  };
  const ts = p.ts
    ? new Date(isNaN(p.ts) ? p.ts : Number(p.ts) * (String(p.ts).length <= 10 ? 1000 : 1))
    : new Date();

  const lat = num(p.lat);
  const lon = num(p.lon);
  const zona = detectarZona(lat, lon);

  const client = await pool.connect();
  try {
    await ensureTable(client);
    await client.query(
      `INSERT INTO ubicaciones (ts, tipo, lat, lon, acc, speed, batt, hr, steps, spo2, stress, sleep, source, zona)
       VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14)`,
      [
        ts,
        p.tipo || "ubicacion",
        lat, lon, num(p.acc), num(p.speed),
        num(p.batt), num(p.hr), num(p.steps), num(p.spo2),
        num(p.stress), num(p.sleep), p.source || null,
        zona,
      ]
    );
    res.status(200).json({ ok: true, zona });
  } catch (err) {
    console.error(err.message);
    res.status(500).send("db_error");
  } finally {
    client.release();
  }
};
