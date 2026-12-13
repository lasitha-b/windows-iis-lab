#!/usr/bin/env python3
"""WinLab: compare the baseline and updated server inventories (stdlib only).

Reads reports/<vm>/inventory.json (written by scripts/collect-inventory.ps1 and
downloaded by the Vagrantfile trigger) and writes:
    reports/comparison.md    human-readable patch and configuration comparison
    reports/comparison.html  the same as HTML
    reports/comparison.json  machine-readable differences

    compare-inventory.py --reports reports --baseline vm01 --updated vm02
    compare-inventory.py --reports reports --verify      # PASS/WARN/FAIL of every VM, exit 1 on FAIL
"""
import argparse
import html
import json
import sys
from pathlib import Path

USE_COLOR = sys.stdout.isatty()


def c(code, text):
    return f"\033[{code}m{text}\033[0m" if USE_COLOR else text


def load(path):
    with open(path, encoding="utf-8-sig") as fh:
        return json.load(fh)


def as_list(value):
    if value is None:
        return []
    return value if isinstance(value, list) else [value]


def verify(reports):
    """Print the verification checks of every VM; return exit code."""
    files = sorted(reports.glob("*/verification.json"))
    if not files:
        print(c("33", "    [WARN]"), f"no verification.json under {reports}/ (run ./lab reports)")
        return 1
    worst = 0
    for f in files:
        v = load(f)
        s = v.get("summary", {})
        print(f"\n==> {v.get('vmName', f.parent.name)} ({v.get('role', '?')}), collected {v.get('collectedAt', '?')}")
        for chk in as_list(v.get("checks")):
            status = chk.get("status", "?")
            tag = {"PASS": c("32", "[PASS]"), "WARN": c("33", "[WARN]"), "FAIL": c("31", "[FAIL]")}.get(status, f"[{status}]")
            print(f"    {tag} {chk.get('name')}: {chk.get('detail')}")
        print(f"    -> {s.get('pass', 0)} pass, {s.get('warn', 0)} warn, {s.get('fail', 0)} fail")
        if s.get("fail", 0):
            worst = 1
    return worst


def diff_sets(a, b):
    return sorted(set(b) - set(a)), sorted(set(a) - set(b))


def compare(reports, baseline_name, updated_name):
    base = load(reports / baseline_name / "inventory.json")
    upd = load(reports / updated_name / "inventory.json")

    def os_row(key):
        return base["os"].get(key, ""), upd["os"].get(key, "")

    result = {
        "baseline": baseline_name,
        "updated": updated_name,
        "collected": {baseline_name: base.get("collectedAt"), updated_name: upd.get("collectedAt")},
        "os": {k: dict(zip(("baseline", "updated"), os_row(k)))
               for k in ("productName", "editionId", "installationType", "fullBuild", "installDate", "lastBoot")},
        "dotnet": {"baseline": base.get("dotnet"), "updated": upd.get("dotnet")},
        "iisVersion": {"baseline": base["iis"].get("version"), "updated": upd["iis"].get("version")},
    }

    hf_b = {h["id"]: h for h in as_list(base.get("hotfixes"))}
    hf_u = {h["id"]: h for h in as_list(upd.get("hotfixes"))}
    only_u, only_b = diff_sets(hf_b, hf_u)
    result["hotfixes"] = {
        "baselineCount": len(hf_b), "updatedCount": len(hf_u),
        "onlyInUpdated": [hf_u[i] for i in only_u], "onlyInBaseline": [hf_b[i] for i in only_b],
        "common": sorted(set(hf_b) & set(hf_u)),
    }

    hist = [h for h in as_list(upd.get("updateHistory"))
            if h.get("operation") == "Installation" and h.get("result") in ("Succeeded", "SucceededWithErrors")]
    result["installedByWindowsUpdate"] = hist

    miss_b = as_list((base.get("updates") or {}).get("applicable"))
    miss_u = as_list((upd.get("updates") or {}).get("applicable"))
    result["applicableMissing"] = {"baseline": miss_b, "updated": miss_u}

    fv_b = {f["path"]: f["version"] for f in as_list(base.get("fileVersions"))}
    fv_u = {f["path"]: f["version"] for f in as_list(upd.get("fileVersions"))}
    result["fileVersions"] = [
        {"path": p, "baseline": fv_b.get(p, ""), "updated": fv_u.get(p, ""), "changed": fv_b.get(p) != fv_u.get(p)}
        for p in sorted(set(fv_b) | set(fv_u))
    ]

    feat_b = {f["name"] for f in as_list(base.get("features"))}
    feat_u = {f["name"] for f in as_list(upd.get("features"))}
    added, removed = diff_sets(feat_b, feat_u)
    result["features"] = {"onlyInUpdated": added, "onlyInBaseline": removed, "commonCount": len(feat_b & feat_u)}

    def app_config(inv):
        iis = inv.get("iis", {})
        sites = {s["name"]: {"state": s.get("state"), "bindings": as_list(s.get("bindings")), "appPool": s.get("appPool")}
                 for s in as_list(iis.get("sites"))}
        pools = {p["name"]: {"runtime": p.get("runtime"), "pipeline": p.get("pipeline"), "identity": p.get("identity")}
                 for p in as_list(iis.get("appPools"))}
        auth = {a["location"]: {k: v for k, v in a.items() if k != "location"} for a in as_list(iis.get("authentication"))}
        return {"sites": sites, "appPools": pools, "authentication": auth}

    cfg_b, cfg_u = app_config(base), app_config(upd)
    result["appConfigIdentical"] = cfg_b == cfg_u
    result["appConfig"] = {"baseline": cfg_b, "updated": cfg_u}

    result["verification"] = {
        baseline_name: (base.get("verification") or {}).get("summary"),
        updated_name: (upd.get("verification") or {}).get("summary"),
    }
    return result


