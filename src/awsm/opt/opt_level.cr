# Pure-Crystal WebAssembly-to-WebAssembly optimizer and binary transformer.
#
# Provides a composable pass pipeline (`PassPipeline`), preset optimization
# levels (`OptLevel`), and built-in optimization and instrumentation passes
# (`ConstantFoldingPass`, `PeepholePass`, `DeadFunctionEliminationPass`,
# `StripCustomSectionsPass`, `GasMeteringPass`).
#
# ```
# bytes = Awsm::Binary::Encoder.encode(Awsm::AST::Module.new)
# optimized = Awsm::Opt.optimize_bytes(bytes, Awsm::Opt::OptLevel::O2)
# ```
module Awsm::Opt
  # Preset optimization levels analogous to `wasm-opt` / `clang` flags.
  #
  # - `O0`: No-op (runs no passes).
  # - `O1`: Fast local optimizations (`ConstantFoldingPass`, `PeepholePass`).
  # - `O2`: Full optimizations (`O1` + `DeadFunctionEliminationPass`).
  # - `Os`: Size optimization (`O2` + strips debug/name custom sections).
  # - `Oz`: Aggressive size optimization (`O2` + strips all custom sections).
  #
  # ```
  # level = Awsm::Opt::OptLevel::O2
  # pipeline = Awsm::Opt::PassPipeline.for_level(level)
  # ```
  enum OptLevel
    # No optimization passes.
    O0
    # Basic local optimizations (constant folding + peephole).
    O1
    # Full optimizations (constant folding + peephole + dead function elimination).
    O2
    # Size optimization (`O2` + strip debug/name custom sections).
    Os
    # Aggressive size optimization (`O2` + strip all custom sections).
    Oz
  end
end
