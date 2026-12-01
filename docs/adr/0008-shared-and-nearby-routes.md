# ADR 0008: Shared and nearby routes

Status: **accepted 2026-11-06 by the visionary ("it's all up to you as long as it fits the plan and what people generally want").** Built on the server since S7 (`docs/server-build.md`); the phone side is built from this ADR. Replaces the first draft of this ADR, which proposed an anonymous design and overlooked the public routes the server already has.

## What the plan already says

- Public data (segments, public routes, clubs) is stored in the clear on the server, replicated, and read by anyone signed in (PLAN.md 4 and 5). Everything private stays locked on the phone.
- The server has `PUT/GET/DELETE /v1/routes/{id}` and `GET /v1/routes?bbox=` (`docs/api/social-api.md`, `server/src/segments.rs`). A public route has a name, a sport, a length, a bounding box and a body, and **shows the username of whoever published it**. People you have blocked, and people who have blocked you, never see each other's routes. A route can be withdrawn by its owner.
- UI-SPEC lists "routes near me" from public routes, and the prototype's Maps tab shows it as **Explore** beside **Routes** (yours) and **Segments**.

So this is not a new privacy exception: publishing a route to everyone is the same kind of act as creating a public segment, and it is the person's choice every time.

## Decisions

1. **Publishing is opt-in, per route, from the route's own page**: "Share with everyone". The confirmation says in plain words that the route and the sharer's username will be visible to everyone signed in, and that someone who knows where you run might recognise it.
2. **The phone trims before it uploads**, using the same code as shared activities (`privacy.apply`): every privacy zone is cut out, the first and last 300 m are removed, and a route with less than 1 km left is refused with the reason. What the server receives is only what is shown.
3. **The body of a public route is JSON the phone can read back**: `{"v":1,"points":[[lat,lon,ele?],...]}` (UTF-8), simplified to about 10 m, at most 5,000 points. The server already measures length and the box from `points` and stores the body untouched.
4. **The owner is shown** ("by jo"), as the server API already does. It builds trust in a route and lets people follow the person. A person who wants no name on it does not publish.
5. **Explore** lists public routes inside the map area being looked at (a box at least 5 km across, never the person's position), filtered by sport and closest first. A route can be viewed on the map, saved to Routes, or followed in the next recording (Route to follow).
6. **Stop sharing** is always on the same page and calls `DELETE /v1/routes/{id}`. Deleting the account removes the routes (the database cascades).
7. **Segments** show on the map in their own mode, from `GET /v1/segments?bbox=` (already built), and open the existing segment screen.

## Not decided here (later, each its own decision)

- A popularity count ("used by 12 people") and a heatmap: the plan calls the heatmap "opt-in aggregated"; it needs an opt-in for sharing which cells a person passed through and a server query. Not built.
- Anonymous public routes (no username): a server change; not asked for.
- Smart road-aware routing: a routing engine and road data, its own ADR.

## Tests that prove it

- Trimming: nothing inside a privacy zone and nothing within 300 m of either end is ever in the upload; under 1 km left is refused.
- The body round-trips; the points limit holds.
- Explore lists only what the server returns for the box, filtered by sport, closest first; blocked people never appear (server tests already cover this).
- Stop sharing calls the delete and the page goes back to "Share with everyone".
