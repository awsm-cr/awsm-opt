# awsm-opt

> [!WARNING]
> **Experimental.** Its output is written by an encoder that **corrupts some modules** (function tables, multi-memory, GC).

[![CI](https://github.com/awsm-cr/awsm-opt/actions/workflows/ci.yml/badge.svg)](https://github.com/awsm-cr/awsm-opt/actions/workflows/ci.yml)

Pure-Crystal WebAssembly-to-WebAssembly binary optimizer and transformer (a lightweight `wasm-opt` in Crystal), built on [`awsm-ast`](https://github.com/awsm-cr/awsm-ast), [`awsm-wasm`](https://github.com/awsm-cr/awsm-wasm), and [`awsm-validator`](https://github.com/awsm-cr/awsm-validator).

## Features

- **Composable Pass Pipeline (`Awsm::Opt::PassPipeline`)**:
  - Preset optimization levels (`OptLevel::O0`, `O1`, `O2`, `Os`, `Oz`)
  - Fixed-point iteration with configurable `max_iterations`
  - Optional pre- and post-pass validation via `Awsm::Validation::Validator`
  - Top-level helpers `Awsm::Opt.optimize(mod, level)` and `Awsm::Opt.optimize_bytes(bytes, level)`
- **Built-in Optimization & Transformation Passes**:
  - **`ConstantFoldingPass`**: Evaluates constant `i32`/`i64`/`f32`/`f64` expressions. Leaves operations that trap or produce a NaN alone
  - **`PeepholePass`**: Removes `nop`s, algebraic identities, unused constants, redundant conversions, and code after a branch, `return`, `throw` or `unreachable`
  - **`DeadCodeEliminationPass`**: Removes functions, tables, memories, tags, globals, segments and recursion groups of types that nothing uses, and renumbers the rest everywhere, including the `name` section. Imports always stay
  - **`StripCustomSectionsPass`**: Strips debug and name sections, or all custom sections
  - **`GasMeteringPass`**: Makes code pay for the instructions it runs, and for the data bulk instructions process, from an `i64` global that the module exports or imports

Custom sections that address code by offset (`.debug_*`, `sourceMappingURL`, `metadata.code.*`) are dropped as soon as code changes. Relocatable object files are rejected; link them first.

## Installation

Add `awsm-opt` to your `shard.yml`:

```yaml
dependencies:
  awsm-opt:
    github: awsm-cr/awsm-opt
```

Run `shards install`.

## Usage

### Optimize `.wasm` Bytes with Preset Levels

```crystal
require "awsm-opt"

wasm_bytes = File.read("input.wasm").to_slice
optimized = Awsm::Opt.optimize_bytes(wasm_bytes, Awsm::Opt::OptLevel::Oz)
File.write("output.wasm", optimized)
```

### Custom Pass Pipeline

```crystal
require "awsm-opt"

mod = Awsm::Binary::Parser.parse(File.read("input.wasm").to_slice)

pipeline = Awsm::Opt::PassPipeline.new(max_iterations: 4, validate_after: true)
  .add(Awsm::Opt::ConstantFoldingPass.new)
  .add(Awsm::Opt::PeepholePass.new)
  .add(Awsm::Opt::DeadCodeEliminationPass.new)
  .add(Awsm::Opt::StripCustomSectionsPass.new(debug_only: true))

stats = pipeline.run(mod)
puts "Completed in #{stats.iterations} iterations with #{stats.total_changes} changes"
```

### Static Gas Metering

```crystal
require "awsm-opt"

mod = Awsm::Binary::Parser.parse(File.read("untrusted.wasm").to_slice)

cost_model = Awsm::Opt::CostModel.new(
  default_cost: 1_i64,
  call_cost: 10_i64,
  memory_cost: 4_i64,
  loop_cost: 2_i64
)

# Injects a mutable i64 global exported as "__gas" initialized to 50_000
gas_pass = Awsm::Opt::GasMeteringPass.new(initial_gas: 50_000_i64, cost_model: cost_model)
gas_pass.run(mod)

# Or use a host-imported mutable i64 global:
# Awsm::Opt::GasMeteringPass.imported("env", "gas", cost_model).run(mod)

instrumented_bytes = Awsm::Binary::Encoder.encode(mod)
```

## Development & Testing

```bash
crystal spec
crystal spec -Dmt
crystal tool format --check
crystal docs
```

`conformance/gate.py` optimizes every valid module of the official testsuite at every level and with gas metering, validates the results with `wasm-tools`, and runs the scripts with them in `wasmtime`:

```bash
crystal build --release conformance/optimize.cr -o optimize
python3 conformance/gate.py ./optimize
```

## License

MIT — see [LICENSE](LICENSE).