def to_markdown(r):
    b, u = r["baseline"], r["updated"]
    out = [f"# WinLab patch comparison: {b} (baseline) vs {u} (updated)", ""]
    out.append(f"Collected: {b} {r['collected'][b]} / {u} {r['collected'][u]}")
    out += ["", "## Operating system", "", f"| | {b} | {u} |", "|---|---|---|"]
    for k, v in r["os"].items():
        out.append(f"| {k} | {v['baseline']} | {v['updated']} |")
    db, du = r["dotnet"]["baseline"] or {}, r["dotnet"]["updated"] or {}
    out.append(f"| .NET Framework | {db.get('Version')} ({db.get('Release')}) | {du.get('Version')} ({du.get('Release')}) |")
    out.append(f"| IIS | {r['iisVersion']['baseline']} | {r['iisVersion']['updated']} |")

    h = r["hotfixes"]
    out += ["", "## Hotfixes", "", f"{b}: {h['baselineCount']} &middot; {u}: {h['updatedCount']} &middot; common: {', '.join(h['common']) or 'none'}", ""]
    out += [f"### Only on {u} ({len(h['onlyInUpdated'])})", "", "| KB | Description | Installed |", "|---|---|---|"]
    out += [f"| {x['id']} | {x.get('description', '')} | {x.get('installedOn', '')} |" for x in h["onlyInUpdated"]] or ["| - | | |"]
    if h["onlyInBaseline"]:
        out += ["", f"### Only on {b}", ""] + [f"- {x['id']} {x.get('description', '')}" for x in h["onlyInBaseline"]]

    out += ["", f"## Installed by Windows Update on {u} ({len(r['installedByWindowsUpdate'])})", "", "| Date | KB | Title |", "|---|---|---|"]
    out += [f"| {x.get('date', '')} | {x.get('kb', '')} | {x.get('title', '')} |" for x in r["installedByWindowsUpdate"]] or ["| - | | |"]

    out += ["", "## Applicable updates not installed", ""]
    for name, role in ((b, "baseline"), (u, "updated")):
        items = r["applicableMissing"][role]
        out += [f"### {name}: {len(items)}", ""]
        out += [f"- {x.get('kb', '')} [{x.get('severity') or '-'}] {x.get('title', '')}" for x in items] or ["- none"]
        out.append("")

    out += ["## Key binary versions", "", f"| File | {b} | {u} | |", "|---|---|---|---|"]
    for f in r["fileVersions"]:
        out.append(f"| {f['path']} | {f['baseline']} | {f['updated']} | {'changed' if f['changed'] else ''} |")

    fe = r["features"]
    out += ["", "## Roles and features", "",
            f"Common: {fe['commonCount']}. Only on {u}: {', '.join(fe['onlyInUpdated']) or 'none'}. "
            f"Only on {b}: {', '.join(fe['onlyInBaseline']) or 'none'}.", ""]
    out += ["## Application configuration", "",
            "IIS sites, application pools and authentication settings are "
            + ("**identical**." if r["appConfigIdentical"] else "**different** (see comparison.json)."), ""]
    out += ["## Verification", ""]
    for name, s in r["verification"].items():
        s = s or {}
        out.append(f"- {name}: {s.get('pass', 0)} pass, {s.get('warn', 0)} warn, {s.get('fail', 0)} fail")
    return "\n".join(out) + "\n"


