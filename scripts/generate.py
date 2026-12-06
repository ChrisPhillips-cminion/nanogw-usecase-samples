#!/usr/bin/env python3
"""Generate every use-case project. Run from anywhere: python3 scripts/generate.py"""
import importlib
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "projects"))
import nanolib  # noqa: E402

PROJECTS = [
    "bank_payments",
    "bank_openbanking",
    "bank_cardfraud",
    "ins_motorquotes",
    "ins_claims",
    "fin_marketdata",
]

if __name__ == "__main__":
    built = [importlib.import_module(m).build() for m in PROJECTS]
    nanolib.write_registry(built)
