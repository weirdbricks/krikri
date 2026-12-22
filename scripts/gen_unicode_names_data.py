#!/usr/bin/env python3
"""Regenerate src/krikri/unicode_names_data.cr from Python's unicodedata.

`ansible.builtin.replace` (and lineinfile) compile their patterns with
Python's `re`, which resolves `\\N{NAME}` through `unicodedata.lookup`.
PCRE2 - krikri's regex engine - refuses that escape outright, so without a
name table a pattern real matches fails here with an engine-internal
message. This generator bakes the table CPython itself answers from:

* every codepoint whose `unicodedata.name()` is not one of the algorithmic
  CJK ideograph names, split into the names `lookup` resolves
  case-insensitively and those it requires verbatim (the Hangul syllables,
  which CPython answers from the algorithmic name and only in uppercase);
* the `CJK UNIFIED IDEOGRAPH-XXXX` ranges, which are formulaic and stored as
  ranges instead of 97k lines;
* the formal aliases from NameAliases.txt (`LF`, `BOM`, ...), which
  `lookup` accepts and `name()` never reports.

The aliases file is UCD data, versioned with the Unicode release it came
from; drop the matching NameAliases-<version>.txt under scripts/data/ and the
generator picks the newest one. It must agree with the `unidata_version` of
the Python that answers `lookup`, or the baked table would accept names real
rejects (and vice versa) - the generator refuses to run on a mismatch.

Usage:
  python3 scripts/gen_unicode_names_data.py             # rewrite the file
  python3 scripts/gen_unicode_names_data.py --check     # verify it (exit 1 on drift)
"""

import base64
import gzip
import os
import re
import sys
import unicodedata

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DATA_DIR = os.path.join(REPO, "scripts", "data")
OUT = os.path.join(REPO, "src", "krikri", "unicode_names_data.cr")

CJK_PREFIX = "CJK UNIFIED IDEOGRAPH-"
HEX_UPPER = re.compile(r"\A[0-9A-F]+\Z")


def aliases_file() -> str:
    names = sorted(
        (name for name in os.listdir(DATA_DIR)
         if name.startswith("NameAliases-") and name.endswith(".txt")),
        key=lambda name: [int(part) for part in
                          re.match(r"NameAliases-(\d+(?:\.\d+)*)\.txt", name).group(1).split(".")],
    )
    if not names:
        raise SystemExit(f"no scripts/data/NameAliases-<version>.txt found")
    return os.path.join(DATA_DIR, names[-1])


def load_aliases(path: str) -> list:
    aliases = []
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#"):
                continue
            fields = [field.strip() for field in line.split(";")]
            if len(fields) < 3:
                continue
            codepoint = int(fields[0], 16)
            aliases.append((fields[1], codepoint))
    return aliases


def build():
    names = []
    hangul = []
    cjk_ranges = []
    for codepoint in range(0x110000):
        name = unicodedata.name(chr(codepoint), None)
        if not name:
            continue
        if name.startswith(CJK_PREFIX):
            if cjk_ranges and codepoint == cjk_ranges[-1][1] + 1:
                cjk_ranges[-1][1] = codepoint
            else:
                cjk_ranges.append([codepoint, codepoint])
            continue
        try:
            unicodedata.lookup(name.lower())
            names.append((name, codepoint))
        except KeyError:
            hangul.append((name, codepoint))

    alias_dir = aliases_file()
    version = re.search(r"NameAliases-(\d+(?:\.\d+)*)\.txt", alias_dir).group(1)
    if version != unicodedata.unidata_version:
        raise SystemExit(
            f"{alias_dir} is {version} but this Python answers lookup from "
            f"{unicodedata.unidata_version}; vendor the matching NameAliases file")
    for alias, codepoint in load_aliases(alias_dir):
        try:
            resolved = unicodedata.lookup(alias.lower())
        except KeyError:
            raise SystemExit(f"alias {alias!r} is not resolvable by this Python")
        if resolved != chr(codepoint):
            raise SystemExit(f"alias {alias!r} resolves to {resolved!r}, not U+{codepoint:04X}")
        names.append((alias, codepoint))

    names.sort(key=lambda item: (item[1], item[0]))
    insensitive = "\n".join(f"{codepoint:X}\t{name}" for name, codepoint in names)
    exact = "\n".join(f"{codepoint:X}\t{name}" for name, codepoint in hangul)
    return version, names, insensitive, exact, cjk_ranges


def blob(text: str) -> str:
    return base64.b64encode(
        gzip.compress(text.encode("utf-8"), compresslevel=9, mtime=0)).decode("ascii")


def heredoc(name: str, text: str, width: int = 100) -> list:
    # Ameba's Style/HeredocIndent wants the body and its closing marker one
    # level in from the line using them (this file declares at two levels of
    # module, hence six spaces); Base64.decode skips the breaks either way.
    lines = [f"    {name} = <<-GZB64"]
    lines += [f"      {text[index:index + width]}" for index in range(0, len(text), width)]
    lines.append("      GZB64")
    return lines


