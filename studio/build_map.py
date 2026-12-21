#!/usr/bin/env python3
"""Turn `keel inspect --json` output into one self-contained, interactive HTML page.

    keel inspect <project> --json > project.json
    python3 studio/build_map.py project.json project-map.html

The page has no network access and uses no libraries, so the file can be
mailed, attached to a ticket or opened offline. It embeds the project's type
names and file paths, so share it only where you would share the source.
"""
import html
import json
import os
import sys


def build(inspect_json: str, out_html: str, template_path: str) -> tuple[int, int]:
    with open(inspect_json) as f:
        d = json.load(f)
    graph = d["typeGraph"]

    nodes, index = [], {}
    for n in graph["nodes"]:
        if n["name"] in index:
            continue
        index[n["name"]] = len(nodes)
        nodes.append({
            "id": n["name"],
            "kind": n.get("kind", ""),
            "role": n.get("role", ""),
            "module": (n.get("owner") or {}).get("module", "(none)"),
            "path": n.get("path", ""),
            "line": n.get("line", 0),
        })

    edges = []
    for r in graph["references"]:
        if r["from"] in index and r["to"] in index and r["from"] != r["to"]:
            edges.append({
                "s": index[r["from"]],
                "t": index[r["to"]],
                "kind": r.get("kind", ""),
                "file": r.get("file", ""),
                "line": r.get("line", 0),
            })

    root = (d.get("architecture") or {}).get("compositionRoot")
    data = {
        "name": d.get("name", "project"),
        "platform": d.get("platform", ""),
        "root": root if root in index else None,
        "nodes": nodes,
        "edges": edges,
    }
    # "</" inside the JSON would end the <script> element early.
    payload = json.dumps(data, separators=(",", ":")).replace("</", "<\\/")
    with open(template_path) as f:
        page = f.read().replace("__DATA__", payload).replace("__TITLE__", html.escape(data["name"]))
    with open(out_html, "w") as f:
        f.write(page)
    return len(nodes), len(edges)


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    template = os.path.join(os.path.dirname(os.path.abspath(__file__)), "template.html")
    n, e = build(sys.argv[1], sys.argv[2], template)
    print(f"{n} types, {e} links -> {sys.argv[2]}")
