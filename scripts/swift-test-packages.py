#!/usr/bin/env python3
"""Run `swift test` for every package under Packages/, each with a time limit.

Used by the "Package tests" step of the CI job "build-and-test". A test that waits
forever used to hold the job until its 20 minute timeout without saying which test hung,
because `swift test` buffers its output when it writes to a pipe. This script:

- builds each package's tests first, without a limit, so the limit covers only
  the test run;
- runs the tests verbosely in a pseudo terminal, so the start of every test and
  the results of test cases show up as they happen;
- after PACKAGE_TEST_TIME_LIMIT seconds (default 360, above the longest
  `.timeLimit` of the tests) lists what started but never finished, prints a
  stack sample of the test processes (it names the waiting test functions),
  stops them and fails.

Usage: python3 -I scripts/swift-test-packages.py [package folder ...]
"""

from __future__ import annotations

import os
import pty
import re
import select
import signal
import subprocess
import sys
import tempfile
import termios
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
LIMIT = float(os.environ.get("PACKAGE_TEST_TIME_LIMIT", "360"))
# Swift Testing result lines, e.g. "✔ Test foo() passed after 0.1 seconds." or
# '✘ Test "A display name" with 3 test cases failed after ...'.
STARTED = re.compile(r"Test (.+?) started\.")
ENDED = re.compile(r"Test (.+?)(?: with \d+ test cases?)? (?:passed|failed|skipped)\b")
ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def run(command: list[str], cwd: Path) -> None:
    print(f"$ {' '.join(command)}", flush=True)
    subprocess.run(command, cwd=cwd, check=True)


def capture(command: list[str]) -> str:
    """The command's output, or why it could not run; diagnostics never stop the script."""
    try:
        return subprocess.run(command, capture_output=True, text=True, timeout=60).stdout
    except (OSError, subprocess.SubprocessError) as error:
        return f"({command[0]} failed: {error})"


def descendants(pid: int) -> list[int]:
    """All processes below `pid`, children first."""
    found: list[int] = []
    queue = [pid]
    while queue:
        parent = queue.pop(0)
        children = [int(word) for word in capture(["pgrep", "-P", str(parent)]).split() if word.isdigit()]
        found += children
        queue += children
    return found


def describe_hang(pid: int, output: str) -> None:
    """Prints which tests never finished and where the test processes wait."""
    text = ANSI.sub("", output)
    started = STARTED.findall(text)
    ended = set(ENDED.findall(text))
    unfinished = [name for name in dict.fromkeys(started) if name not in ended]
    # `swift test` passes on the results of whole tests only when the run ends, but those of
    # the cases of parameterized tests at once; so only unfinished cases are certain.
    cases = [name for name in unfinished if name.startswith("case ")]
    print("::group::Test cases that started but did not finish", flush=True)
    for name in cases or ["(none; the stack samples below name the waiting tests)"]:
        print(f"  {name}")
    print("::endgroup::", flush=True)
    print("::group::Tests that started, without a result so far", flush=True)
    for name in [name for name in unfinished if name not in cases] or ["(none)"]:
        print(f"  {name}")
    print("::endgroup::", flush=True)

    for child in [pid] + descendants(pid):
        name = capture(["ps", "-o", "comm=", "-p", str(child)]).strip()
        print(f"::group::Stack sample of {child} {name}", flush=True)
        with tempfile.TemporaryDirectory() as folder:
            report = Path(folder) / "sample.txt"
            failure = capture(["sample", str(child), "3", "-mayDie", "-file", str(report)])
            print(report.read_text(errors="replace") if report.exists() else f"(no sample) {failure}")
        print("::endgroup::", flush=True)


def test_with_limit(package: Path) -> bool:
    command = ["swift", "test", "--skip-build", "--verbose", "--package-path", str(package)]
    print(f"$ {' '.join(command)}  (time limit {LIMIT:.0f} s)", flush=True)
    try:
        primary, secondary = pty.openpty()
        # No "\n" to "\r\n" translation, so the log reads like a pipe's.
        attributes = termios.tcgetattr(secondary)
        attributes[1] &= ~termios.OPOST
        termios.tcsetattr(secondary, termios.TCSANOW, attributes)
    except OSError:  # No terminals (e.g. a sandbox): the output then arrives in blocks.
        primary, secondary = os.pipe()
    process = subprocess.Popen(command, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=secondary,
                               stderr=secondary, start_new_session=True,
                               env={**os.environ, "SWT_SF_SYMBOLS_ENABLED": "0"})
    os.close(secondary)

    deadline = time.monotonic() + LIMIT
    output = bytearray()
    timed_out = False
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            timed_out = True
            break
        ready, _, _ = select.select([primary], [], [], min(remaining, 1.0))
        if ready:
            try:
                data = os.read(primary, 65536)
            except OSError:  # EIO: every writer closed the terminal.
                data = b""
            if not data:
                break
            output += data
            sys.stdout.buffer.write(data)
            sys.stdout.flush()
        elif process.poll() is not None:
            break  # A leftover grandchild may keep the terminal open; the test run is over.

    if timed_out:
        print("\n::endgroup::", flush=True)
        print(f"::error title=Package tests hung::swift test --package-path {package} did not "
              f"finish within {LIMIT:.0f} s.", flush=True)
        describe_hang(process.pid, output.decode(errors="replace"))
        os.killpg(process.pid, signal.SIGKILL)
        process.wait()
        os.close(primary)
        return False

    os.close(primary)
    status = process.wait()
    if status != 0:
        print(f"::error title=Package tests failed::swift test --package-path {package} "
              f"exited with {status}.", flush=True)
    return status == 0


def main() -> int:
    packages = [Path(p) for p in sys.argv[1:]] or sorted(p for p in (ROOT / "Packages").iterdir() if p.is_dir())
    passed = True
    for package in packages:
        print(f"::group::swift test {package.relative_to(ROOT) if package.is_absolute() else package}", flush=True)
        run(["swift", "build", "--build-tests", "--package-path", str(package)], cwd=ROOT)
        passed = test_with_limit(package) and passed
        print("::endgroup::", flush=True)
    return 0 if passed else 1


if __name__ == "__main__":
    sys.exit(main())