def render(version: str, names: list, insensitive: str, exact: str, cjk_ranges: list) -> str:
    ranges = ",\n      ".join(
        f"0x{low:X}_i32..0x{high:X}_i32" for low, high in cjk_ranges)
    lines = [
        "# Generated by scripts/gen_unicode_names_data.py from Python's unicodedata",
        f"# ({version}) - do not edit by hand; rerun the generator instead.",
        "#",
        "# `ansible.builtin.replace` and `lineinfile` compile their patterns with",
        "# Python's re, which resolves \\N{NAME} through unicodedata.lookup. PCRE2",
        "# rejects the escape, so these tables are what let PythonPattern resolve",
        "# the name and rewrite it to PCRE2's \\x{...}.decode into it.",
        'require "compress/gzip"',
        'require "base64"',
        "",
        "module Krikri",
        "  module UnicodeNames",
        f'    UNICODE_VERSION = "{version}"',
        "",
        f"    NAMES = {len(names)}",
        "",
        "    # name.upcase -> codepoint, for the names CPython's lookup resolves",
        "    # case-insensitively.",
    ]
    lines += heredoc("CASE_INSENSITIVE_GZ", blob(insensitive))
    lines += [
        "",
        "    # name -> codepoint, for the names lookup requires verbatim (the",
        "    # Hangul syllables, which CPython answers algorithmically and only",
        "    # in uppercase).",
    ]
    lines += heredoc("EXACT_GZ", blob(exact))
    lines += [
        "",
        "    # CJK UNIFIED IDEOGRAPH-XXXX, whose names are formulaic (97k",
        "    # codepoints) and stored as ranges rather than one line each.",
        "    CJK_PREFIX = " + '"' + CJK_PREFIX + '"',
        "    CJK_RANGES = [",
        f"      {ranges},",
        "    ]",
        "",
        "    @@case_insensitive : Hash(String, Int32)?",
        "    @@exact : Hash(String, Int32)?",
        "",
        "    def self.case_insensitive : Hash(String, Int32)",
        "      @@case_insensitive ||= decode(CASE_INSENSITIVE_GZ)",
        "    end",
        "",
        "    def self.exact : Hash(String, Int32)",
        "      @@exact ||= decode(EXACT_GZ)",
        "    end",
        "",
        "    private def self.decode(gz : String) : Hash(String, Int32)",
        "      table = Hash(String, Int32).new",
        "      # Base64.decode skips the heredoc's line breaks itself.",
        "      raw = Compress::Gzip::Reader.open(IO::Memory.new(Base64.decode(gz))) do |reader|",
        "        reader.gets_to_end",
        "      end",
        "      raw.each_line do |line|",
        "        next if line.empty?",
        "        codepoint, _, name = line.partition('\\t')",
        "        table[name] = codepoint.to_i(16)",
        "      end",
        "      table",
        "    end",
        "",
        "    # unicodedata.lookup's answer for *name*, or nil. The case-insensitive",
        "    # table is tried first (CPython upper-cases those keys), then the",
        "    # verbatim one, then the algorithmic CJK ideograph names - which",
        "    # accept leading zeros in the hex but only uppercase digits, exactly",
        "    # as lookup does.",
        "    def self.lookup(name : String) : Int32?",
        "      if codepoint = case_insensitive[name.upcase]?",
        "        return codepoint",
        "      end",
        "      if codepoint = exact[name]?",
        "        return codepoint",
        "      end",
        "      if hex = name[CJK_PREFIX.size..]?",
        "        if name.starts_with?(CJK_PREFIX) && hex.matches?(/\\A[0-9A-F]+\\z/)",
        "          codepoint = hex.to_i(16)",
        "          return codepoint if CJK_RANGES.any? { |range| range.includes?(codepoint) }",
        "        end",
        "      end",
        "      nil",
        "    end",
        "  end",
        "end",
        "",
    ]
    return "\n".join(lines)


def main() -> int:
    check = "--check" in sys.argv[1:]
    version, names, insensitive, exact, cjk_ranges = build()
    rendered = render(version, names, insensitive, exact, cjk_ranges)
    current = ""
    if os.path.exists(OUT):
        with open(OUT, encoding="utf-8") as handle:
            current = handle.read()
    if check:
        if current != rendered:
            print(f"{OUT} is stale; rerun scripts/gen_unicode_names_data.py", file=sys.stderr)
            return 1
        print(f"{OUT} matches unicodedata {version} ({len(names)} names)")
        return 0
    with open(OUT, "w", encoding="utf-8") as handle:
        handle.write(rendered)
    print(f"wrote {OUT}: unicodedata {version}, {len(names)} names, "
          f"{len(cjk_ranges)} CJK ranges, {len(rendered)} bytes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
