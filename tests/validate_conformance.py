#!/usr/bin/env python3
"""Validate generated PDF/A-2b, PDF/UA-1 and PDF/X-4 samples."""

import argparse
import json
import pathlib
import subprocess
import sys
import xml.etree.ElementTree as ET


def validate(validator, profile, path):
    if not path.is_file():
        raise RuntimeError(f"PDF not found: {path}")
    try:
        result = subprocess.run(
            [validator, "--format", "xml", "--flavour", profile, str(path)],
            text=True,
            capture_output=True,
            timeout=120,
            check=False,
        )
    except FileNotFoundError as error:
        raise RuntimeError(f"veraPDF executable not found: {validator}") from error
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"veraPDF timed out: {path}") from error

    try:
        root = ET.fromstring(result.stdout)
    except ET.ParseError as error:
        raise RuntimeError(f"invalid veraPDF report for {path}: {result.stderr.strip()}") from error
    reports = root.findall("./jobs/job/validationReport")
    expected_profile = {"2b": "PDF/A-2b", "ua1": "PDF/UA-1"}[profile]
    if len(reports) != 1 or expected_profile not in reports[0].get("profileName", ""):
        raise RuntimeError(f"missing {expected_profile} validation report for {path}")
    report = reports[0]
    if result.returncode != 0 or report.get("isCompliant") != "true":
        failures = [
            f'{rule.get("specification")} {rule.get("clause")} test {rule.get("testNumber")}'
            for rule in report.findall(".//rule[@status='failed']")
        ]
        detail = "; ".join(failures) or result.stderr.strip() or f"exit {result.returncode}"
        raise RuntimeError(f"{expected_profile} validation failed for {path}: {detail}")
    print(f"[PASS] {expected_profile}: {path}")


def validate_pdfx(validator, path):
    if not path.is_file():
        raise RuntimeError(f"PDF not found: {path}")
    try:
        result = subprocess.run(
            [validator, "verify", "--no-config", "--pdfx", "x4", "--json", str(path)],
            text=True,
            capture_output=True,
            timeout=120,
            check=False,
        )
    except FileNotFoundError as error:
        raise RuntimeError(f"proof-pdf executable not found: {validator}") from error
    except subprocess.TimeoutExpired as error:
        raise RuntimeError(f"proof-pdf timed out: {path}") from error

    try:
        reports = json.loads(result.stdout)
    except (ValueError, TypeError) as error:
        raise RuntimeError(f"invalid proof-pdf report for {path}: {result.stderr.strip()}") from error
    if not isinstance(reports, list) or len(reports) != 1 or not isinstance(reports[0], dict):
        raise RuntimeError(f"missing PDF/X-4 validation report for {path}")
    report = reports[0]
    if type(report.get("schema")) is not int or report["schema"] != 1 or report.get("level") != "PDF/X-4":
        raise RuntimeError(f"unexpected PDF/X-4 report schema or profile for {path}")
    findings = report.get("findings")
    checks = report.get("checks")
    if not isinstance(findings, list) or not isinstance(checks, list) or any(
        not isinstance(item, dict) for item in findings + checks
    ):
        raise RuntimeError(f"invalid PDF/X-4 findings or checks for {path}")
    if any(item.get("severity") not in ("error", "warning", "info") for item in findings):
        raise RuntimeError(f"invalid PDF/X-4 finding severity for {path}")
    required_checks = {
        "x4.identity.version-value",
        "x4.output-intent.profile-class-prtr",
        "x4.pdf-reference.conforms",
    }
    failures = [
        str(item.get("message", item.get("check", "unspecified failure")))
        for item in findings if item.get("severity") == "error"
    ]
    if result.returncode != 0 or report.get("ok") is not True or report.get("verdict") != "pass" or report.get("structure") != "sound" or failures:
        detail = "; ".join(failures) or result.stderr.strip() or f"exit {result.returncode}"
        raise RuntimeError(f"PDF/X-4 validation failed for {path}: {detail}")
    for required in required_checks:
        matching = [item for item in checks if item.get("id") == required]
        if len(matching) != 1 or matching[0].get("status") != "pass":
            raise RuntimeError(f"missing or failed PDF/X-4 check {required} for {path}")
    for item in findings:
        if item.get("severity") == "warning":
            print(f'[WARN] PDF/X-4 {path}: {item.get("message", item.get("check", "unspecified warning"))}', file=sys.stderr)
    print(f"[PASS] PDF/X-4: {path}")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--validator", default="verapdf", help="path to the veraPDF CLI")
    parser.add_argument("--pdfx-validator", default="proof-pdf", help="path to the proof-pdf CLI")
    parser.add_argument("--pdfa", type=pathlib.Path, action="append", default=[], metavar="PDF")
    parser.add_argument("--pdfua", type=pathlib.Path, action="append", default=[], metavar="PDF")
    parser.add_argument("--pdfx", type=pathlib.Path, action="append", default=[], metavar="PDF")
    args = parser.parse_args(argv)
    if not args.pdfa and not args.pdfua and not args.pdfx:
        parser.error("provide at least one --pdfa, --pdfua or --pdfx PDF")
    try:
        for profile, paths in (("2b", args.pdfa), ("ua1", args.pdfua)):
            for path in paths:
                validate(args.validator, profile, path)
        for path in args.pdfx:
            validate_pdfx(args.pdfx_validator, path)
    except RuntimeError as error:
        print(f"[FAIL] {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
