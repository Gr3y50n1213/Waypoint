# ADR 0029: no person reviews reported content (2026-11-17)

## Status
Decided by the owner, 2026-11-17: "There shouldn't be a human in the loop ... because this is
open source and that would require community effort on sensitive matters."

## Decision
Every decision about reported content is made by the automatic system; nobody (the server's
owner, a moderator or a community volunteer) is asked to open, look at or judge reported
content.
- Reports, weighted by trust, blur and hide (ADR 0028). Appeals are a second automatic count
  that uses only long-standing members' reports; there is no "ask a person" path.
- Notices from the website (intimate images under the US TAKE IT DOWN Act, copyright under
  DMCA 512, EU DSA notices) act automatically when they are complete: the item is removed, the
  poster is told the rule and can answer; a copyright counter-notice restores the item after the
  legal waiting period unless the sender says they have gone to court.
- Child safety: a qualifying report hides the item at once and holds it as evidence for a year
  (even through account deletion). The server sends the report to NCMEC's CyberTipline itself,
  with the held item, so nobody opens it.
- The owner's page shows what the system did, as a log without content, for the transparency
  report.

## What still needs a person (correspondence only, never content)
- A one-time registration with NCMEC as an electronic service provider, and a DMCA agent
  registration, in the operator's name.
- A contact address for law enforcement, courts and legal letters.
- Choosing the operator and accepting the legal texts.

## Open points for a lawyer
- Whether an automatic CyberTipline report from a user report (no hash match, nobody viewing)
  meets 18 U.S.C. 2258A, and the risk of reporting an innocent person when the report is false.
- GDPR article 22: whether an automatic hide, strike or suspension is a decision with a
  "similarly significant" effect that requires a person to look on request.
- EU DSA article 20 (complaints decided under supervision of qualified staff): believed not to
  apply to micro and small enterprises; to be confirmed.

## Consequences
- The "Ask a person to look" and owner review buttons drafted on 2026-11-17 are dropped from the
  mock-ups (canvas "Waypoint compliance screens", boards 5 and 6).
- Legal texts must not promise human review; docs/legal/ is updated to match.
