#!/usr/bin/env python3
"""Fills docs/terms.html, privacy.html and support.html from TERMS.md, PRIVACY.md and SUPPORT.md,
and whats-new.html from "What's new" in README.md.

Run it after editing one of those files. Needs pandoc. Only the text inside <main> changes.
"""
import pathlib, re, subprocess

root = pathlib.Path(__file__).resolve().parent.parent
for name in ("terms", "privacy", "support", "whats-new"):
    if name == "whats-new":
        text = (root / "README.md").read_text().split("\n## What's new\n")[1].split("\n## ")[0]
        text = "# What's new\n" + text.replace("\n### ", "\n## ")
    else:
        text = (root / f"{name.upper()}.md").read_text()
    text = re.sub(r"\A(<!--.*?-->\s*)+", "", text)  # the draft note is already at the top of each page
    text = text.split("\n## Appendix")[0]  # notes for us, not for visitors
    text = re.sub(r"\]\(https://the-tiles\.vercel\.app/", "](", text)
    body = subprocess.run(["pandoc", "-f", "gfm", "-t", "html", "--no-highlight", "--wrap=none"],
                          input=text, capture_output=True, text=True, check=True).stdout
    body = re.sub(r"<h1 id=[^>]*>", "<h1>", body)
    page = root / "docs" / f"{name}.html"
    page.write_text(re.sub(r"(<main[^>]*>\n).*?(\s*</main>)", lambda m: m[1] + "  " + body.rstrip() + m[2],
                           page.read_text(), flags=re.S))
