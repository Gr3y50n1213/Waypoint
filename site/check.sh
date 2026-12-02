#!/usr/bin/env bash
# Checks the website without deploying it: the committed pages match their sources, the pages the
# stores ask for exist, nothing loads from outside, and the host's header rules are in place.
#   site/check.sh        (needs Python 3 and git; run from a clean checkout, CI does)
set -uo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
failed=0
ok()  { echo "ok   $*"; }
bad() { echo "FAIL $*"; failed=1; }

py=python3; "$py" -c pass 2>/dev/null || py=python
"$py" site/build.py > /dev/null || { bad "the site does not build"; exit 1; }
if [ -z "$(git status --porcelain -- site/public)" ]; then ok "site/public matches its sources"
else bad "site/public differs from what the sources build; run python site/build.py and commit"; git status --short -- site/public; fi

for page in index privacy terms delete-account report rules health-data costs 404; do
  [ -s "site/public/$page.html" ] && ok "$page.html exists" || bad "$page.html is missing"
done
for f in _headers robots.txt style.css mark.svg; do
  [ -s "site/public/$f" ] && ok "$f exists" || bad "$f is missing"
done

if grep -lE '<(script|iframe|form|object|embed)' site/public/*.html > /dev/null 2>&1; then
  bad "a page contains a script, frame, form or embed"; else ok "no scripts, frames, forms or embeds"; fi
if grep -hE '<(link|img)[^>]*(src|href)="(https?:)?//' site/public/*.html > /dev/null 2>&1; then
  bad "a page loads a stylesheet or picture from another address"; else ok "nothing is loaded from outside"; fi
grep -q "default-src 'none'" site/public/_headers && ok "the content policy starts from nothing allowed" \
  || bad "_headers has no default-src 'none'"
grep -q 'frame-ancestors' site/public/_headers && grep -q 'nosniff' site/public/_headers \
  && ok "_headers sets frame and sniffing rules" || bad "_headers lacks frame-ancestors or nosniff"
grep -q 'href="/style.css"' site/public/404.html && ok "404.html uses root-relative links" \
  || bad "404.html links are not root-relative"

exit "$failed"
