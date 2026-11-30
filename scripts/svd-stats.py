#!/usr/bin/env python3

"""Collect statistics from a corpus of SVD files

This script recursively finds .svd files in a provided directory and counts
the number of occurences for a list of XPath expressions. This is useful
to check if a feature defined in the SVD spec is actually used in the wild
and how often.

Results are written to a .jsonl file to be summarized by your favorite data
crunching tool (duckdb).

Corpus of SVD files may be obtained from: https://github.com/cmsis-svd/cmsis-svd-data
"""

import argparse
import json
from pathlib import Path

from lxml import etree


XPATHS = {
    # writeConstraint tag
    "writeConstraint": "//*[local-name()='writeConstraint']",

    # isDefault tag, child of enumeratedValue
    "isDefault": "//*[local-name()='enumeratedValue']/*[local-name()='isDefault']",

    # 'x' bits in enum value elelements in binary format (eg. 0b01x1010x)
    "enumeratedValue_dont_care": (
        "//*[local-name()='enumeratedValue']"
        "/*[local-name()='value']"
        "[starts-with(normalize-space(.), '#') or "
        "starts-with(normalize-space(.), '0b') or "
        "starts-with(normalize-space(.), '0B')]"
        "[contains(translate(., 'X', 'x'), 'x')]"
    ),
}


def analyze_svd(path: Path) -> dict:
    parser = etree.XMLParser(
        resolve_entities=False,
        no_network=True,
        recover=True,
        huge_tree=True,
    )

    try:
        tree = etree.parse(str(path), parser)

        counts = {
            name: len(tree.xpath(expr))
            for name, expr in XPATHS.items()
        }

        return {
            "file": str(path),
            "status": "ok",
            **counts,
        }

    except (etree.XMLSyntaxError, OSError) as exc:
        return {
            "file": str(path),
            "status": "error",
            "error": str(exc),
            **{name: None for name in XPATHS},
        }


def main():
    arg_parser = argparse.ArgumentParser(
        description="Count selected CMSIS-SVD elements recursively."
    )
    arg_parser.add_argument("directory", type=Path)
    arg_parser.add_argument(
        "-o", "--output",
        type=Path,
        default=None,
        help="Output JSONL file (default: stdout).",
    )

    args = arg_parser.parse_args()

    output = args.output.open("w", encoding="utf-8") if args.output else None

    try:
        import sys
        stream = output or sys.stdout

        for path in sorted(args.directory.rglob("*")):
            if path.is_file() and path.suffix.lower() == ".svd":
                result = analyze_svd(path)
                print(json.dumps(result), file=stream)

    finally:
        if output:
            output.close()


if __name__ == "__main__":
    main()

