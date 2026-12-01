# Connecting other makers' devices without breaking Waypoint's privacy (proposal, 2026-11-07)

Asked by the visionary: when we connect Garmin, Polar, Suunto, COROS, Wahoo and others, how do
we keep our privacy goals (personal data stays on the phone, or reaches our server only encrypted)?

## The problem
Most makers share workouts through their own cloud service, and most of those services are built
to send the data **to the app's server**: the maker pushes each new workout (Garmin, Polar,
Suunto), or calls the server to say there is one to fetch. That means a workout would arrive at
Waypoint's server readable, which is exactly what our rule forbids. Each maker also needs
Waypoint to apply to its developer programme (the visionary applies; work order stage 3.4).

## What we can do, best first

**1. Keep it on the phone where the maker allows it (no server involved).**
- **Health Connect**: Samsung Health, Fitbit, Google, Withings, Oura, Polar, Zepp and others write
  workouts there; Waypoint reads them on the phone (built, stage 3.1), and can save its own
  recordings there for those apps when the person turns that on (off by default, route separately).
- **Standard Bluetooth sensors**: any brand's heart-rate strap or watch that shares heart rate,
  footpods, cadence and speed sensors, power meters, smart treadmills and bikes, straight to the
  phone (built, stage 3.3).
- **Files**: FIT, GPX and TCX from any watch, and the Strava archive (built).
For many people this covers everything, and it never touches a server.

**2. The phone fetches, the server only holds the keys to the door (recommended for cloud makers).**
Where a maker's service lets an app fetch workouts with the person's own sign-in token, the
phone does the fetching: Waypoint's server only takes part in the sign-in step (the makers
require a secret that cannot live in the app), hands the phone its token, and is told by the
maker that something new is waiting (a "ping" that says which person, not what they did). The
phone then downloads the workout from the maker itself, seals it like any other activity, and the
server never sees its contents. Where a maker requires every request to be signed with the app's
secret (Garmin's older API does), the server can **sign the request for the phone without seeing
the answer**: the phone asks "sign this address", sends it to the maker itself, and the reply goes
straight to the phone.
- What the server sees: that a person connected a maker, when a new workout exists, and the
  token while handing it over (never stored readable). Listed in `what-the-server-sees.md`.

**3. Sealed on arrival, for makers that only push data to a server.**
If a maker can only push whole workouts to a server, the server seals each one to the person's
own public key the moment it arrives (the same envelopes clubs and messages use), keeps only the
sealed copy for the phone to collect, and never writes the readable form anywhere. The readable
workout exists only in the server's memory for that moment. This is weaker than 1 and 2, so it is
labelled on the connection screen ("passes through Waypoint's server, sealed on arrival") and is
only used where nothing better exists.

**Always, whatever the route**
- Each connection is the person's choice, off until they switch it on, one maker at a time, with
  what is shared listed (workouts only; no sleep, weight or location history unless asked).
- Disconnecting revokes the maker's token and deletes anything waiting on the server.
- One workout, one entry: a maker's copy of a run recorded here is joined into it, never added
  twice (core `same.rs`).
- Self-hosted servers: each host would need its own approval from each maker, so cloud makers are
  realistically only on the main Waypoint server; Health Connect, Bluetooth and files work
  everywhere.

**Firm rules for any maker connection (visionary, 2026-11-07: nothing sensitive goes to anyone
but the person, and it cannot be undone)**
- Sealed to the person: every workout is sealed with the person's own key before it is stored
  anywhere outside their phone. Only their own devices hold the key to open it. Waypoint's server,
  its host and anyone who copies the server cannot open it, and no one can reverse the seal
  later. If the person loses every device and their recovery key, the sealed copies are lost
  too (the maker still has its own copy to fetch again).
- The sign-in token stays on the phone (Android Keystore). The server only sees it in the
  moment it signs or relays a request, and never stores it.
- Pings carry no names: the maker's user number is stored only as a keyed hash, enough to wake
  the right phone. A copy of the database shows neither who is connected to which maker nor
  their maker account.
- Least asked for: workouts only (time, sport, distance, heart rate, route). Never sleep,
  weight, stress, menstrual or location history, even if the maker offers it.
- Nothing goes the other way: Waypoint sends nothing about the person to the maker beyond the
  sign-in itself, unless the person later chooses to upload a workout.
- Route 3 hardening: the readable workout lives only in the memory of a small worker with no
  disk, no logs and no crash dumps, is sealed within the same request, and is dropped.
- The maker's own rules are followed: delete on disconnect, honour their deregistration notice,
  and show their name where their data appears. If a maker requires its data to sit readable on
  our server, that maker is not connected.
- Each connection screen says which route it uses and that the maker itself keeps its own copy
  (that is between the person and the maker; Waypoint cannot change it).

## Recommendation
Build 1 everywhere (mostly done), use 2 for every cloud maker that allows it, 3 only where a
maker gives no other way, and say plainly on each connection which route it takes. To decide with
the visionary when the first maker approves Waypoint.
