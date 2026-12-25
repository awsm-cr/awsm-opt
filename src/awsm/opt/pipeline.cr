module Awsm::Opt
  # Configurable optimization and transformation pipeline.
  #
  # Executes an ordered sequence of `Pass` instances against an `AST::Module`,
  # optionally iterating to a fixed point (up to `max_iterations`) and validating
  # the module before and/or after transformation via `Awsm::Validation::Validator`.
  #
  # ```
  # pipeline = Awsm::Opt::PassPipeline.for_level(Awsm::Opt::OptLevel::O2)
  # stats = pipeline.run(mod)
  # puts "Applied #{stats.total_changes} changes in #{stats.iterations} iterations"
  # ```
  class PassPipeline
    # Ordered list of passes executed by this pipeline.
    getter passes : Array(Pass)

    # Maximum number of fixed-point iterations to run (must be >= 1).
    property max_iterations : Int32

    # Whether to validate the module via `Awsm::Validation::Validator` before running passes.
    #
    # Passes assume a valid module. Given another, they can raise any exception or
    # turn it into a valid one that does something else. Only turn this off for
    # modules that were validated already.
    property? validate_before : Bool

    # Whether to validate the module via `Awsm::Validation::Validator` after running passes.
    property? validate_after : Bool

    # Whether validation lets modules use the shared-everything-threads proposal.
    property? shared_everything : Bool

    # Creates a new `PassPipeline`.
    #
    # - *passes* : Initial list of passes to run.
    # - *max_iterations* : Maximum fixed-point iterations (default `8`).
    # - *validate_before* : Validate module before optimization (default `true`).
    # - *validate_after* : Validate module after optimization (default `true`).
    # - *shared_everything* : Accept the shared-everything-threads proposal (default `false`).
    def initialize(
      @passes : Array(Pass) = [] of Pass,
      @max_iterations : Int32 = 8,
      @validate_before : Bool = true,
      @validate_after : Bool = true,
      @shared_everything : Bool = false,
    )
    end

    # Builds a preset `PassPipeline` for the given `OptLevel`.
    #
    # - *level* : Optimization level (`O0`, `O1`, `O2`, `Os`, or `Oz`).
    # - *max_iterations* : Maximum fixed-point iterations (default `8`).
    # - *validate_before* : Validate module before optimization (default `true`).
    # - *validate_after* : Validate module after optimization (default `true`).
    # - *shared_everything* : Accept the shared-everything-threads proposal (default `false`).
    #
    # ```
    # pipeline = Awsm::Opt::PassPipeline.for_level(Awsm::Opt::OptLevel::Os)
    # stats = pipeline.run(mod)
    # ```
    def self.for_level(
      level : OptLevel,
      max_iterations : Int32 = 8,
      validate_before : Bool = true,
      validate_after : Bool = true,
      shared_everything : Bool = false,
    ) : PassPipeline
      passes = [] of Pass
      case level
      when OptLevel::O0
        # No-op
      when OptLevel::O1
        passes << ConstantFoldingPass.new
        passes << PeepholePass.new
      when OptLevel::O2
        passes << ConstantFoldingPass.new
        passes << PeepholePass.new
        passes << DeadCodeEliminationPass.new
      when OptLevel::Os
        passes << ConstantFoldingPass.new
        passes << PeepholePass.new
        passes << DeadCodeEliminationPass.new
        passes << StripCustomSectionsPass.new(debug_only: true)
      when OptLevel::Oz
        passes << ConstantFoldingPass.new
        passes << PeepholePass.new
        passes << DeadCodeEliminationPass.new
        passes << StripCustomSectionsPass.new(debug_only: false)
      end

      new(
        passes: passes,
        max_iterations: max_iterations,
        validate_before: validate_before,
        validate_after: validate_after,
        shared_everything: shared_everything
      )
    end

    # Appends *pass* to this pipeline and returns `self` for chaining.
    #
    # - *pass* : The `Pass` instance to append.
    #
    # ```
    # pipeline = Awsm::Opt::PassPipeline.new
    #   .add(Awsm::Opt::ConstantFoldingPass.new)
    #   .add(Awsm::Opt::PeepholePass.new)
    # ```
    def add(pass : Pass) : self
      @passes << pass
      self
    end

    # Runs the configured passes on *mod* in-place until a fixed point is reached
    # or `max_iterations` is exhausted.
    #
    # Non-repeatable passes (`Pass#repeatable? == false`) are executed only on
    # the first iteration.
    #
    # - *mod* : The WebAssembly module AST to optimize.
    #
    # Returns a `Stats` summary of all pass executions.
    # Raises `Awsm::Error::ValidationError` if validation is enabled and fails.
    #
    # Raises `Error` if *mod* is a relocatable object file.
    def run(mod : AST::Module) : Stats
      Metadata.check!(mod)
      Awsm::Validation::Validator.validate(mod, shared_everything: @shared_everything) if @validate_before

      results = [] of PassResult
      total_changes = 0
      iterations = 0

      unless @passes.empty?
        limit = @max_iterations < 1 ? 1 : @max_iterations
        limit.times do |iter|
          iterations = iter + 1
          iter_changed = false
          ran_any_repeatable = false

          @passes.each do |pass|
            next if iter > 0 && !pass.repeatable?
            ran_any_repeatable = true if pass.repeatable?

            result = pass.run(mod)
            results << result
            total_changes += result.changes
            iter_changed = true if result.changed? && pass.repeatable?
          end

          break unless iter_changed && ran_any_repeatable
        end
      end

      Awsm::Validation::Validator.validate(mod, shared_everything: @shared_everything) if @validate_after

      Stats.new(iterations, total_changes, results)
    end
  end

  # Optimizes *mod* in-place using the preset pipeline for *level*.
  #
  # - *mod* : The WebAssembly module AST to optimize.
  # - *level* : Optimization preset (default `OptLevel::O2`).
  # - *validate* : Whether to validate the module before and after optimization (default `true`).
  #   Only turn this off for modules that were validated already.
  # - *shared_everything* : Whether to accept the shared-everything-threads proposal (default `false`).
  #
  # Returns a `Stats` summary of the optimization run.
  #
  # ```
  # stats = Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel::O2)
  # ```
  def self.optimize(
    mod : AST::Module,
    level : OptLevel = OptLevel::O2,
    validate : Bool = true,
    shared_everything : Bool = false,
  ) : Stats
    PassPipeline.for_level(level, validate_before: validate, validate_after: validate, shared_everything: shared_everything).run(mod)
  end

  # Decodes a `.wasm` binary, optimizes it at *level*, and re-encodes it to bytes.
  #
  # - *bytes* : Input WebAssembly binary bytes.
  # - *level* : Optimization preset (default `OptLevel::O2`).
  # - *validate* : Whether to validate the module before and after optimization (default `true`).
  #   Only turn this off for modules that were validated already.
  # - *shared_everything* : Whether to accept the shared-everything-threads proposal (default `false`).
  #
  # Returns the optimized `.wasm` binary as `Bytes`.
  #
  # ```
  # optimized = Awsm::Opt.optimize_bytes(wasm_bytes, Awsm::Opt::OptLevel::Oz)
  # ```
  def self.optimize_bytes(
    bytes : Bytes,
    level : OptLevel = OptLevel::O2,
    validate : Bool = true,
    shared_everything : Bool = false,
  ) : Bytes
    mod = Awsm::Binary::Parser.parse(bytes)
    stats = optimize(mod, level, validate: validate, shared_everything: shared_everything)
    # Encoding again could still move code, and with it debug information.
    stats.changed? ? Awsm::Binary::Encoder.encode(mod) : bytes
  end
end
