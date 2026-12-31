#!/usr/bin/env python3
"""Fail when a reusable workflow references secrets.<NAME> that is not
declared under on.workflow_call.secrets. secrets.GITHUB_TOKEN is implicit
and exempt. Usage: check-declared-secrets.py <workflow files>"""
import re
import sys
from pathlib import Path

IMPLICIT = {"GITHUB_TOKEN"}


def declared_secrets(text):
    names = set()
    in_wc = False
    in_sec = False
    wc_indent = sec_indent = name_indent = None
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        indent = len(line) - len(line.lstrip())
        key = line.strip()
        if in_sec:
            if indent <= sec_indent:
                in_sec = False
            elif key.endswith(":") and (name_indent is None or indent == name_indent):
                name_indent = indent
                names.add(key[:-1])
            continue
        if in_wc:
            if indent <= wc_indent:
                in_wc = False
            elif key == "secrets:":
                in_sec = True
                sec_indent = indent
            continue
        if re.fullmatch(r"workflow_call:", key):
            in_wc = True
            wc_indent = indent
    return names


def main(args):
    fail = 0
    root = Path.cwd().resolve()
    for arg in args:
        path = (root / arg).resolve()
        if not path.is_relative_to(root):
            print(f"{arg}: outside workspace; refusing")
            fail = 1
            continue
        text = path.read_text()
        used = set(re.findall(r"\$\{\{\s*secrets\.([A-Za-z_][A-Za-z0-9_]*)", text))
        if ".github/actions/" in str(path):
            # composite actions have no secrets context at all; every ref is invalid
            if used:
                print(f"{arg}: action references secrets.* which composite actions cannot use: {sorted(used)}")
                fail = 1
            continue
        if "workflow_call" not in text:
            continue
        declared = declared_secrets(text)
        undeclared = used - declared - IMPLICIT
        if undeclared:
            print(f"{path}: referenced but undeclared secrets: {sorted(undeclared)}")
            fail = 1
    return fail


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
