"""Generates modules full of what awsm-opt rewrites: constant expressions with the
numbers that are easy to get wrong, identities, dead code, and definitions that
nothing uses.

Bits of a NaN that arithmetic produced may differ between machines. Such values
are "loose" here, and only used where their bits cannot be seen.
"""
import random

EDGES = {
    "i32": ["0", "1", "-1", "2", "7", "31", "32", "33", "-2147483648", "2147483647", "255", "-128", "65535"],
    "i64": ["0", "1", "-1", "2", "63", "64", "65", "-9223372036854775808", "9223372036854775807", "4294967295", "4294967296", "9007199254740993", "-128"],
    "f32": ["0", "-0", "1", "-1", "0.5", "-0.5", "1.5", "2.5", "-2.5", "0x1p-149", "0x1.fffffep+127", "16777217", "inf", "-inf", "nan", "-nan", "nan:0x200000", "-nan:0x7fffff", "4294967296"],
    "f64": ["0", "-0", "1", "-1", "0.5", "-0.5", "1.5", "2.5", "-2.5", "0x1p-1074", "0x1.fffffffffffffp+1023", "0x1.fffffefffffffp+127", "0x1.ffffffp+127", "0x1p-150", "9007199254740993", "inf", "-inf", "nan", "-nan", "nan:0x4000000000000", "18446744073709551616"],
}
INT = "add sub mul div_s div_u rem_s rem_u and or xor shl shr_s shr_u rotl rotr".split()
COMPARE = "eq ne lt_s lt_u gt_s gt_u le_s le_u ge_s ge_u".split()
FLOAT = "add sub mul div min max".split()
FLOAT_COMPARE = "eq ne lt gt le ge".split()
IDENTITIES = [("0", "add sub or xor shl shr_s shr_u rotl rotr"), ("1", "mul div_s div_u"), ("-1", "and")]


