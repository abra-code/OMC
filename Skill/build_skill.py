#!/usr/bin/env python3
"""
Command Workshop Skill Builder
=================
Reads Skill/master/skill.meta.json and Skill/master/content/*.md, then assembles
flavor-specific SKILL.md files and packages them with OMC reference documentation.

Usage:
    python3 Skill/build_skill.py                    # build all flavors + master SKILL.md
    python3 Skill/build_skill.py --flavor claude     # build one flavor only
    python3 Skill/build_skill.py --master-only       # regenerate Skill/SKILL.md only

Output:
    Skill/SKILL.md                   — claude flavor (primary dev reference)
    Skill/dist/claude/SKILL.md       — packaged claude flavor with docs
    Skill/dist/capable/SKILL.md      — capable-model flavor (Gemini, Grok, GPT-4o, ...)
    Skill/dist/lite/SKILL.md         — lite/local model flavor
    Distribution/AppletBuilder.app/Contents/Resources/Skill/<flavor>/SKILL.md
                                     - each flavor AppletBuilder installs (re-sign AppletBuilder after)
"""

import argparse
import json
import re
import shutil
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).parent.parent
MASTER_DIR = REPO_ROOT / "Skill" / "master"
CONTENT_DIR = MASTER_DIR / "content"
META_FILE = MASTER_DIR / "skill.meta.json"
SKILL_MAIN = REPO_ROOT / "Skill" / "SKILL.md"
# AppletBuilder carries each flavor's SKILL.md (Contents/Resources/Skill/<flavor>/SKILL.md) and installs
# the skill from it, with its own Documentation and command_verifier as docs/ and scripts/
BUNDLE_SKILL = REPO_ROOT / "Distribution" / "AppletBuilder.app" / "Contents" / "Resources" / "Skill"
# The skill's version is Command Workshop's: OMC_BUNDLE_VERSION in this file, the version every bundle carries
VERSION_FILE = REPO_ROOT / "Common" / "OmcVersion.xcconfig"
VERSION_PATTERN = re.compile(r"^\s*OMC_BUNDLE_VERSION\s*=\s*([0-9][0-9A-Za-z.\-]*)\s*$", re.MULTILINE)


def product_version() -> str:
    """Command Workshop's version, from OMC_BUNDLE_VERSION in Common/OmcVersion.xcconfig."""
    try:
        text = VERSION_FILE.read_text(encoding="utf-8")
    except OSError as error:
        print(f"error: cannot read {VERSION_FILE}: {error}", file=sys.stderr)
        sys.exit(1)
    match = VERSION_PATTERN.search(text)
    if match is None:
        print(f"error: no OMC_BUNDLE_VERSION line in {VERSION_FILE}", file=sys.stderr)
        sys.exit(1)
    return match.group(1)


# ── YAML front-matter parsing (no external deps) ──────────────────────────────

def parse_frontmatter(text: str) -> tuple[dict, str]:
    """Split YAML front-matter from markdown body. Returns (meta, body)."""
    if not text.startswith("---"):
        return {}, text
    end = text.find("\n---", 3)
    if end == -1:
        return {}, text
    fm_block = text[3:end].strip()
    body = text[end + 4:].lstrip("\n")
    meta = {}
    for line in fm_block.splitlines():
        if ":" in line:
            k, _, v = line.partition(":")
            v = v.strip()
            if v.startswith("[") and v.endswith("]"):
                items = [i.strip() for i in v[1:-1].split(",")]
                meta[k.strip()] = items
            else:
                meta[k.strip()] = v
    return meta, body


# ── Content loading ───────────────────────────────────────────────────────────

def load_content_pieces(meta: dict) -> dict[str, tuple[dict, str]]:
    """Return {content_id: (frontmatter, body)} for all declared content."""
    pieces = {}
    for entry in meta["content"]:
        filename = Path(entry["file"]).name
        path = CONTENT_DIR / filename
        if not path.exists():
            print(f"[WARN] content file not found: {path}", file=sys.stderr)
            continue
        text = path.read_text(encoding="utf-8")
        fm, body = parse_frontmatter(text)
        pieces[entry["id"]] = (fm, body)
    return pieces


