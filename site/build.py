"""Builds the Waypoint website: site/src/*.md (plus the privacy policy, terms and health data
pages, which live in app/assets so the app shows the same words) into
site/public/*.html. Plain static pages: no scripts, no outside fonts, no analytics, no cookies.

    python site/build.py

Only what the pages use is supported: headings, paragraphs, bullet lists (nested by two
spaces), **bold**, `code` and [links](url).
"""
import html
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent
SRC = ROOT / "src"
OUT = ROOT / "public"
REPO = ROOT.parent

# (output name, source file, title in the menu, or None to leave it out of the menu)
PAGES = [
    ("index.html", SRC / "index.md", "Home"),
    ("privacy.html", REPO / "app" / "assets" / "privacy_policy.md", "Privacy"),
    ("rules.html", SRC / "rules.md", "Community rules"),
    ("terms.html", REPO / "app" / "assets" / "terms.md", "Terms"),
    ("health-data.html", REPO / "app" / "assets" / "health_data.md", "Health data"),
    ("report.html", SRC / "report.md", "Report"),
    ("delete-account.html", SRC / "delete-account.md", "Delete your account"),
    ("costs.html", SRC / "costs.md", "Costs"),
    # Served for any address that is not a page, at any depth, so its links start at the root.
    ("404.html", SRC / "404.md", None),
]


def inline(text: str) -> str:
    t = html.escape(text, quote=False)
    t = re.sub(r"`([^`]+)`", r"<code>\1</code>", t)
    t = re.sub(r"\*\*([^*]+)\*\*", r"<strong>\1</strong>", t)

    def link(m: re.Match) -> str:
        label, url = m.group(1), m.group(2)
        if url.endswith(".md"):
            url = url[:-3] + ".html"
        return f'<a href="{html.escape(url)}">{label}</a>'

    return re.sub(r"\[([^\]]+)\]\(([^)\s]+)\)", link, t)


def to_html(md: str) -> tuple[str, str]:
    """The page body and its first heading."""
    out: list[str] = []
    title = "Waypoint"
    para: list[str] = []
    depth = 0  # open <ul> levels

    def close_para():
        if para:
            out.append("<p>" + inline(" ".join(para)) + "</p>")
            para.clear()

    def close_lists(to: int = 0):
        nonlocal depth
        while depth > to:
            out.append("</li></ul>")
            depth -= 1

    for raw in md.splitlines():
        line = raw.rstrip()
        if not line.strip():
            close_para()
            continue
        m = re.match(r"^(#{1,3}) (.*)$", line)
        if m:
            close_para()
            close_lists()
            level = len(m.group(1))
            if level == 1 and title == "Waypoint":
                title = m.group(2)
            out.append(f"<h{level}>{inline(m.group(2))}</h{level}>")
            continue
        if line.startswith("|"):
            close_para()
            close_lists()
            cells = [c.strip() for c in line.strip().strip("|").split("|")]
            if all(re.fullmatch(r":?-+:?", c) for c in cells):
                continue  # the line under the header
            if out and out[-1] == "</table>":
                out.pop()  # reopen the table this row belongs to
                tag = "td"
            else:
                out.append("<table>")
                tag = "th"
            out.append("<tr>" + "".join(f"<{tag}>{inline(c)}</{tag}>" for c in cells) + "</tr>")
            out.append("</table>")
            continue
        m = re.match(r"^( *)- (.*)$", line)
        if m:
            close_para()
            want = len(m.group(1)) // 2 + 1
            if want > depth:
                while depth < want:
                    out.append("<ul><li>")
                    depth += 1
            else:
                close_lists(want)
                out.append("</li><li>")
            out.append(inline(m.group(2)))
            continue
        if depth and raw.startswith(" " * (2 * depth)):
            out.append(" " + inline(line.strip()))
            continue
        close_lists()
        para.append(line.strip())
    close_para()
    close_lists()
    return "\n".join(out), title


TEMPLATE = """<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="referrer" content="no-referrer">
<title>{title} · waypoint</title>
<link rel="stylesheet" href="{base}style.css">
<link rel="icon" href="{base}mark.svg" type="image/svg+xml">
</head>
<body>
<header>
<a class="brand" href="{base}index.html"><img src="{base}mark.svg" alt="" width="28" height="28"><span>waypoint</span></a>
<nav>{nav}</nav>
</header>
<main>
{body}
</main>
<footer>
<p>Waypoint is free and open source (AGPL-3.0). No ads, no tracking, no cookies on this site.</p>
</footer>
</body>
</html>
"""


def main() -> None:
    OUT.mkdir(exist_ok=True)
    for name, src, label in PAGES:
        body, title = to_html(src.read_text(encoding="utf-8"))
        base = "/" if name == "404.html" else ""
        nav = " ".join(
            f'<a href="{base}{n}"{" aria-current=\"page\"" if n == name else ""}>{html.escape(l)}</a>'
            for n, _, l in PAGES
            if l
        )
        (OUT / name).write_text(
            TEMPLATE.format(title=html.escape(title), nav=nav, body=body, base=base),
            encoding="utf-8",
            newline="\n",
        )
    (OUT / "style.css").write_text((ROOT / "style.css").read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    # One colour, Moss, which reads on both the light and the dark page.
    mark = (REPO / "docs" / "brand" / "waypoint-mark.svg").read_text(encoding="utf-8").replace("currentColor", "#327659")
    (OUT / "mark.svg").write_text(mark, encoding="utf-8", newline="\n")
    # Files the host reads as they are: security headers and the robots file.
    for name in ("_headers", "robots.txt"):
        (OUT / name).write_text((ROOT / "static" / name).read_text(encoding="utf-8"), encoding="utf-8", newline="\n")
    print(f"built {len(PAGES)} pages into {OUT}")


if __name__ == "__main__":
    main()
