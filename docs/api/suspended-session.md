# The appeal-only session of a suspended account (2026-11-17)

Safety review M6: a suspended account could not sign in, so it could never appeal the strikes
that suspended it. Now it can sign in, but that session can do only a few things. The server
decides this on every request from the account's suspension (server/src/routes.rs,
`authenticate_appeal_only`); nothing the app sends can widen it.

## What the app sees on sign-in
Password (`POST /v1/auth/login/finish`), passkey (`POST /v1/passkeys/login/finish`) and device-key
(`POST /v1/auth/device/finish`) sign-ins answer as before, with one more field:

```json
{"session_token": "...", "account_id": "...", "expires_ms": 0, "suspended": true}
```

`suspended` is `false` for everyone else. `GET /v1/me` carries the same field, so an app that
was already signed in can tell too. A suspension ends the account's sessions, so an app that was
signed in gets 401 and signs in again.

When `suspended` is true the app shows an appeal-only screen: why (the strikes from
`GET /v1/me/standing` and the notices), the appeal button per strike, "Download your data" and
"Delete your account". Nothing else.

## What works in that session
| Call | |
|---|---|
| `GET /v1/me` | who you are, with `suspended: true` |
| `GET /v1/me/standing` | `{standing: "suspended", strikes: [{kind, id, rule?, decided, given_ms, ends_ms, appeal_until_ms?}], hidden: [...]}` (fields in social-api.md, "Moderation by weighted reports") |
| `POST /v1/appeals/{kind}/{id}` | appeal a strike, as usual (`restored` or `kept`; `waiting` only while a child-safety hold is on) |
| `GET /v1/notifications`, `POST /v1/notifications/read` | your notices: which item, `rule` and `decided` |
| `GET /v1/verdicts/{kind}/{id}` | the signed verdict on your own item |
| `GET /v1/me/export` | your data |
| `GET /v1/blobs`, `GET /v1/blobs/{id}`, `GET /v1/me/key-bundle` | your backups and the sealed key bundle that opens them, so the download is complete |
| `POST /v1/auth/logout` | sign out |
| `DELETE /v1/me` | delete the account (needs a fresh password or passkey sign-in, as always) |

Every other call answers `403 {"error": "this account is suspended"}`, the same for all of them.

## When the suspension ends
A suspension from strikes lifts as soon as fewer than four strikes count: when one fades (the
hourly upkeep) or when an appeal clears one. The same session then works fully again; the app
can check `GET /v1/me` after an appeal that answered `restored`. A suspension the owner made by
command (for a legal order) lifts only by the owner's command.
