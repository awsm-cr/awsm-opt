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
  - **`ConstantFoldingPass`**: Evaluates constant `i32`/`i64`/`f32`/`f64` unary, binary, comparison, and conversion expressions while preserving trapping division/remainder by zero and NaN semantics
  - **`PeepholePass`**: Removes `nop`s, eliminates algebraic identities (`x + 0`, `x - 0`, `x | 0`, `x ^ 0`, `x * 1`, `x & -1`, `x << 0`, `x >> 0`), strips pure `const; drop` pairs, fuses `local.set; local.get` into `local.tee`, removes double negations / redundant `i32.eqz` / redundant reinterprets, and trims unreachable dead tails
  - **`DeadFunctionEliminationPass`**: Computes transitive function reachability from exports, `start`, element segments, globals, and `ref.func`, drops unreachable defined functions, and accurately remaps all function indices
  - **`StripCustomSectionsPass`**: Strips debug/name sections (`name`, `.debug_*`, `sourceMappingURL`, `producers`) or all custom sections
  - **`GasMeteringPass`**: Static Wasm-level gas instrumentation using a configurable `CostModel` with either an injected mutable `i64` global or an imported host global, trapping with `unreachable` when gas drops below `0`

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
  .add(Awsm::Opt::DeadFunctionEliminationPass.new)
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

## License

MIT — see [LICENSE](LICENSE).
