#!/usr/bin/env python3
"""Bookkeeping helper for the scheduled job-search task.

Commands:
  python tools/runs.py register --today YYYY-MM-DD
      Print the tracking register built from earlier run files (JSON).
      The file for --today is ignored, because the current run replaces it.

  python tools/runs.py validate runs/YYYY/run-YYYY-MM-DD.json
      Check a run file against schema/vacancy-run.v1.json plus the file-level
      rules the schema cannot express. Exit code 0 = no errors (warnings may
      still be printed), 1 = errors, 2 = setup problem.

Requires: jsonschema >= 4.18  (pip install "jsonschema>=4.18")
"""
import argparse
import json
import re
import sys
from datetime import date, datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
RUNS_DIR = ROOT / "runs"
SCHEMA_PATH = ROOT / "schema" / "vacancy-run.v1.json"
FILE_NAME_RE = re.compile(r"^run-(\d{4}-\d{2}-\d{2})\.json$")
MONTHS = ["january", "february", "march", "april", "may", "june", "july",
          "august", "september", "october", "november", "december"]


def load_json(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def run_files(exclude_date=None):
    """Earlier run files in chronological order, skipping exclude_date and unreadable files."""
    files = []
    for path in sorted(RUNS_DIR.glob("*/run-*.json")):
        m = FILE_NAME_RE.match(path.name)
        if not m or m.group(1) == exclude_date:
            continue
        try:
            data = load_json(path)
        except (OSError, json.JSONDecodeError) as e:
            print(f"warning: skipping unreadable {path}: {e}", file=sys.stderr)
            continue
        files.append((path, data))
    files.sort(key=lambda pd: pd[1].get("run", {}).get("run_id", ""))
    return files


def build_register(exclude_date=None):
    entries = {}
    previous_run_id = None
    for path, data in run_files(exclude_date):
        run = data.get("run", {})
        previous_run_id = run.get("run_id", previous_run_id)
        for kind in ("new_vacancies", "near_misses"):
            for v in data.get(kind, []):
                url = v.get("canonical_url")
                if not url or url in entries:
                    continue
                entries[url] = {
                    "canonical_url": url,
                    "title": v.get("title"),
                    "organization": (v.get("organization") or {}).get("name"),
                    "reported_as": "new" if kind == "new_vacancies" else "near_miss",
                    "first_run_id": run.get("run_id"),
                    "status": "open",
                    "deadline": (v.get("deadline") or {}).get("value"),
                    "last_checked": (v.get("verification") or {}).get("verified_at"),
                    "consecutive_check_failures": 0,
                }
                for alt in v.get("discovered_via", []):
                    entries.setdefault(alt, {"alias_of": url})
        for u in data.get("tracked_updates", []):
            e = entries.get(u.get("canonical_url"))
            if not e or "alias_of" in e:
                continue
            e["status"] = u.get("status", e["status"])
            e["last_checked"] = u.get("checked_at", e["last_checked"])
            new_deadline = (u.get("deadline") or {}).get("value")
            if new_deadline:
                e["deadline"] = new_deadline
            if u.get("reason") == "check_failed":
                e["consecutive_check_failures"] += 1
            else:
                e["consecutive_check_failures"] = 0

    vacancies = [e for e in entries.values() if "alias_of" not in e]
    return {
        "previous_run_id": previous_run_id,
        "known_urls": sorted(entries.keys()),
        "to_recheck": [e for e in vacancies if e["status"] in ("open", "unverified")],
        "closed_or_removed": [
            {"canonical_url": e["canonical_url"], "status": e["status"]}
            for e in vacancies if e["status"] in ("closed", "removed")
        ],
    }


def date_in_text(iso, text):
    """True if text contains a recognisable form of the ISO date."""
    if not text:
        return False
    d = date.fromisoformat(iso)
    t = text.lower()
    month = MONTHS[d.month - 1]
    forms = [
        iso,
        f"{d.day:02d}/{d.month:02d}/{d.year}", f"{d.day}/{d.month}/{d.year}",
        f"{d.month:02d}/{d.day:02d}/{d.year}", f"{d.month}/{d.day}/{d.year}",
        f"{d.day:02d}.{d.month:02d}.{d.year}", f"{d.day}.{d.month}.{d.year}",
        f"{d.day:02d}-{d.month:02d}-{d.year}",
    ]
    if any(f in t for f in forms):
        return True
    # Written month, full or 3-letter, with the day number and year nearby: "15 January 2027", "Jan 15, 2027".
    has_month = month in t or re.search(r"\b" + month[:3] + r"\b", t)
    has_day = re.search(r"(?<!\d)0?" + str(d.day) + r"(st|nd|rd|th)?(?!\d)", t)
    return bool(has_month and has_day and str(d.year) in t)


def validate(path_str):
    try:
        from jsonschema import Draft202012Validator, FormatChecker
    except ImportError:
        print('setup error: install the validator with: pip install "jsonschema>=4.18"')
        return 2

    path = Path(path_str).resolve()
    errors, warnings = [], []

    try:
        data = load_json(path)
    except (OSError, json.JSONDecodeError) as e:
        print(f"ERROR cannot read {path}: {e}")
        return 1

    # 1. JSON Schema
    schema = load_json(SCHEMA_PATH)
    validator = Draft202012Validator(schema, format_checker=FormatChecker())
    for err in sorted(validator.iter_errors(data), key=lambda e: list(e.absolute_path)):
        loc = "/" + "/".join(str(p) for p in err.absolute_path)
        errors.append(f"schema {loc}: {err.message[:300]}")
    if errors:
        # Later checks assume a structurally valid file.
        return report(errors, warnings)

    run = data["run"]
    run_date = run["run_date"]

    # 2. File name and location match the run
    m = FILE_NAME_RE.match(path.name)
    if not m or m.group(1) != run_date:
        errors.append(f"file name {path.name} does not match run.run_date {run_date}")
    if path.parent.name != run_date[:4]:
        errors.append(f"file is in runs/{path.parent.name}/ but should be in runs/{run_date[:4]}/")
    if not run["run_id"].startswith(f"run-{run_date}T"):
        errors.append(f"run.run_id {run['run_id']} does not start with run-{run_date}T")

    # 3. Times in order
    started = datetime.fromisoformat(run["started_at"].replace("Z", "+00:00"))
    finished = datetime.fromisoformat(run["finished_at"].replace("Z", "+00:00"))
    if finished < started:
        errors.append("run.finished_at is earlier than run.started_at")

    # 4. No duplicate URLs within the file
    seen = {}
    for section in ("new_vacancies", "near_misses", "tracked_updates"):
        for i, item in enumerate(data[section]):
            url = item["canonical_url"]
            if url in seen:
                errors.append(f"{section}[{i}] duplicates {seen[url]}: {url}")
            else:
                seen[url] = f"{section}[{i}]"

    # 5. Agreement with the tracking register (earlier runs only)
    register = build_register(exclude_date=run_date)
    known = set(register["known_urls"])
    for section in ("new_vacancies", "near_misses"):
        for i, v in enumerate(data[section]):
            for url in [v["canonical_url"], *v["discovered_via"]]:
                if url in known:
                    errors.append(f"{section}[{i}] was already reported in an earlier run: {url}")
    if run["previous_run_id"] != register["previous_run_id"]:
        errors.append(f"run.previous_run_id is {run['previous_run_id']!r}, expected {register['previous_run_id']!r}")
    tracked = {u["canonical_url"] for u in data["tracked_updates"]}
    for e in register["to_recheck"]:
        if e["canonical_url"] not in tracked:
            errors.append(f"tracked_updates is missing a re-check of {e['canonical_url']}")
    vacancy_urls = {e["canonical_url"] for e in register["to_recheck"] + register["closed_or_removed"]}
    for u in data["tracked_updates"]:
        if u["canonical_url"] not in vacancy_urls:
            warnings.append(f"tracked_updates entry is not a tracked vacancy: {u['canonical_url']}")

    # 6. Ranking and dates
    scores = [v["assessment"]["fit_score"] for v in data["new_vacancies"]]
    if scores != sorted(scores, reverse=True):
        warnings.append("new_vacancies are not ranked from highest to lowest fit_score")
    for section in ("new_vacancies", "near_misses"):
        for i, v in enumerate(data[section]):
            deadline = v["deadline"]["value"]
            if deadline and deadline < run_date:
                errors.append(f"{section}[{i}] deadline {deadline} has already passed")
            for field in ("posted_date", "updated_date", "deadline"):
                d = v[field]
                if d["value"] and not date_in_text(d["value"], d["evidence"]):
                    warnings.append(f"{section}[{i}].{field}: evidence {d['evidence']!r} does not visibly contain {d['value']}")
            if v["publication_status"] == "newly_published" and register["previous_run_id"]:
                prev_date = register["previous_run_id"][4:14]
                if v["posted_date"]["value"] < prev_date:
                    warnings.append(f"{section}[{i}] is marked newly_published but was posted before the previous run ({prev_date})")
    for i, u in enumerate(data["tracked_updates"]):
        d = u["deadline"]
        if d["value"] and not date_in_text(d["value"], d["evidence"]):
            warnings.append(f"tracked_updates[{i}].deadline: evidence {d['evidence']!r} does not visibly contain {d['value']}")

    return report(errors, warnings)


def report(errors, warnings):
    for w in warnings:
        print(f"WARNING {w}")
    for e in errors:
        print(f"ERROR {e}")
    print(f"\n{len(errors)} error(s), {len(warnings)} warning(s)")
    return 1 if errors else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    reg = sub.add_parser("register", help="print the tracking register")
    reg.add_argument("--today", required=True, help="today's run date (YYYY-MM-DD); its file is ignored")
    val = sub.add_parser("validate", help="validate a run file")
    val.add_argument("file")
    args = parser.parse_args()

    if args.command == "register":
        date.fromisoformat(args.today)
        print(json.dumps(build_register(exclude_date=args.today), indent=2))
        return 0
    return validate(args.file)


if __name__ == "__main__":
    sys.exit(main())
