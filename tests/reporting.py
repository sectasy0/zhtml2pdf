"""Shared terminal reporting for test suites and quality checks."""
import argparse
import subprocess
import sys
import time
import unittest

TAGS = ("RUN", "PASS", "FAIL", "SKIP", "SUMMARY", "INFO", "WARN", "DIAG")


def emit(tag, message, stream=None):
    stream = stream if stream is not None else sys.stdout
    for line in str(message).splitlines():
        stream.write(f"[{tag}] {line}\n")
    stream.flush()


def run_command(name, command, stream=None):
    stream = stream if stream is not None else sys.stdout
    emit("RUN", name, stream)
    start = time.monotonic()
    try:
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="backslashreplace")
    except OSError as error:
        emit("FAIL", f"{name}: {error}", stream)
        return 1
    with process:
        try:
            for line in process.stdout:
                line = line.rstrip("\r\n")
                if not line:
                    continue
                if line.startswith(tuple(f"[{tag}] " for tag in TAGS)):
                    print(line, file=stream, flush=True)
                else:
                    emit("DIAG", f"{name}: {line}", stream)
            code = process.wait()
        except KeyboardInterrupt:
            process.terminate()
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                process.kill()
                process.wait()
            emit("FAIL", f"{name}: interrupted", stream)
            return 130
    emit("PASS" if code == 0 else "FAIL", f"{name}: exit={code}", stream)
    emit("SUMMARY", f"{name}: {'PASS' if code == 0 else 'FAIL'} duration={time.monotonic() - start:.2f}s", stream)
    return code if code >= 0 else 128 - code


class TestResult(unittest.TextTestResult):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.showAll = False
        self.dots = False
        self.counts = {"PASS": 0, "FAIL": 0, "SKIP": 0}

    def startTest(self, test):
        super().startTest(test)
        self.outcome = "PASS"
        self.reason = ""
        emit("RUN", test.id(), self.stream)

    def stopTest(self, test):
        self.counts[self.outcome] += 1
        emit(self.outcome, test.id() + self.reason, self.stream)
        super().stopTest(test)

    def addFailure(self, test, error):
        super().addFailure(test, error)
        self.outcome = "FAIL"
        emit("DIAG", self.failures[-1][1], self.stream)

    def addError(self, test, error):
        super().addError(test, error)
        self.outcome = "FAIL"
        emit("DIAG", self.errors[-1][1], self.stream)

    def addSubTest(self, test, subtest, error):
        super().addSubTest(test, subtest, error)
        if error is not None:
            self.outcome = "FAIL"
            emit("DIAG", self._exc_info_to_string(error, subtest), self.stream)

    def addSkip(self, test, reason):
        super().addSkip(test, reason)
        if self.outcome != "FAIL":
            self.outcome = "SKIP"
            self.reason = f": {reason}"

    def addExpectedFailure(self, test, error):
        super().addExpectedFailure(test, error)
        self.outcome = "SKIP"
        self.reason = ": expected failure"

    def addUnexpectedSuccess(self, test):
        super().addUnexpectedSuccess(test)
        self.outcome = "FAIL"
        self.reason = ": unexpected success"


class TestRunner(unittest.TextTestRunner):
    resultclass = TestResult

    def run(self, test):
        result = self._makeResult()
        unittest.registerResult(result)
        result.failfast = self.failfast
        result.buffer = self.buffer
        result.tb_locals = self.tb_locals
        result.startTestRun()
        try:
            test(result)
        finally:
            result.stopTestRun()
        emit("SUMMARY", f"python: passed={result.counts['PASS']} failed={result.counts['FAIL']} "
             f"skipped={result.counts['SKIP']} total={result.testsRun}", self.stream)
        return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("name", help="suite name")
    parser.add_argument("command", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    command = args.command[1:] if args.command[:1] == ["--"] else args.command
    if not command:
        parser.error("a test command is required")
    return run_command(args.name, command)


if __name__ == "__main__":
    sys.exit(main())
