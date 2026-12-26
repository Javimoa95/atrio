# Rutas: API shared by the ATRIO iPhone app and the PC hub

The iPhone app calls these through VisionClaude's `/app/*` proxy with its own key, the same way as `/app/status`.
For example, `GET https://origen.example.com/app/rides` goes to the hub's `GET /api/rides`.
All bodies are JSON. Times are Unix **milliseconds**. Distances are metres, speeds m/s and durations seconds.

## Ride upload (when a ride ends)
`POST /rides`
```json
{ "id": "uuid made by the phone (re-uploading the same id replaces it)",
  "mode": "car" | "moto",
  "carplay": true,
  "name": "optional",
  "points": [[t_ms, lat, lon, alt_m, speed_mps, hacc_m], ...] }
```
- Send every point with horizontal accuracy under 50 m, about 1 per second; the PC simplifies them.
- If the upload fails, keep the ride queued on the phone and retry later.

→ `{ ok, ride: Summary, compare: Compare | null }`

**Summary**
```
{ id, mode, name, start, end, dur, moving, dist, avg, avgMoving, max, elevGain, stops,
  poly: [[lat,lon],...] (simplified, ~150 pts), bbox: [minLat,minLon,maxLat,maxLon], route: routeId|null, carplay }
```

**Compare** (when the ride matches a route done before)
```
{ route, routeName, times: n, best: dur, avg: dur, rank: 1-based (1 = new best), deltaBest: dur - best }
```

## Lists and details
- `GET /rides?mode=car|moto&limit=50&before=<start ms>`
  → `{ rides: Summary[], total }`, newest first.
- `GET /rides/<id>`
  → `{ ride: Summary, points: [[t,lat,lon,alt,speed]...], compare: Compare|null }`
- `GET /rides/<id>/gpx` → GPX 1.1 text.
- `POST /rides/<id>/edit` `{ name?, mode? }` → `{ ok, ride }`
- `POST /rides/<id>/delete` → `{ ok }`
- `GET /rides/stats?period=week|month|year|all`
  → `{ period, totals: { all, car, moto }, buckets, longest, fastest, records }`
  - Each total: `{ n, dist, dur, moving, max }`.
  - `buckets`: `[{ label, start, car: dist, moto: dist }]`, so the phone can draw the bar chart.
  - `longest` and `fastest` are Summary.
- `GET /rides/routes`
  → `{ routes: [{ id, name, times, best, avg, dist, start: [lat,lon], end: [lat,lon], bestProfile: [[secondsFromStart, metresFromStart]...] }] }`
  - `bestProfile` lets the phone show "vs your best" live.
  - To do that: when a ride starts within 300 m of a route's start, compare the elapsed time at the same distance done.
- `GET /rides/heat` → `{ lines: [[[lat,lon]...]...] }`, every ride simplified, for the "everywhere you've been" map.
- `POST /rides/route/<routeId>/name` `{ name }` → `{ ok }`

## Live location (WhatsApp link)
- `GET /rides/contacts`
  → `{ whatsapp: "conectado" | "sin vincular" | ..., recent: [{ jid, name }], last: [jid...] }`
  - `recent` holds up to 40 one-to-one chats, newest first; no message text ever leaves the PC.
  - `last` is the people picked last time, for preselecting.
- `POST /live/start` `{ mode, to: [jid...] }`
  → `{ id, url, sent: [{ jid, name, ok, error? }], whatsapp }`
  - `url` is the public link, `https://origen.example.com/live/<id>`.
  - Since 2026-12-22 the hub never sends WhatsApp messages: `to` is ignored and `sent` is always `[]`. The phone shares `url` itself (WhatsApp's chat picker via `whatsapp://send?text=`, or the iOS share sheet), so nothing goes out from the user's account through JARVIS.
  - `to` may be empty: the link is just created, to share by hand.
- `POST /live/<id>/point` `{ points: [[t,lat,lon,speed]...], dist, dur }`
  - Send every ~5 s while sharing, with any points not yet sent.
- `POST /live/<id>/stop` → `{ ok }`
  - From then on the link shows "Ruta terminada" and no position.
- A link also dies on its own after 20 min with no points, or 16 h in total.

The public page `/live/<id>` (no key, unguessable 32-hex id) shows a live map with the last position, the trail, speed and elapsed time.
