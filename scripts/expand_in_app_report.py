#!/usr/bin/env python3
"""Rewrite an owner's in-app bug report into a full issue, then hand it to Mahler (D373, #967).

Run by .github/workflows/expand-in-app-report.yml when an issue opens with `in-app:owner`, a
label only the sync Worker can set and only for the owner's own sync group. The in-app form is
filled in on a phone, so reports are often one line ("SSIA"); Mahler's sort and build agents need
the problem, a likely repro, and what "done" looks like. The original report is kept verbatim
below the rewrite, so nothing the reporter wrote or the app attached is lost.

Usage: expand_in_app_report.py <issue-number>   (needs GH_TOKEN, ANTHROPIC_API_KEY, GITHUB_REPOSITORY)
"""
import json
import os
import subprocess
import sys

MARKER = "<!-- in-app-report:expanded -->"
MODEL = "claude-opus-5-5"
MAX_FILE_LIST_LINES = 1500

SYSTEM = """You turn terse in-app bug reports for Couch Tour into complete GitHub issues that \
a coding agent can pick up without asking questions.

Couch Tour is an unofficial client for phish.in plus archive.org/Relisten catalogs. Android: \
Kotlin, Jetpack Compose, Media3, Room (app/). macOS: Swift, SwiftUI, AVFoundation, GRDB \
(macos/). Sync: Cloudflare Worker + D1 (sync/). Track ids from archive.org look like \
`archive:<identifier>/<file>`; phish.in tracks use numeric ids.

The report comes from the app's owner on their own device. It has a title, a description \
(often one line), environment fields, a diagnostics summary and the tail of the app's log. \
Read the log closely: it usually shows what the reporter was doing and what did or did not \
happen.

Write the issue body in GitHub Markdown with exactly these sections:
## Problem — one short paragraph in plain words: what the reporter tried, what happened.
## Evidence from the report — the specific log lines or diagnostics that bear on it, quoted \
briefly, with what each shows. Say plainly when the log does not show the failing action.
## Likely repro — numbered steps, inferred from the report and log. Mark guesses as guesses.
## Expected vs actual
## Where to look — files or areas from the provided file list that probably matter, each \
with one line of why. Only name paths that appear in the list.
## Done when — a checklist of observable outcomes, including a regression test or smoke \
check that would have caught it.
## Open questions — only what the report genuinely leaves ambiguous; omit the section if none.

Do not invent facts the report and log do not support. Keep it tight. Also return a title: \
keep the reporter's title unless it is unclear, in which case write a specific one under 80 \
characters."""

SCHEMA = {
    "type": "object",
    "properties": {"title": {"type": "string"}, "body": {"type": "string"}},
    "required": ["title", "body"],
    "additionalProperties": False,
}


def should_expand(labels, body):
    """Only owner-labelled reports, and only once (re-runs and label re-adds are no-ops)."""
    return "in-app:owner" in labels and MARKER not in (body or "")


def build_user_message(title, body, file_list):
    return (
        f"<report_title>{title}</report_title>\n\n<report_body>\n{body}\n</report_body>\n\n"
        f"<repo_files>\n{file_list}\n</repo_files>"
    )


def compose_body(expanded, original):
    return (
        f"{expanded.strip()}\n\n---\n\n## Original in-app report\n\n{original.strip()}\n\n"
        f"_Expanded from the in-app report by the expand-in-app-report workflow._\n{MARKER}\n"
    )


def repo_file_list():
    out = subprocess.run(
        ["git", "ls-files", "app/src", "macos/CouchTour", "macos/Packages", "sync/src"],
        check=True, capture_output=True, text=True,
    ).stdout.splitlines()
    return "\n".join(out[:MAX_FILE_LIST_LINES])


def gh(*args):
    return subprocess.run(["gh", *args], check=True, capture_output=True, text=True).stdout


def expand(title, body, file_list):
    import anthropic  # imported here so the unit tests run without the SDK installed

    client = anthropic.Anthropic()
    response = client.beta.messages.create(
        model=MODEL,
        max_tokens=16000,
        betas=["server-side-fallback-2026-07-01"],
        fallbacks="default",
        output_config={"effort": "medium", "format": {"type": "json_schema", "schema": SCHEMA}},
        system=SYSTEM,
        messages=[{"role": "user", "content": build_user_message(title, body, file_list)}],
    )
    if response.stop_reason != "end_turn":
        raise RuntimeError(f"model stopped with {response.stop_reason}")
    text = next(b.text for b in response.content if b.type == "text")
    data = json.loads(text)
    if not data["body"].strip():
        raise RuntimeError("model returned an empty body")
    return data["title"].strip() or title, data["body"]


def main(number):
    repo = os.environ["GITHUB_REPOSITORY"]
    issue = json.loads(gh("issue", "view", number, "-R", repo, "--json", "title,body,labels"))
    labels = [l["name"] for l in issue["labels"]]
    if not should_expand(labels, issue["body"]):
        print("nothing to do")
        return
    title, expanded = expand(issue["title"], issue["body"], repo_file_list())
    gh("issue", "edit", number, "-R", repo, "--title", title,
       "--body", compose_body(expanded, issue["body"]), "--add-label", "mahler")
    print(f"expanded #{number} and labelled it mahler")


if __name__ == "__main__":
    main(sys.argv[1])
