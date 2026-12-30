#!/usr/bin/env python3
"""Records real phish.in, Relisten and archive.org responses as contract fixtures (see DECISIONS.md and docs/decisions/DECISIONS-ARCHIVE.md).

Hits the endpoints the clients actually call (Api.kt, Relisten.kt, ExternalSources.kt), trims every JSON array to
its first 3 elements so fixtures stay small while values and shape stay real, and writes the
same bytes to both the Android and CouchTourKit fixture dirs (macos/scripts/check-fixtures.sh
requires them to match). Polite by design: ~16 sequential requests with a pause between.

    scripts/contracts/record.sh [--out-dir DIR] [--skip-failed]
"""
import argparse
import json
import sys
import time
import urllib.parse
import urllib.request
from pathlib import Path

USER_AGENT = "CouchTour-contract-recorder (+https://github.com/mkny13/couch-tour)"
PHISHIN = "https://phish.in/api/v2"
RELISTEN = "https://api.relisten.net/api"
PAUSE_SECONDS = 1.0
MAX_ARRAY = 3
FIXTURE_YEAR = "1997"
FIXTURE_DATE = "1997-11-22"
ARCHIVE_ITEM = "stnickspicks2024.flac16"  # multi-format: per-file `artist`, FLAC originals, MP3s

REPO = Path(__file__).resolve().parents[2]
DEFAULT_OUT_DIRS = [
    REPO / "app/src/test/resources/fixtures",
    REPO / "macos/Packages/CouchTourKit/Tests/CouchTourKitTests/Fixtures",
]

_last_request = 0.0


class FetchError(Exception):
    """An upstream request failed (timeout, network, HTTP error, non-JSON body)."""


def fetch(url):
    """GET [url] and parse it as JSON, pausing so requests stay sequential and spaced out."""
    global _last_request
    wait = _last_request + PAUSE_SECONDS - time.monotonic()
    if wait > 0:
        time.sleep(wait)
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept": "application/json"})
    print(f"GET {url}", file=sys.stderr)
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.load(resp)
    except (OSError, ValueError) as e:  # URLError/HTTPError/timeouts are OSError; bad JSON is ValueError
        raise FetchError(f"{url}: {e}") from e
    finally:
        _last_request = time.monotonic()


def trim(value):
    """Cut every array to its first MAX_ARRAY elements, recursively."""
    if isinstance(value, list):
        return [trim(v) for v in value[:MAX_ARRAY]]
    if isinstance(value, dict):
        return {k: trim(v) for k, v in value.items()}
    return value


def venues_with_other_names_first(body):
    """Most venues have an empty `other_names`; a plain trim would never record its element type (#1196)."""
    return {**body, "venues": sorted(body["venues"], key=lambda v: not v.get("other_names"))}


def archive_audio_first(body):
    """Leads `files` with a tagged FLAC and the MP3 derived from it, since an item's first files
    are images and a plain trim would record no audio at all (#1080, #1081, #1082).

    Also drops the server-routing keys: no client reads them and they come and go by host,
    which would show up as false drift.
    """
    files = body["files"]
    flacs = {f["name"] for f in files if f["name"].endswith(".flac") and f.get("artist")}
    mp3 = next((f for f in files if f["name"].endswith(".mp3") and f.get("original") in flacs), None)
    lead = [next(f for f in files if f["name"] == mp3["original"]), mp3] if mp3 else []
    out = {k: v for k, v in body.items() if k not in ("alternate_locations", "workable_servers")}
    out["files"] = lead + [f for f in files if f not in lead]
    return out


def q(params):
    return urllib.parse.urlencode(params)


