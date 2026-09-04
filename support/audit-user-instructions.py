#!/usr/bin/env python3
"""Reject ARMv8.1 LSE and later atomic instructions in userland artifacts.

Inspect actual Mach-O code, including every member of an archive. This is a
specific atomic-instruction check, not a general proof of Cortex-A72 support.
"""
import argparse
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("artifacts", nargs="+")
args = parser.parse_args()
instruction = re.compile(r"^\s*[0-9a-f]+:\s+([.a-z][a-z0-9.]*)\b", re.MULTILINE)
lse = re.compile(r"(?:cas[a-z]*|swp[a-z]*|(?:ld|st)(?:add|clr|eor|set|smax|smin|umax|umin)[a-z]*|(?:ld|st)64b[a-z]*)$")
failed = False
for artifact in args.artifacts:
    result = subprocess.run(
        ["xcrun", "llvm-objdump", "--macho", "--disassemble", "--no-show-raw-insn",
         "--mattr=+lse,+ls64", artifact],
        text=True, capture_output=True, check=True)
    matches = list(instruction.finditer(result.stdout))
    if not matches:
        raise SystemExit(f"No machine instructions found: {artifact}")
    forbidden = [m.group(0).strip() for m in matches
                 if lse.fullmatch(m.group(1)) or m.group(1).startswith(".")]
    if "<unknown>" in result.stdout:
        forbidden.append("undecoded instruction")
    if forbidden:
        print(f"FAIL {artifact}:\n" + "\n".join(forbidden))
        failed = True
    else:
        print(f"PASS {artifact}: {len(matches)} instructions, no LSE atomics")
raise SystemExit(1 if failed else 0)
