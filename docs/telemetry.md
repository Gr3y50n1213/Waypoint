# Telemetry and diagnostics

Written to meet `AGENT-GUARDRAILS.md` section 4.6.

## What the app sends: nothing

The app has no analytics, no crash-reporting service and no network connection of its own. Maps are read from files on the phone. This was checked on a debug build by listing the app's open sockets (only a debug loopback listener on one phone); a full capture of a release build is still open (`docs/open-questions.md` item 18).

## What the app records locally

`app/lib/diagnostics.dart` keeps a list of up to 200 short lines in memory, for things that went wrong without stopping the app (a background poll that failed, a setting that could not be saved, a map file that could not be read). It is lost when the app closes.

Each line has a time, a place name in the code and a short error message. Before a line is stored, anything that looks like a coordinate (a decimal number with three or more places), a long number (six or more digits, such as an id or a timestamp) or a file path is replaced, and the message is cut to 160 characters. Tests cover this in `app/test/diagnostics_test.dart`.

It never contains activity data, tracks, heart rates, names, places or keys.

## What the user can do with it

You > About > Diagnostics shows the list, newest first. The user can copy it to the clipboard or clear it. Nothing is sent anywhere by the app. The user decides whether to paste it into a report, and can read it first.

## Not built yet

- A saved (on-disk) log that survives restarts.
- A "report a problem" flow that attaches this list.
- Server-side operational metrics and health checks (there is no server yet).
- Native (Kotlin) errors are written to the Android system log, not to this list.