class Body:
    """Writes instructions while keeping track of the stack: pairs of a type and whether it is loose."""

    def __init__(self, pick, functions, depth=0):
        self.pick, self.functions, self.depth = pick, functions, depth
        self.out, self.stack = [], []

    def emit(self, text):
        self.out.append(text)

    def push(self, t, loose=False):
        self.stack.append((t, loose))

    def constant(self, t=None):
        t = t or self.pick.choice(list(EDGES))
        self.emit(f"{t}.const {self.pick.choice(EDGES[t])}")
        self.push(t)

    def binary(self):
        t = self.pick.choice(list(EDGES))
        second = self.pick.random() < .7 or not self.stack or self.stack[-1][0] != t
        if second:
            self.constant(t) if self.pick.random() < .7 else self.local_get(t)
        self.constant(t)
        loose = self.stack.pop()[1] | self.stack.pop()[1]
        if t[0] == "i":
            op = self.pick.choice(INT + COMPARE)
            self.push("i32" if op in COMPARE else t)
        else:
            op = self.pick.choice(FLOAT + FLOAT_COMPARE + ["copysign"])
            self.push("i32", False) if op in FLOAT_COMPARE else self.push(t, loose or op != "copysign")
        self.emit(f"{t}.{op}")

    def unary(self):
        if not self.stack:
            self.constant()
        t, loose = self.stack.pop()
        if t[0] == "i":
            other = "i64" if t == "i32" else "i32"
            ops = [(f"{t}.{op}", t, False) for op in ("clz", "ctz", "popcnt", "extend8_s", "extend16_s")] + [(f"{t}.eqz", "i32", False)] * 3
            ops += [(f"{f}.convert_{t}_{s}", f, False) for f in ("f32", "f64") for s in "su"]
            ops += [("i32.wrap_i64", other, False), ("i64.extend32_s", t, False)] if t == "i64" else [("i64.extend_i32_s", other, False), ("i64.extend_i32_u", other, False)]
            ops += [(f"f{t[1:]}.reinterpret_{t}", "f" + t[1:], False)] * 3
        else:
            ops = [(f"{t}.{op}", t, True) for op in ("ceil", "floor", "trunc", "nearest", "sqrt")] + [(f"{t}.{op}", t, loose) for op in ("abs", "neg", "neg", "neg")]
            ops += [("f64.promote_f32", "f64", True)] if t == "f32" else [("f32.demote_f64", "f32", True)]
            ops += [(f"i{w}.trunc_sat_{t}_{s}", f"i{w}", False) for w in ("32", "64") for s in "su"] + [(f"i32.trunc_{t}_s", "i32", False)]
            ops += [] if loose else [(f"i{t[1:]}.reinterpret_{t}", "i" + t[1:], False)] * 3
        op, result, loose = self.pick.choice(ops)
        self.emit(op)
        self.push(result, loose)

    def twice(self):
        """Pairs of instructions that undo each other."""
        if not self.stack:
            self.constant()
        t, loose = self.stack[-1]
        if t[0] == "f":
            pair = [f"{t}.neg"] * 2 if loose or self.pick.random() < .5 else [f"i{t[1:]}.reinterpret_{t}", f"{t}.reinterpret_i{t[1:]}"]
        elif self.pick.random() < .5:
            pair = [f"f{t[1:]}.reinterpret_{t}", f"{t}.reinterpret_f{t[1:]}"]
        else:
            pair = [f"{t}.eqz"] + ["i32.eqz"] * self.pick.randrange(4)
            self.stack[-1] = "i32", False
        for op in pair:
            self.emit(op)

    def identity(self):
        t = self.pick.choice(["i32", "i64"])
        if not self.stack or self.stack[-1][0] != t:
            self.local_get(t)
        number, ops = self.pick.choice(IDENTITIES)
        self.emit(f"{t}.const {number}")
        self.emit(f"{t}.{self.pick.choice(ops.split())}")

    def local_get(self, t=None):
        t = t or self.pick.choice(list(EDGES))
        self.emit(f"local.get ${t}{self.pick.randrange(2)}")
        self.push(t, t[0] == "f")

    def local_set(self):
        if not self.stack:
            self.constant()
        t, _ = self.stack[-1]
        name = f"${t}{self.pick.randrange(2)}"
        self.emit(f"local.set {name}")
        self.emit(f"local.get {name if self.pick.random() < .8 else f'${t}{self.pick.randrange(2)}'}")
        self.stack[-1] = t, t[0] == "f"

    def global_access(self):
        t = self.pick.choice(["i32", "i64"])
        if self.stack and self.stack[-1][0] == t:
            self.stack.pop()
            self.emit(f"global.set ${t}")
        else:
            self.emit(f"global.get ${t}")
            self.push(t)

    def memory(self):
        name = self.pick.choice(["$small", "$wide"])
        at = "i32" if name == "$small" else "i64"
        if self.stack and self.stack[-1][0] == "i32" and self.pick.random() < .7:
            self.stack.pop()
            self.emit("local.set $value")
            self.emit(f"{at}.const {self.pick.choice(['0', '8', '65532', '65533', '-1'])}")
            self.emit("local.get $value")
            self.emit(f"i32.store {name} offset={self.pick.choice(['0', '4'])}")
        else:
            self.emit(f"{at}.const {self.pick.choice(['0', '8', '65532'])}")
            self.emit(f"i32.load{self.pick.choice(['', '8_s', '16_u'])} {name}")
            self.push("i32")

    def useless(self):
        self.emit(self.pick.choice(["nop", "i32.const 1 drop", "local.get $f640 drop", "ref.func $f0 drop", "ref.null func drop", "global.get $i64 drop",
                                    "nop nop", "f32.const nan drop", "ref.null $node drop"]))

    def call(self):
        if self.functions:
            self.emit(self.pick.choice(["call", "ref.func"]) + f" $f{self.pick.randrange(self.functions)}")
            self.emit("local.set $value" if self.out[-1].startswith("call") else "drop")

    def objects(self):
        self.emit(self.pick.choice([
            "struct.new_default $node ref.test (ref $node)", "i32.const 3 i32.const 4 array.new $numbers array.len",
            "i32.const 0 i32.const 4 array.new_data $numbers $bytes array.len", "i32.const 9 ref.i31 i31.get_s",
            "ref.null $node ref.is_null", "i32.const 5 i32.const 0 call_indirect $used (type $plain)",
            "ref.func $f0 ref.test (ref $plain)"]))
        self.push("i32")

    def nested(self):
        """A block, loop, if or try_table, which gets nothing and returns one value or none."""
        if self.depth > 3:
            return
        inner = Body(self.pick, self.functions, self.depth + 1)
        kind = self.pick.choice(["block", "loop", "if", "if", "try_table", "tail"])
        result = self.pick.choice([None, *EDGES])
        signature = f"(result {result})" if result else ""
        if kind == "if":
            self.emit("local.get $i320")
            self.emit("i32.eqz " * self.pick.randrange(4))
        if kind == "try_table":
            self.emit("block (result i32)")
            self.emit("try_table (catch $number 0)")
            inner.fill(self.pick.randrange(6))
            inner.finish(None)
            self.out += inner.out
            if self.pick.random() < .5:
                self.emit("i32.const 5 throw $number i32.const 1 i32.add drop")
            self.emit("end i32.const 3 end")
            self.push("i32")
            return
        self.emit(f"{'block' if kind == 'tail' else kind} {signature}")
        inner.fill(self.pick.randrange(8))
        inner.finish(result)
        self.out += inner.out
        if kind == "tail" or self.pick.random() < .2:
            self.emit(self.pick.choice(["br 0", "br 0", "i32.const 0 br_table 0 0", "i32.const 1 br_if 0"]) if kind != "loop" else "nop")
            if "br_if" not in self.out[-1] and kind != "loop":
                dead = Body(self.pick, self.functions, 9)
                dead.fill(self.pick.randrange(5))
                dead.finish(result)
                self.out += dead.out + self.pick.choice([[], ["unreachable"], ["ref.func $f0", "drop"]])
        if kind == "if":
            self.emit("else")
            other = Body(self.pick, self.functions, self.depth + 1)
            other.fill(self.pick.randrange(4))
            other.finish(result)
            self.out += other.out
        self.emit("end")
        if result:
            self.push(result, result[0] == "f")

    def fill(self, count):
        steps = [self.constant, self.binary, self.binary, self.binary, self.unary, self.unary, self.unary, self.twice, self.identity,
                 self.local_get, self.local_set, self.global_access, self.memory, self.useless, self.call, self.objects, self.nested]
        for _ in range(count):
            self.pick.choice(steps)()

    def finish(self, result):
        """Leaves one value of type *result*, or nothing."""
        kept = False
        while self.stack:
            t, _ = self.stack.pop()
            if t == result and not kept:
                self.emit(f"local.set ${t}0")
                kept = True
            else:
                self.emit("drop")
        if result:
            self.emit(f"local.get ${result}0") if kept else self.constant(result)


