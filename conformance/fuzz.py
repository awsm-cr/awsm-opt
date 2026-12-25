#!/usr/bin/env python3
"""Checks with random modules that awsm-opt changes nothing but size and speed.

A third of the modules comes from `wasm-tools smith`, a third from awsm's dense.py,
and a third from patterns.py, which writes what the passes look for. Each is
rewritten in several ways (see fuzz.cr). The results have to be valid for
wasm-tools, keep the names of functions, and do the same as the original in awsm:
return the same, trap for the same reason, and leave the same behind. A sample of
the calls is repeated in wasmtime with the rewritten module.

Modules depend only on --seed. Needs `wasm-tools` and `wasmtime` on PATH (or
WASM_TOOLS and WASMTIME), and the directory `conformance` of awsm.
"""
import argparse, collections, concurrent.futures as futures, os, random, re, subprocess, sys, tempfile

import patterns

FEATURES = "wasm3,threads"
TIMEOUT = 120


def make(differential, tools, directory, number):
    """Writes module *number*."""
    if number % 3:
        # The generator of awsm alternates between its two kinds.
        return differential.generate(tools, directory, number)
    path = os.path.join(directory, f"{number}.wasm")
    subprocess.run([tools, "parse", "-", "-o", path], input=patterns.module(number).encode(), check=True)
    return path


def run(runner, output, paths):
    """Runs awsm on *paths*. Returns its calls and what went wrong."""
    try:
        process = subprocess.run([runner, output, *paths], capture_output=True, timeout=TIMEOUT)
        text, end = process.stdout, f"exit status {process.returncode}: {process.stderr.decode('utf8', 'replace')[-500:]}"
    except subprocess.TimeoutExpired as error:
        text, end = error.stdout or b"", "takes too long"
    calls, problems, done = [], [], set()
    for line in text.decode("utf8", "replace").split("\n"):
        fields = line.split("\t")
        if fields[0] == "DONE":
            done.add(fields[1])
        elif fields[0] == "DIFF":
            problems.append(line)
        elif len(fields) == 4:
            calls.append(fields)
    missing = [path for path in paths if path not in done]
    if missing:
        problems.append(f"DIFF\t{missing[0]}\t\trunner stopped: {end}")
    return calls, problems


def check(tools, path):
    """Validates a rewritten module, and the names in it if it is from patterns.py."""
    process = subprocess.run([tools, "validate", "--features", FEATURES, path], capture_output=True, text=True, errors="replace")
    if process.returncode:
        return f"{path}: wasm-tools: {' '.join(process.stderr.split())[:300]}"
    number, mode = os.path.basename(path).split(".")[:2]
    if int(number) % 3 or "Oz" in mode:
        return None
    text = subprocess.run([tools, "print", path], capture_output=True, text=True, errors="replace").stdout
    exports = re.findall(r'\(export "(f\d+)" \(func (\S+)\)\)', text)
    wrong = [export for export in exports if export[1] != "$" + export[0]]
    if wrong or not exports:
        return f"{path}: functions have the wrong names: {wrong}"


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("runner", help="binary built from conformance/fuzz.cr")
    parser.add_argument("--awsm", required=True, help="the directory `conformance` of awsm")
    parser.add_argument("--seed", type=int, default=1, help="number of the first module")
    parser.add_argument("--count", type=int, default=1000, help="modules to generate")
    parser.add_argument("--sample", type=int, default=500, help="calls to repeat in wasmtime")
    parser.add_argument("--keep", help="directory for the modules, instead of a temporary one")
    parser.add_argument("-j", type=int, default=os.cpu_count())
    options = parser.parse_args()
    sys.path.insert(0, options.awsm)
    import differential
    tools, wasmtime = differential.tool("WASM_TOOLS", "wasm-tools"), differential.tool("WASMTIME", "wasmtime")
    runner = os.path.abspath(options.runner)
    with tempfile.TemporaryDirectory() as temporary, futures.ThreadPoolExecutor(options.j) as pool:
        directory = options.keep or temporary
        output = os.path.join(directory, "optimized")
        os.makedirs(output, exist_ok=True)
        paths = list(pool.map(lambda number: make(differential, tools, directory, number), range(options.seed, options.seed + options.count)))
        calls, problems = [], []
        batches = [paths[i:i + 10] for i in range(0, len(paths), 10)]
        for some, bad in pool.map(lambda batch: run(runner, output, batch), batches):
            calls += some
            problems += bad
        written = [os.path.join(output, name) for name in sorted(os.listdir(output))]
        problems += filter(None, pool.map(lambda path: check(tools, path), written))
        pick, outcomes = random.Random(options.seed), collections.Counter()
        # Both kinds of outcomes matter, and traps are fewer.
        trapped = [call for call in calls if call[3].startswith("trap ")]
        others = [call for call in calls if not call[3].startswith("trap ")]
        sample = pick.sample(trapped, min(len(trapped), options.sample // 3))
        sample += pick.sample(others, min(len(others), options.sample - len(sample)))
        for outcome, problem in pool.map(lambda call: differential.compare(wasmtime, call), sample):
            outcomes[outcome] += 1
            if problem:
                problems.append(problem)
    for problem in problems[:40]:
        print("FAILED", problem)
    print(f"{len(paths)} modules rewritten to {len(written)}, {len(calls)} calls, {len(problems)} failures, seed {options.seed}")
    print("wasmtime:", ", ".join(f"{count} {outcome}" for outcome, count in outcomes.most_common()))
    if not calls or not outcomes["same"]:
        print("FAILED nothing was compared")
        return 1
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
