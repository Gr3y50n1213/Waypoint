# F-Droid build recipe

`org.waypoint.waypoint_app.yml` is the build recipe for F-Droid's data repository (`fdroiddata`,
`metadata/org.waypoint.waypoint_app.yml`). F-Droid builds the app from source on its own servers and
signs it itself, so nothing here holds a key. The file is kept in the **canonical form** that
`fdroid rewritemeta` writes (no comments, long lines folded its way): `check-recipe.sh` fails if
it is not, because F-Droid's own checks would.

## Checking it
`docs/fdroid/check-recipe.sh` runs `fdroid lint` and the canonical-form test with a pinned
fdroidserver release. It needs Python 3 and a network. It runs in the project's cloud check
and can be run anywhere with Python. It checks the file's rules only; it does not build
the app. The build steps themselves are what the cloud check's Android job does (an F-Droid
flavour APK from a clean machine).

## Before submitting to F-Droid
1. The public repository exists (done) and the release is tagged `v<versionName>` (`v1.0.0`; not
   yet: tag it only when the release is real).
2. **Replace the server address** `https://waypoint.example.org` in the build line with the real
   address once the domain exists. It is the server the F-Droid build starts with.
3. The versions in the recipe match the toolchain used for the checks: Flutter 3.47.9, Rust
   1.96.0, NDK 28.2.13676358. Raise them together with `deploy/Dockerfile` and
   `.github/workflows`.
4. Open a merge request to `fdroiddata` with the file (`docs/fdroid.md` has the steps and the
   questions reviewers ask).