def to_html(markdown_text, title):
    """Minimal markdown (headings, tables, lists, paragraphs) to HTML."""
    lines, body, in_table, in_list = markdown_text.splitlines(), [], False, False

    def close():
        nonlocal in_table, in_list
        if in_table:
            body.append("</table>")
            in_table = False
        if in_list:
            body.append("</ul>")
            in_list = False

    def inline(t):
        t = html.escape(t).replace("&amp;middot;", "&middot;")
        while "**" in t:
            t = t.replace("**", "<b>", 1).replace("**", "</b>", 1)
        return t

    for line in lines:
        if line.startswith("|"):
            cells = [x.strip() for x in line.strip("|").split("|")]
            if all(set(x) <= {"-"} for x in cells):
                continue
            if not in_table:
                close()
                body.append("<table>")
                in_table = True
                body.append("<tr>" + "".join(f"<th>{inline(x)}</th>" for x in cells) + "</tr>")
            else:
                cls = ' class="chg"' if "changed" in cells else ""
                body.append(f"<tr{cls}>" + "".join(f"<td>{inline(x)}</td>" for x in cells) + "</tr>")
            continue
        if line.startswith("- "):
            if not in_list:
                close()
                body.append("<ul>")
                in_list = True
            body.append(f"<li>{inline(line[2:])}</li>")
            continue
        close()
        if line.startswith("#"):
            level = len(line) - len(line.lstrip("#"))
            body.append(f"<h{level}>{inline(line[level:].strip())}</h{level}>")
        elif line.strip():
            body.append(f"<p>{inline(line)}</p>")
    close()
    style = ("body{font-family:Segoe UI,Arial,sans-serif;margin:2em;max-width:1200px;color:#1f2328}"
             "table{border-collapse:collapse;width:100%;font-size:13px;margin:.5em 0}"
             "th,td{border:1px solid #d0d7de;padding:4px 8px;text-align:left}th{background:#f6f8fa}"
             "tr.chg td{background:#fff8c5}h2{border-bottom:1px solid #d0d7de;padding-bottom:.2em}")
    return (f"<!DOCTYPE html><html><head><meta charset='utf-8'><title>{html.escape(title)}</title>"
            f"<style>{style}</style></head><body>\n" + "\n".join(body) + "\n</body></html>\n")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--reports", default=str(Path(__file__).resolve().parent.parent / "reports"))
    ap.add_argument("--baseline", default="vm01")
    ap.add_argument("--updated", default="vm02")
    ap.add_argument("--verify", action="store_true", help="print verification results and exit 1 on any FAIL")
    args = ap.parse_args()
    reports = Path(args.reports)

    if args.verify:
        return verify(reports)

    for name in (args.baseline, args.updated):
        if not (reports / name / "inventory.json").is_file():
            print(c("31", "    [FAIL]"), f"missing {reports / name / 'inventory.json'} (run ./lab reports)")
            return 1

    r = compare(reports, args.baseline, args.updated)
    md = to_markdown(r)
    (reports / "comparison.md").write_text(md, encoding="utf-8")
    (reports / "comparison.html").write_text(to_html(md, "WinLab patch comparison"), encoding="utf-8")
    (reports / "comparison.json").write_text(json.dumps(r, indent=2), encoding="utf-8")

    h, os_ = r["hotfixes"], r["os"]
    changed = sum(1 for f in r["fileVersions"] if f["changed"])
    print(f"\n==> WinLab comparison: {args.baseline} (baseline) vs {args.updated} (updated)")
    print(f"    [INFO] OS build        {os_['fullBuild']['baseline']}  ->  {os_['fullBuild']['updated']}")
    print(f"    [INFO] hotfixes        {h['baselineCount']}  ->  {h['updatedCount']}  (+{len(h['onlyInUpdated'])}: "
          f"{', '.join(x['id'] for x in h['onlyInUpdated']) or 'none'})")
    print(f"    [INFO] missing patches {len(r['applicableMissing']['baseline'])}  ->  {len(r['applicableMissing']['updated'])}")
    print(f"    [INFO] binaries        {changed} of {len(r['fileVersions'])} key files have new versions")
    tag = c("32", "[ OK ]") if r["appConfigIdentical"] else c("33", "[WARN]")
    print(f"    {tag} application configuration {'identical' if r['appConfigIdentical'] else 'differs'}")
    print(f"    {c('32', '[ OK ]')} written: {reports}/comparison.md, comparison.html, comparison.json")
    return 0


if __name__ == "__main__":
    sys.exit(main())
