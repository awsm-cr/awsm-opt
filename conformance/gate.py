#!/usr/bin/env python3
"""Checks that awsm-opt preserves the official WebAssembly core testsuite.

For every script and mode: optimizes each module the script expects to be valid,
validates the result with wasm-tools, and runs the whole script in wasmtime with
the optimized modules in place of the originals. A script that fails in wasmtime
even with the original modules counts as a failure of the mode "original"; its
modules are only validated.

Needs `wasm-tools` and `wasmtime` on PATH (or WASM_TOOLS and WASMTIME). The suite
is pinned in SPEC_REF. Fails unless the set of failures is exactly what
known_failures.txt lists; no such file means none are.
"""
import argparse, concurrent.futures as cf, hashlib, json, os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
SPEC_REF = "7296ef2a49f97948933a429d754ef3beb4a132ac"
MODES = ["O0", "O1", "O2", "Os", "Oz", "gas", "gas-import"]
COUNTER = b'(module (global (export "gas") (mut i64) (i64.const 0x1000000000000000)))\n(register "awsm")\n'
TOKEN = re.compile(rb'"(?:[^"\\]|\\.)*"|;;[^\n\r]*|\(;|[()]', re.S)
COMMENT = re.compile(rb"\(;|;\)")
SPACE = rb"(?:\s|;;[^\n\r]*[\n\r]|\(;.*?;\)|\(@[^()]*\))"
MODULE = re.compile(rb"\(" + SPACE + rb"*module\b(" + SPACE + rb"+definition\b)?(" + SPACE + rb"+\$[^\s()\";]+)?", re.S)
FEATURES = "function-references=y,gc=y,exceptions=y,memory64=y,multi-memory=y,tail-call=y,relaxed-simd=y,extended-const=y"
REJECTED = ("assert_invalid", "assert_malformed")
TIMEOUT = 60


def forms(text):
    """Yields the (start, end) of every outermost form, leaving out annotations."""
    depth = start = position = 0
    while match := TOKEN.search(text, position):
        token, position = match.group(), match.end()
        if token == b"(;":
            nesting = 1
            while nesting and (match := COMMENT.search(text, position)):
                nesting += 1 if match.group() == b"(;" else -1
                position = match.end()
        elif token == b"(":
            if depth == 0: start = match.start()
            depth += 1
        elif token == b")":
            depth -= 1
            if depth == 0 and text[start + 1:start + 2] != b"@": yield start, position


def module_span(script, start, end):
    """Returns the span of the module that the command at *start* is or contains."""
    if MODULE.match(script, start):
        return start, end
    inner, stop = next(forms(script[start + 1:end - 1]))
    return start + 1 + inner, start + 1 + stop


def substitute(script, commands, directory):
    """Replaces the text of every module in *script* by its binary in *directory*.

    Leaves out the assertions that a module is rejected: they concern wasmtime only.
    """
    spans = list(forms(script))
    if len(commands) == 1 and not MODULE.match(script, spans[0][0]):
        spans = [(0, len(script))]  # The fields of a single module, without "(module".
    if len(spans) != len(commands):
        raise ValueError(f"{len(spans)} forms but {len(commands)} commands")
    out, position = [], 0
    for (start, end), command in zip(spans, commands):
        path = os.path.join(directory, binary_name(command) or ".")
        if command["type"] in REJECTED:
            out.append(escape(script[position:start]))
        elif os.path.isfile(path):
            if len(commands) > 1: start, end = module_span(script, start, end)
            head = MODULE.match(script, start)
            data = "".join(f"\\{byte:02x}" for byte in open(path, "rb").read())
            out += [escape(script[position:start]), head.group() if head else b"(module", b' binary "', data.encode(), b'")']
        else:
            continue
        position = end
    return b"".join(out + [escape(script[position:])])


def escape(text):
    """Spells out non-ASCII bytes: wasmtime rejects some characters in strings as confusing."""
    return re.sub(rb"[\x80-\xff]", lambda match: b"\\%02x" % ord(match.group()), text)


def binary_name(command):
    """Returns the name of the valid binary module that *command* uses, if any."""
    if "filename" in command and command["type"] not in REJECTED:
        return os.path.splitext(command["filename"])[0] + ".wasm"


def fetch(work):
    """Checks the testsuite out below *work*, and returns the directory of its scripts."""
    spec = os.path.join(work, "spec")
    git = lambda *arguments, **options: subprocess.run(["git", "-C", spec, *arguments], **options)
    if not os.path.isdir(os.path.join(spec, ".git")):
        os.makedirs(spec, exist_ok=True)
        git("init", "-q", check=True)
        git("remote", "add", "origin", "https://github.com/WebAssembly/spec.git", check=True)
    if git("cat-file", "-e", SPEC_REF, stderr=subprocess.DEVNULL).returncode:
        git("fetch", "-q", "--depth", "1", "origin", SPEC_REF, check=True)
    if git("rev-parse", "HEAD", capture_output=True, text=True).stdout.strip() != SPEC_REF:
        git("checkout", "-q", "--force", SPEC_REF, check=True)
    return os.path.join(spec, "test", "core")


def read_scripts(core):
    """Returns the contents of every script by name."""
    scripts = {}
    for root, _, files in os.walk(core):
        for file in files:
            if file.endswith(".wast"):
                path = os.path.join(root, file)
                scripts[os.path.relpath(path, core)[:-5].replace(os.sep, "_")] = open(path, "rb").read()
    return scripts