# ── Flavor-specific transformations ──────────────────────────────────────────

def apply_transforms(body: str, content_id: str, flavor: str, flavor_cfg: dict) -> str:
    """Apply per-flavor transformations to a content piece body."""
    # Validation section: adapt the script-execution instruction for non-script flavors.
    if content_id == "validation" and not flavor_cfg.get("script_execution", True):
        body = body.replace(
            "```bash\npython3 Skill/scripts/validate_command_plist.py <App.app | Command.json | Command.plist>\n```",
            "```bash\n# If you have Python available:\npython3 validate_command_plist.py <App.app | Command.json | Command.plist>\n```\n\n"
            "If you cannot run scripts, manually verify: root VERSION is 2; no unknown keys; "
            "value types match (DEFAULT_LOCATION / DEFAULT_FILE_NAME are arrays); EXECUTION_MODE "
            "is a current value; and every referenced script file and COMMAND_ID exists in the bundle."
        )

    # Lite: strip Markdown tables
    if flavor_cfg.get("format") == "markdown":
        body = _strip_tables(body)
    return body


def _strip_tables(text: str) -> str:
    """Remove Markdown tables, preserving the heading above each table."""
    lines = text.splitlines()
    result = []
    i = 0
    while i < len(lines):
        line = lines[i]
        # Detect table header row (contains | and next line is separator)
        if "|" in line and i + 1 < len(lines) and re.match(r"^\|[-| :]+\|", lines[i + 1]):
            # Skip the entire table block
            while i < len(lines) and "|" in lines[i]:
                i += 1
            result.append("*(see docs/ for full reference)*")
        else:
            result.append(line)
            i += 1
    return "\n".join(result)


# ── Assembly ──────────────────────────────────────────────────────────────────

def _build_description(meta: dict, flavor: str, flavor_cfg: dict) -> str:
    """Build the description field, appending trigger keywords for lite flavor."""
    base = meta["description"]
    triggers = flavor_cfg.get("triggers", [])
    if triggers:
        kw = ", ".join(triggers)
        return f"{base}\nKeywords: {kw}"
    return base


HEADER_TEMPLATE = """\
---
name: {name}
description: >
  {description}
version: "{version}"
---

# Command Workshop Skill
"""

FOOTER = "*Generated by Skill/build_skill.py — edit Skill/master/content/*.md, not this file.*"


def assemble(meta: dict, pieces: dict, flavor: str) -> str:
    """Assemble a SKILL.md string for the given flavor."""
    flavor_cfg = meta["flavors"][flavor]
    max_levels = flavor_cfg["disclosure_levels"]
    description = _build_description(meta, flavor, flavor_cfg)

    parts = [HEADER_TEMPLATE.format(
        name=meta["name"],
        description=description,
        version=meta["version"],
    )]

    for entry in meta["content"]:
        cid = entry["id"]
        if flavor not in entry["flavors"]:
            continue
        if entry["level"] not in max_levels:
            continue
        if cid not in pieces:
            continue
        _fm, body = pieces[cid]
        body = apply_transforms(body, cid, flavor, flavor_cfg)
        parts.append(body.strip())
        parts.append("")

    parts.append(FOOTER)
    return "\n\n".join(parts) + "\n"


# ── Distribution packaging ────────────────────────────────────────────────────

def _copy_docs(meta: dict, docs_out: Path) -> None:
    """Copy Documentation/ reference material into docs/ inside the dist flavor."""
    docs_src_rel = meta["build"].get("docs_source")
    if not docs_src_rel:
        return
    docs_src = REPO_ROOT / docs_src_rel
    if not docs_src.exists():
        print(f"[WARN] docs_source not found: {docs_src}", file=sys.stderr)
        return

    if docs_out.exists():
        shutil.rmtree(docs_out)
    docs_out.mkdir()

    # OMC docs are a flat directory of .md files
    for src in docs_src.iterdir():
        if src.is_file() and src.suffix == ".md":
            shutil.copy2(src, docs_out / src.name)


