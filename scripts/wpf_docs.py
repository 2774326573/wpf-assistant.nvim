#!/usr/bin/env python3
"""Offline .NET / WPF XML API documentation indexer & reader for wpf-assistant.nvim.

Uses Python standard library only (sqlite3, xml.etree.ElementTree, json, pathlib).
Indexes Microsoft.WindowsDesktop.App.Ref, Microsoft.NETCore.App.Ref, and optional
project NuGet XML documentation files (resolved via project.assets.json) into a
local SQLite database for instant offline lookup inside Neovim.
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import sqlite3
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

KIND_NAMES = {
    "T": "Type",
    "P": "Property",
    "M": "Method",
    "E": "Event",
    "F": "Field",
    "N": "Namespace",
}

PRIORITY_ASSEMBLIES = {
    "PresentationFramework": 0,
    "PresentationCore": 1,
    "WindowsBase": 2,
    "System.Xaml": 3,
    "iNKORE.UI.WPF.Modern": 4,
    "iNKORE.UI.WPF": 5,
    "CommunityToolkit.Mvvm": 6,
    "System.Runtime": 10,
}

DESKTOP_SKIP_PREFIXES = (
    "System.Windows.Forms",
    "Microsoft.VisualBasic",
    "PresentationFramework.Aero",
    "PresentationFramework.Classic",
    "PresentationFramework.Luna",
    "PresentationFramework.Royale",
    "System.Design",
    "System.Drawing.Design",
)

# Core assemblies to index from Microsoft.NETCore.App.Ref (keeps index fast & relevant)
CORE_XML_PREFIXES = (
    "System.Runtime",
    "System.Collections",
    "System.Linq",
    "System.Threading",
    "System.ComponentModel",
    "System.IO",
    "System.Text",
    "System.Net",
    "System.ObjectModel",
    "System.Diagnostics",
    "System.Reflection",
    "System.Windows",
)


def parse_version_tuple(name: str) -> tuple[int, ...]:
    nums = [int(x) for x in re.findall(r"\d+", name)]
    return tuple(nums) if nums else (0,)


def pick_latest_subdir(parent: Path) -> Path | None:
    if not parent.is_dir():
        return None
    dirs = [p for p in parent.iterdir() if p.is_dir()]
    if not dirs:
        return None
    dirs.sort(key=lambda p: parse_version_tuple(p.name), reverse=True)
    return dirs[0]


def discover_dotnet_roots(explicit: str | None) -> list[Path]:
    roots: list[Path] = []
    if explicit:
        roots.append(Path(explicit))
    env_root = os.environ.get("DOTNET_ROOT")
    if env_root:
        roots.append(Path(env_root))
    if os.name == "nt":
        pf = os.environ.get("ProgramFiles", r"C:\Program Files")
        roots.append(Path(pf) / "dotnet")
    else:
        roots.extend([Path("/usr/share/dotnet"), Path("/usr/local/share/dotnet"), Path.home() / ".dotnet"])
    seen: set[str] = set()
    unique: list[Path] = []
    for r in roots:
        key = str(r).lower()
        if key not in seen and r.is_dir():
            seen.add(key)
            unique.append(r)
    return unique


def discover_xml_files(dotnet_root: str | None, assets_path: str | None) -> list[Path]:
    xml_files: list[Path] = []
    seen_asm: set[str] = set()

    def add_xml(path: Path) -> None:
        if not path.is_file() or path.stat().st_size < 128:
            return
        key = path.stem.lower()
        if key in seen_asm:
            return
        seen_asm.add(key)
        xml_files.append(path)

    # 1. WindowsDesktop Ref Pack (WPF: PresentationFramework, PresentationCore, WindowsBase, System.Xaml, etc.)
    for root in discover_dotnet_roots(dotnet_root):
        packs = root / "packs"
        desktop_ver = pick_latest_subdir(packs / "Microsoft.WindowsDesktop.App.Ref")
        if desktop_ver:
            ref_tfm = pick_latest_subdir(desktop_ver / "ref")
            if ref_tfm:
                for xml_file in sorted(ref_tfm.glob("*.xml")):
                    if xml_file.name.lower() == "frameworklist.xml":
                        continue
                    if any(xml_file.stem.startswith(pref) for pref in DESKTOP_SKIP_PREFIXES):
                        continue
                    add_xml(xml_file)

        core_ver = pick_latest_subdir(packs / "Microsoft.NETCore.App.Ref")
        if core_ver:
            ref_tfm = pick_latest_subdir(core_ver / "ref")
            if ref_tfm:
                for xml_file in sorted(ref_tfm.glob("*.xml")):
                    if any(xml_file.stem.startswith(pref) for pref in CORE_XML_PREFIXES):
                        add_xml(xml_file)

    # 2. Project NuGet XML docs from project.assets.json (e.g., iNKORE.UI.WPF.Modern, CommunityToolkit.Mvvm)
    if assets_path and Path(assets_path).is_file():
        try:
            data = json.loads(Path(assets_path).read_text(encoding="utf-8-sig"))
            pkg_folders = [Path(p) for p in data.get("packageFolders", {}).keys() if Path(p).is_dir()]
            libraries = data.get("libraries", {})
            for lib_info in libraries.values():
                if lib_info.get("type") != "package":
                    continue
                rel_dir = lib_info.get("path")
                files = lib_info.get("files", [])
                if not rel_dir:
                    continue
                xml_rels = [f for f in files if f.lower().startswith("lib/") and f.lower().endswith(".xml")]
                if not xml_rels:
                    continue
                # Prefer highest net* TFM XML per assembly
                xml_rels.sort(key=lambda s: parse_version_tuple(s), reverse=True)
                for folder in pkg_folders:
                    pkg_root = folder / rel_dir
                    if pkg_root.is_dir():
                        for rel in xml_rels:
                            add_xml(pkg_root / rel)
                        break
        except Exception:
            pass

    return xml_files


def clean_cref(cref: str) -> str:
    if not cref:
        return ""
    if len(cref) > 2 and cref[1] == ":":
        cref = cref[2:]
    # Strip generic backticks and parameter list for display readability
    cref = re.sub(r"`\d+", "", cref)
    return cref


def render_inline(elem: ET.Element | None) -> str:
    if elem is None:
        return ""
    parts: list[str] = []
    if elem.text:
        parts.append(elem.text)
    for child in elem:
        tag = child.tag.split("}")[-1].lower()
        if tag in ("see", "seealso"):
            cref = child.attrib.get("cref") or child.attrib.get("langword") or child.attrib.get("href") or ""
            label = (child.text or "").strip() or clean_cref(cref).split(".")[-1]
            parts.append(f"`{label}`")
        elif tag in ("paramref", "typeparamref"):
            name = child.attrib.get("name") or (child.text or "").strip()
            parts.append(f"`{name}`")
        elif tag == "c":
            parts.append(f"`{(child.text or '').strip()}`")
        elif tag == "code":
            code = (child.text or "").strip("\n")
            parts.append(f"\n```csharp\n{code}\n```\n")
        elif tag == "para":
            inner = render_inline(child).strip()
            if inner:
                parts.append(f"\n\n{inner}\n\n")
        elif tag == "list":
            items = []
            for item in child.findall(".//item"):
                term = render_inline(item.find("term")).strip()
                desc = render_inline(item.find("description")).strip()
                if term and desc:
                    items.append(f"- **{term}**: {desc}")
                elif desc:
                    items.append(f"- {desc}")
                elif term:
                    items.append(f"- {term}")
            if items:
                parts.append("\n" + "\n".join(items) + "\n")
        else:
            parts.append(render_inline(child))
        if child.tail:
            parts.append(child.tail)
    text = "".join(parts)
    # Normalize excessive horizontal whitespace while keeping paragraph breaks
    text = re.sub(r"[ \t]+\n", "\n", text)
    text = re.sub(r"\n[ \t]+", "\n", text)
    text = re.sub(r"[ \t]{2,}", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def split_member_id(raw_id: str) -> tuple[str, str, str, str]:
    """Return (kind, full_name, short_name, owner)."""
    if len(raw_id) < 3 or raw_id[1] != ":":
        return "", raw_id, raw_id, ""
    kind = raw_id[0]
    body = raw_id[2:]
    sig = ""
    paren = body.find("(")
    if paren != -1:
        sig = body[paren:]
        body_no_sig = body[:paren]
    else:
        body_no_sig = body

    if kind == "T":
        short = body_no_sig.rsplit(".", 1)[-1]
        short = re.sub(r"`\d+", "", short)
        owner = body_no_sig.rsplit(".", 1)[0] if "." in body_no_sig else ""
        return kind, body, short, owner

    if "." in body_no_sig:
        owner, member = body_no_sig.rsplit(".", 1)
    else:
        owner, member = "", body_no_sig
    short = re.sub(r"`\d+", "", member)
    if short == "#ctor":
        short = owner.rsplit(".", 1)[-1]
    return kind, body_no_sig + sig, short, owner


def ensure_schema(conn: sqlite3.Connection) -> None:
    conn.executescript(
        """
        CREATE TABLE IF NOT EXISTS meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE TABLE IF NOT EXISTS symbols (
            raw_id TEXT PRIMARY KEY,
            kind TEXT NOT NULL,
            full_name TEXT NOT NULL,
            short_name TEXT NOT NULL,
            short_lower TEXT NOT NULL,
            full_lower TEXT NOT NULL,
            owner TEXT NOT NULL,
            assembly TEXT NOT NULL,
            priority INTEGER NOT NULL,
            summary TEXT NOT NULL,
            remarks TEXT NOT NULL,
            returns TEXT NOT NULL,
            params_json TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_short_lower ON symbols(short_lower);
        CREATE INDEX IF NOT EXISTS idx_owner ON symbols(owner);
        CREATE INDEX IF NOT EXISTS idx_kind ON symbols(kind);
        """
    )


def build_fingerprint(xml_files: list[Path]) -> str:
    entries = []
    for p in xml_files:
        try:
            st = p.stat()
            entries.append(f"{p}|{st.st_size}|{int(st.st_mtime)}")
        except OSError:
            pass
    return "\n".join(entries)


def cmd_index(args: argparse.Namespace) -> int:
    db_path = Path(args.db)
    db_path.parent.mkdir(parents=True, exist_ok=True)
    xml_files = discover_xml_files(args.dotnet_root, args.assets)
    fingerprint = build_fingerprint(xml_files)

    conn = sqlite3.connect(str(db_path))
    try:
        ensure_schema(conn)
        if not args.force:
            row = conn.execute("SELECT value FROM meta WHERE key = 'fingerprint'").fetchone()
            if row and row[0] == fingerprint:
                count = conn.execute("SELECT COUNT(*) FROM symbols").fetchone()[0]
                print(json.dumps({"rebuilt": False, "symbols": count, "files": len(xml_files)}))
                return 0

        conn.execute("DELETE FROM symbols")
        rows_batch: list[tuple] = []
        total = 0

        for xml_file in xml_files:
            try:
                tree = ET.parse(xml_file)
                root = tree.getroot()
            except Exception:
                continue
            asm_el = root.find("assembly/name")
            assembly = (asm_el.text or "").strip() if asm_el is not None else xml_file.stem
            prio = PRIORITY_ASSEMBLIES.get(assembly, 20)
            members_el = root.find("members")
            if members_el is None:
                continue

            for member in members_el.findall("member"):
                raw_id = member.attrib.get("name", "")
                kind, full_name, short_name, owner = split_member_id(raw_id)
                if kind not in KIND_NAMES:
                    continue
                summary = render_inline(member.find("summary"))
                remarks = render_inline(member.find("remarks"))
                returns = render_inline(member.find("returns"))
                params = []
                for p in member.findall("param"):
                    pname = p.attrib.get("name", "")
                    ptext = render_inline(p)
                    if pname or ptext:
                        params.append([pname, ptext])
                rows_batch.append(
                    (
                        raw_id,
                        kind,
                        full_name,
                        short_name,
                        short_name.lower(),
                        full_name.lower(),
                        owner,
                        assembly,
                        prio,
                        summary,
                        remarks,
                        returns,
                        json.dumps(params, ensure_ascii=False),
                    )
                )
                if len(rows_batch) >= 2000:
                    conn.executemany(
                        "INSERT OR REPLACE INTO symbols VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        rows_batch,
                    )
                    total += len(rows_batch)
                    rows_batch.clear()

        if rows_batch:
            conn.executemany(
                "INSERT OR REPLACE INTO symbols VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
                rows_batch,
            )
            total += len(rows_batch)

        conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('fingerprint', ?)", (fingerprint,))
        conn.execute("INSERT OR REPLACE INTO meta(key, value) VALUES ('file_count', ?)", (str(len(xml_files)),))
        conn.commit()
        print(json.dumps({"rebuilt": True, "symbols": total, "files": len(xml_files)}))
        return 0
    finally:
        conn.close()


def normalize_query(q: str) -> list[str]:
    q = q.strip()
    if ":" in q and not q.startswith(("T:", "P:", "M:", "E:", "F:")):
        # XAML prefix like ui:AppBarButton -> AppBarButton
        q = q.split(":", 1)[1]
    variants = [q.lower()]
    if not q.lower().endswith("attribute"):
        variants.append((q + "Attribute").lower())
    if not q.lower().endswith("extension"):
        variants.append((q + "Extension").lower())
    return variants


def cmd_search(args: argparse.Namespace) -> int:
    db_path = Path(args.db)
    if not db_path.is_file():
        print("[]")
        return 0
    query = args.query.strip()
    if not query:
        print("[]")
        return 0

    variants = normalize_query(query)
    q_low = variants[0]
    limit = args.limit

    conn = sqlite3.connect(str(db_path))
    try:
        placeholders = ",".join("?" for _ in variants)
        sql = f"""
            SELECT raw_id, kind, full_name, short_name, owner, assembly, summary, priority,
                   CASE
                     WHEN short_lower IN ({placeholders}) THEN 0
                     WHEN short_lower LIKE ? THEN 1
                     WHEN full_lower LIKE ? THEN 2
                     ELSE 3
                   END AS match_rank,
                   CASE kind WHEN 'T' THEN 0 WHEN 'P' THEN 1 WHEN 'E' THEN 2 WHEN 'M' THEN 3 ELSE 4 END AS kind_rank
            FROM symbols
            WHERE short_lower IN ({placeholders})
               OR short_lower LIKE ?
               OR full_lower LIKE ?
            ORDER BY match_rank ASC, kind_rank ASC, priority ASC, LENGTH(full_name) ASC
            LIMIT ?
        """
        prefix_pat = q_low + "%"
        contains_pat = "%" + q_low + "%"
        params = [*variants, prefix_pat, contains_pat, *variants, prefix_pat, contains_pat, limit]
        rows = conn.execute(sql, params).fetchall()
        results = []
        for r in rows:
            summary_line = (r[6] or "").splitlines()[0] if r[6] else ""
            if len(summary_line) > 100:
                summary_line = summary_line[:97] + "..."
            results.append(
                {
                    "id": r[0],
                    "kind": KIND_NAMES.get(r[1], r[1]),
                    "kind_code": r[1],
                    "full_name": r[2],
                    "short_name": r[3],
                    "owner": r[4],
                    "assembly": r[5],
                    "summary": summary_line,
                    "priority": r[7],
                }
            )
        print(json.dumps(results, ensure_ascii=False))
        return 0
    finally:
        conn.close()


def format_signature(kind: str, full_name: str) -> str:
    return re.sub(r"`\d+", "", full_name)


def cmd_show(args: argparse.Namespace) -> int:
    db_path = Path(args.db)
    if not db_path.is_file():
        print("WPF 文档索引尚未生成，请先运行 :WpfDocsRebuild")
        return 1

    conn = sqlite3.connect(str(db_path))
    try:
        row = conn.execute(
            "SELECT raw_id, kind, full_name, short_name, owner, assembly, summary, remarks, returns, params_json "
            "FROM symbols WHERE raw_id = ?",
            (args.id,),
        ).fetchone()
        if not row:
            print(f"未找到文档条目：{args.id}")
            return 1

        raw_id, kind, full_name, short_name, owner, assembly, summary, remarks, returns, params_json = row
        lines: list[str] = []
        lines.append(f"# {short_name} ({KIND_NAMES.get(kind, kind)})")
        lines.append("")
        lines.append(f"- **全名**：`{format_signature(kind, full_name)}`")
        if owner:
            lines.append(f"- **所属**：`{owner}`")
        lines.append(f"- **程序集**：`{assembly}`")
        lines.append("")

        if summary:
            lines.append("## 概要")
            lines.append("")
            lines.append(summary)
            lines.append("")

        params = json.loads(params_json or "[]")
        if params:
            lines.append("## 参数")
            lines.append("")
            for pname, ptext in params:
                lines.append(f"- `{pname}`：{ptext}")
            lines.append("")

        if returns:
            lines.append("## 返回值")
            lines.append("")
            lines.append(returns)
            lines.append("")

        if remarks:
            lines.append("## 备注")
            lines.append("")
            lines.append(remarks)
            lines.append("")

        if kind == "T":
            members = conn.execute(
                "SELECT raw_id, kind, short_name, full_name, summary FROM symbols "
                "WHERE owner = ? AND kind != 'T' ORDER BY kind, short_name",
                (full_name,),
            ).fetchall()
            grouped: dict[str, list[tuple]] = {"P": [], "E": [], "M": [], "F": []}
            for m in members:
                if m[1] in grouped:
                    grouped[m[1]].append(m)

            section_titles = [("P", "属性 (Properties)"), ("E", "事件 (Events)"), ("M", "方法 (Methods)"), ("F", "字段 (Fields)")]
            for code, title in section_titles:
                items = grouped[code]
                if not items:
                    continue
                lines.append(f"## {title} ({len(items)})")
                lines.append("")
                for m_id, _, m_short, m_full, m_sum in items[:60]:
                    one_line = (m_sum or "").splitlines()[0] if m_sum else ""
                    if len(one_line) > 90:
                        one_line = one_line[:87] + "..."
                    sig = m_short
                    if code == "M" and "(" in m_full:
                        sig = m_short + m_full[m_full.find("("):]
                        if len(sig) > 55:
                            sig = m_short + "(...)"
                    if one_line:
                        lines.append(f"- `{sig}` — {one_line}")
                    else:
                        lines.append(f"- `{sig}`")
                if len(items) > 60:
                    lines.append(f"- … 另有 {len(items) - 60} 项")
                lines.append("")

        lines.append("---")
        lines.append("_快捷键：`K`/`<CR>` 查光标词 · `s` 搜索 · `<BS>` 返回上一页 · `go` 打开 Microsoft Learn · `q` 关闭_")
        print("\n".join(lines))
        return 0
    finally:
        conn.close()


def cmd_status(args: argparse.Namespace) -> int:
    db_path = Path(args.db)
    xml_files = discover_xml_files(args.dotnet_root, args.assets)
    symbols = 0
    if db_path.is_file():
        try:
            conn = sqlite3.connect(str(db_path))
            symbols = conn.execute("SELECT COUNT(*) FROM symbols").fetchone()[0]
            conn.close()
        except Exception:
            symbols = 0
    print(
        json.dumps(
            {
                "db": str(db_path),
                "ready": db_path.is_file() and symbols > 0,
                "symbols": symbols,
                "xml_files": len(xml_files),
            },
            ensure_ascii=False,
        )
    )
    return 0


def main() -> int:
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8")
    parser = argparse.ArgumentParser()
    parser.add_argument("--db", required=True)
    parser.add_argument("--dotnet-root", default=None)
    parser.add_argument("--assets", default=None)
    sub = parser.add_subparsers(dest="cmd", required=True)

    p_idx = sub.add_parser("index")
    p_idx.add_argument("--force", action="store_true")

    p_search = sub.add_parser("search")
    p_search.add_argument("query")
    p_search.add_argument("--limit", type=int, default=40)

    p_show = sub.add_parser("show")
    p_show.add_argument("id")

    sub.add_parser("status")

    args = parser.parse_args()
    if args.cmd == "index":
        return cmd_index(args)
    if args.cmd == "search":
        return cmd_search(args)
    if args.cmd == "show":
        return cmd_show(args)
    if args.cmd == "status":
        return cmd_status(args)
    return 1


if __name__ == "__main__":
    raise SystemExit(main())