def module(number):
    """The text of module *number*. Exported functions have the same name as their identifier."""
    pick = random.Random(f"patterns {number}")
    count = pick.randrange(3, 9)
    fields = ["(type $plain (func (param i32) (result i32)))",
              "(rec (type $unused_a (func (param (ref null $unused_b)))) (type $unused_b (struct (field (ref null $unused_a)))))"]
    fields += pick.choice([[], ["(type $unused_c (struct (field i64)))"]])
    fields += ["(rec (type $node (sub (struct (field (mut i32)) (field (ref null $node))))) (type $numbers (array (mut i32))))"]
    fields += ["(memory $unused_m 1)"] * pick.randrange(2) + ["(memory $small 1)", "(memory $wide i64 1)"]
    fields += ["(table $unused_t 3 funcref)"] * pick.randrange(2) + ["(table $used 4 funcref)", "(tag $unused_tag (param f32))", "(tag $number (param i32))"]
    fields += ["(global $unused_g i32 (i32.const 4))"] * pick.randrange(2)
    fields += ["(global $i32 (mut i32) (i32.const 3))", "(global $i64 (mut i64) (i64.const -7))", "(global $unused_r funcref (ref.func $spare))"]
    fields += ['(data $unused_d "gone")'] * pick.randrange(2) + ['(data $bytes "\\01\\02\\03\\04\\05\\06\\07\\08\\09\\0a\\0b\\0c\\0d\\0e\\0f\\10\\11\\12\\13")', '(data (memory $small) (i32.const 8) "abcdefgh")']
    fields += ["(elem $unused_e func $spare)"] * pick.randrange(2) + ["(elem (table $used) (i32.const 0) func $spare)", "(elem declare func " + " ".join(f"$f{i}" for i in range(count)) + ")"]
    fields += ['(export "i32" (global $i32))', '(export "i64" (global $i64))', '(export "small" (memory $small))', '(export "wide" (memory $wide))']
    functions = ["(func $spare (param i32) (result i32) local.get 0)"]
    if pick.random() < .3:
        functions.append("(func $begin (global.set $i32 (i32.add (i32.const 1) (i32.const 2))))")
        fields.append("(start $begin)")
    # Functions only call those before them, so that all of them end.
    for i in range(count):
        result = "i32" if i == 0 or pick.random() < .6 else pick.choice(list(EDGES))
        # Only the first ones can be called with one number.
        plain = result == "i32"
        body = Body(pick, 0)
        body.functions = i if plain else 0
        body.fill(pick.choice([3, 10, 30]))
        code = body.out
        if i and body.functions:
            code = [f"local.get $i320 {line}" if line.startswith("call $f") else line for line in code]
        body.out = code
        body.finish(result)
        end = pick.choice(["", "", "return", "unreachable"]) if pick.random() < .3 else ""
        if end == "return":
            end = "return i32.const 1 i32.const 2 i32.add drop unreachable"
        locals_ = " ".join(f"(local ${t}{n} {t})" for t in EDGES for n in range(2) if (t, n) != ("i32", 0))
        kind = "(type $plain) (param $i320 i32) (result i32)" if plain else f"(param $i320 i32) (result {result})"
        name = f'(export "f{i}") ' if pick.random() < .8 or i == count - 1 or not plain else ""
        functions.append(f"(func $f{i} {name}{kind} {locals_} (local $value i32)\n    " + "\n    ".join(line for line in body.out if line) + f"\n    {end})")
        if not plain:
            break
    # The break above leaves functions out that others mention.
    made = sum(1 for text in functions if text.startswith("(func $f"))
    fields = [field if "elem declare" not in field else "(elem declare func " + " ".join(f"$f{i}" for i in range(made)) + ")" for field in fields]
    pick.shuffle(functions)
    return "(module\n  " + "\n  ".join(fields + functions) + ")\n"


if __name__ == "__main__":
    import sys
    print(module(int(sys.argv[1])))