def _copy_verifier(meta: dict, scripts_out: Path) -> None:
    """Copy the command file verifier into scripts/ inside the dist flavor.

    Source is meta.build.verifier_source (the AppletBuilder bundle copy, which is the
    single source of truth). Skips dev-only / generated artifacts.
    """
    src_rel = meta["build"].get("verifier_source")
    if not src_rel:
        return
    src = REPO_ROOT / src_rel
    if not src.exists():
        print(f"[WARN] verifier_source not found: {src}", file=sys.stderr)
        return

    if scripts_out.exists():
        shutil.rmtree(scripts_out)
    scripts_out.mkdir(parents=True)

    skip = {"tests", "__pycache__", ".DS_Store"}
    for item in src.iterdir():
        if item.name in skip:
            continue
        dst = scripts_out / item.name
        if item.is_dir():
            shutil.copytree(item, dst, ignore=shutil.ignore_patterns("__pycache__", "*.pyc", ".DS_Store"))
        else:
            shutil.copy2(item, dst)


def package_flavor(meta: dict, skill_md: str, flavor: str) -> None:
    """Write SKILL.md + verifier + docs into Skill/dist/<flavor>/."""
    out_dir = REPO_ROOT / "Skill" / "dist" / flavor
    docs_out = out_dir / "docs"
    scripts_out = out_dir / "scripts"
    out_dir.mkdir(parents=True, exist_ok=True)

    (out_dir / "SKILL.md").write_text(skill_md, encoding="utf-8")
    _copy_verifier(meta, scripts_out)
    _copy_docs(meta, docs_out)
    print(f"  [{flavor}] → {out_dir}")
    if BUNDLE_SKILL.parent.is_dir():
        bundle_out = BUNDLE_SKILL / flavor
        bundle_out.mkdir(parents=True, exist_ok=True)
        (bundle_out / "SKILL.md").write_text(skill_md, encoding="utf-8")
        print(f"  [{flavor}] -> {bundle_out / 'SKILL.md'}")


# ── CLI ───────────────────────────────────────────────────────────────────────

def main() -> None:
    parser = argparse.ArgumentParser(description="Command Workshop Skill Builder")
    parser.add_argument("--flavor", choices=list(json.loads(META_FILE.read_text())["flavors"].keys())
                        if META_FILE.exists() else ["claude", "capable", "lite"],
                        help="Build a single flavor only")
    parser.add_argument("--master-only", action="store_true",
                        help="Regenerate Skill/SKILL.md (claude flavor) only; skip dist packaging")
    args = parser.parse_args()

    if not META_FILE.exists():
        print(f"error: {META_FILE} not found", file=sys.stderr)
        sys.exit(1)

    meta = json.loads(META_FILE.read_text(encoding="utf-8"))
    meta["version"] = product_version()
    pieces = load_content_pieces(meta)

    missing = [e["id"] for e in meta["content"] if e["id"] not in pieces]
    if missing:
        print(f"[WARN] missing content pieces: {missing}", file=sys.stderr)

    if args.master_only:
        skill_md = assemble(meta, pieces, "claude")
        SKILL_MAIN.write_text(skill_md, encoding="utf-8")
        print(f"  [master] → {SKILL_MAIN}")
        print("Done.")
        return

    flavors_to_build = [args.flavor] if args.flavor else list(meta["flavors"].keys())

    print("Building Command Workshop skill flavors...")
    for flavor in flavors_to_build:
        skill_md = assemble(meta, pieces, flavor)
        if flavor == "claude":
            SKILL_MAIN.write_text(skill_md, encoding="utf-8")
            print(f"  [master] → {SKILL_MAIN}")
        package_flavor(meta, skill_md, flavor)

    print("Done.")


if __name__ == "__main__":
    main()