class Gate:
    def __init__(self, options, work):
        self.options, self.work, self.results = options, work, {}

    def once(self, function, data):
        """Calls *function* unless it has succeeded with the same *data*."""
        key = function.__name__, hashlib.sha256(data).digest()
        if key in self.results: return None
        error = function(data)
        if not error: self.results[key] = True
        return error

    def execute(self, *command):
        try:
            result = subprocess.run(command, capture_output=True, text=True, errors="replace", timeout=TIMEOUT)
        except subprocess.TimeoutExpired:
            return "timeout"
        if result.returncode:
            return " ".join((result.stdout + result.stderr).split())[:400] or f"exit {result.returncode}"

    def validate(self, binary):
        with tempfile.NamedTemporaryFile(suffix=".wasm", dir=self.work) as file:
            file.write(binary); file.flush()
            return self.execute(self.options.wasm_tools, "validate", "--features", "all", file.name)

    def run(self, text):
        if not next(forms(text), None): return None  # Nothing but rejected modules.
        with tempfile.NamedTemporaryFile(suffix=".wast", dir=self.work) as file:
            file.write(text); file.flush()
            return self.execute(self.options.wasmtime, "wast", "-W", FEATURES, file.name)

    def prepare(self, name):
        """Collects the valid modules of a script, and runs it unchanged."""
        source = os.path.join(self.options.work, "json", name)
        converted = os.path.join(source, "t.json")
        if not os.path.exists(converted):
            os.makedirs(source, exist_ok=True)
            script = os.path.join(source, "script.wast")
            open(script, "wb").write(self.options.scripts[name])
            subprocess.run([self.options.wasm_tools, "json-from-wast", script, "-o", converted + ".tmp", "--wasm-dir", source], check=True)
            os.rename(converted + ".tmp", converted)
        commands = json.load(open(converted))["commands"]
        directory = os.path.join(self.work, "original", name); os.makedirs(directory)
        for command in commands:
            if module := binary_name(command):
                # Also turns text (from "module quote") into binary.
                error = self.execute(self.options.wasm_tools, "parse", os.path.join(source, command["filename"]), "-o", os.path.join(directory, module)) \
                    if command["filename"].endswith(".wat") else shutil.copy(os.path.join(source, module), directory) and None
                if error: raise RuntimeError(f"{name}: {error}")
        return commands, self.once(self.run, substitute(self.options.scripts[name], commands, directory))

    def check(self, name, mode, commands, runnable):
        """Returns the number of modules and the failures of one script in one mode."""
        original = os.path.join(self.work, "original", name)
        directory = os.path.join(self.work, mode, name); os.makedirs(directory)
        failures = []
        if error := self.execute(self.options.optimize, mode, original, directory): failures.append(f"optimize: {error}")
        modules = sorted(os.listdir(original))
        for module in modules:
            path = os.path.join(directory, module)
            if not os.path.exists(path): failures.append(f"missing: {module}")
            elif error := self.once(self.validate, open(path, "rb").read()): failures.append(f"validate: {module}: {error}")
        if runnable and not failures:
            text = substitute(self.options.scripts[name], commands, directory)
            if error := self.once(self.run, (COUNTER if mode == "gas-import" and modules else b"") + text): failures.append(f"run: {error}")
        return len(modules), failures


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("optimize", help="binary built from conformance/optimize.cr")
    parser.add_argument("--work", default=os.path.join(HERE, ".work"), help="where to keep the testsuite; may be shared with awsm-core")
    parser.add_argument("--mode", choices=MODES, action="append", help="repeatable; all by default")
    parser.add_argument("--filter", default="", help="only scripts whose name contains this")
    parser.add_argument("-j", type=int, default=os.cpu_count())
    parser.add_argument("--update", action="store_true", help="rewrite the list of known failures")
    options = parser.parse_args()
    options.optimize = os.path.abspath(options.optimize)
    options.wasm_tools = os.environ.get("WASM_TOOLS") or shutil.which("wasm-tools") or sys.exit("wasm-tools not found")
    options.wasmtime = os.environ.get("WASMTIME") or shutil.which("wasmtime") or sys.exit("wasmtime not found")
    options.scripts = read_scripts(fetch(options.work))
    names = sorted(name for name in options.scripts if options.filter in name)
    modes = options.mode or MODES
    seen, listed = set(), os.path.join(HERE, "known_failures.txt")
    with cf.ThreadPoolExecutor(options.j) as pool, tempfile.TemporaryDirectory() as work:
        gate = Gate(options, work)
        prepared = dict(zip(names, pool.map(gate.prepare, names)))
        for name, (_, error) in prepared.items():
            if error: print(f"FAIL  original  {name}  {error}"); seen.add(f"original {name}")
        runnable = sum(not error for _, error in prepared.values())
        for mode in modes:
            results = list(pool.map(lambda name: gate.check(name, mode, prepared[name][0], not prepared[name][1]), names))
            for name, (_, failures) in zip(names, results):
                for failure in failures: print(f"FAIL  {mode}  {name}  {failure}")
                if failures: seen.add(f"{mode} {name}")
            print(f"{mode:11} {sum(count for count, _ in results)} modules, {runnable}/{len(names)} scripts run, "
                  f"{sum(bool(failures) for _, failures in results)} scripts failed", flush=True)
    if options.update:
        open(listed, "w").writelines(entry + "\n" for entry in sorted(seen)); return 0
    known = {line.strip() for line in open(listed)} if os.path.exists(listed) else set()
    known = {entry for entry in known if entry.split()[0] in [*modes, "original"] and entry.split()[1] in names}
    for entry in sorted(seen - known): print("NEW FAILURE", entry)
    for entry in sorted(known - seen): print("NOW PASSES (remove from known failures)", entry)
    return 1 if seen != known else 0


if __name__ == "__main__":
    sys.exit(main())