def endpoints(skip_failed=False):
    """Yields (output name, response) in request order; Relisten uuids are resolved live.

    With [skip_failed], an endpoint whose request fails is logged and left out (along with any
    that depend on it) instead of aborting, so an upstream outage isn't mistaken for drift.
    """
    def get(name, url):
        try:
            return name, fetch(url)
        except FetchError as e:
            if not skip_failed:
                raise
            print(f"SKIPPED {name}: {e}", file=sys.stderr)
            return name, None

    steps = [
        ("contract_phishin_years.json", f"{PHISHIN}/years"),
        ("contract_phishin_shows_year.json", f"{PHISHIN}/shows?" + q(
            {"year": FIXTURE_YEAR, "audio_status": "complete_or_partial", "sort": "date:asc", "per_page": 1000})),
        ("contract_phishin_show.json", f"{PHISHIN}/shows/{FIXTURE_DATE}"),
        ("contract_phishin_search.json", f"{PHISHIN}/search/tweezer?" + q({"audio_status": "complete_or_partial"})),
        ("contract_phishin_playlists.json", f"{PHISHIN}/playlists?" + q({"sort": "likes_count:desc", "per_page": 100})),
        ("contract_phishin_tags.json", f"{PHISHIN}/tags"),
    ]
    for name, url in steps:
        name, body = get(name, url)
        if body is not None:
            yield name, body

    name, body = get("contract_phishin_venues.json", f"{PHISHIN}/venues?" + q({"per_page": 1000}))
    if body is not None:
        yield name, venues_with_other_names_first(body)

    name, venues = get("contract_relisten_venues.json", f"{RELISTEN}/v2/artists/phish/venues")
    if venues is not None:
        yield name, venues
        # The busiest venue: some with shows_at_venue > 0 still return no shows.
        venue = max(venues, key=lambda v: v.get("shows_at_venue") or 0)
        name, body = get("contract_relisten_venue.json", f"{RELISTEN}/v3/artists/phish/venues/{venue['uuid']}")
        if body is not None:
            yield name, body

    name, body = get("contract_archive_metadata.json", f"https://archive.org/metadata/{ARCHIVE_ITEM}")
    if body is not None:
        yield name, archive_audio_first(body)

    name, artists = get("contract_relisten_artists.json", f"{RELISTEN}/v3/artists")
    phish = None
    if artists is not None:
        yield name, artists
        phish = next(a for a in artists if a["slug"] == "phish")["uuid"]

    year = None
    if phish is not None:
        name, years = get("contract_relisten_years.json", f"{RELISTEN}/v3/artists/{phish}/years")
        if years is not None:
            yield name, years
            year = next(y for y in years if y["year"] == FIXTURE_YEAR)["uuid"]
    if year is not None:
        name, body = get("contract_relisten_year.json", f"{RELISTEN}/v3/artists/{phish}/years/{year}")
        if body is not None:
            yield name, body

    # These use the artist slug, so they don't depend on the uuid lookups above.
    for name, url in [
        ("contract_relisten_show.json", f"{RELISTEN}/v2/artists/phish/shows/{FIXTURE_DATE}"),
        ("contract_relisten_on_date.json", f"{RELISTEN}/v2/artists/phish/shows/on-date?" + q({"month": 11, "day": 22})),
        ("contract_relisten_search.json", f"{RELISTEN}/v3/search?" + q({"q": "tweezer"})),
    ]:
        name, body = get(name, url)
        if body is not None:
            yield name, body


def main():
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out-dir", type=Path, action="append",
                        help="write here instead of both repo fixture dirs (repeatable)")
    parser.add_argument("--skip-failed", action="store_true",
                        help="log and skip endpoints whose request fails instead of aborting")
    args = parser.parse_args()
    out_dirs = args.out_dir or DEFAULT_OUT_DIRS
    for d in out_dirs:
        d.mkdir(parents=True, exist_ok=True)

    # Fetch everything before writing anything, so a mid-run failure can't leave the two
    # fixture dirs half re-recorded.
    recorded = [(name, json.dumps(trim(body), indent=2, sort_keys=True, ensure_ascii=False) + "\n")
                for name, body in endpoints(args.skip_failed)]
    for name, text in recorded:
        for d in out_dirs:
            (d / name).write_text(text, encoding="utf-8")
    print(f"Recorded {len(recorded)} fixtures to {', '.join(str(d) for d in out_dirs)}", file=sys.stderr)


if __name__ == "__main__":
    main()
