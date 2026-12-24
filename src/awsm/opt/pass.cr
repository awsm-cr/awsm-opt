module Awsm::Opt
  # Result returned by running a single `Pass` against an `Awsm::AST::Module`.
  #
  # Tracks the pass name, whether the module was modified, and the number of
  # discrete transformations applied (such as folded instructions, eliminated
  # functions, stripped sections, or injected metering blocks).
  #
  # ```
  # res = Awsm::Opt::PassResult.new("constant-folding", changed: true, changes: 4)
  # res.changed? # => true
  # res.changes  # => 4
  # ```
  struct PassResult
    # Name of the pass that produced this result.
    getter pass_name : String

    # Whether the pass modified the module.
    getter? changed : Bool

    # Number of transformations applied by the pass.
    getter changes : Int32

    # Creates a new `PassResult`.
    #
    # - *pass_name* : Name of the pass that ran.
    # - *changed* : Whether the module was modified.
    # - *changes* : Count of transformations applied.
    def initialize(@pass_name : String, @changed : Bool, @changes : Int32)
    end

    # Creates a `PassResult` indicating no changes were made.
    #
    # - *pass_name* : Name of the pass that ran.
    #
    # ```
    # res = Awsm::Opt::PassResult.unchanged("peephole")
    # res.changed? # => false
    # ```
    def self.unchanged(pass_name : String) : PassResult
      new(pass_name, false, 0)
    end
  end

  # Aggregate statistics produced by executing a `PassPipeline`.
  #
  # Records the number of fixed-point iterations executed, total transformation
  # count across all passes, and the ordered list of individual `PassResult`s.
  #
  # ```
  # stats = Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel::O2)
  # stats.iterations    # => 2
  # stats.total_changes # => 5
  # stats.changed?      # => true
  # ```
  struct Stats
    # Number of pipeline iterations executed.
    getter iterations : Int32

    # Sum of `PassResult#changes` across all executed passes.
    getter total_changes : Int32

    # Ordered list of every `PassResult` recorded during the pipeline run.
    getter pass_results : Array(PassResult)

    # Creates a new `Stats` summary.
    #
    # - *iterations* : Number of fixed-point iterations executed.
    # - *total_changes* : Total number of transformations applied.
    # - *pass_results* : Individual pass execution results.
    def initialize(@iterations : Int32, @total_changes : Int32, @pass_results : Array(PassResult))
    end

    # Returns `true` if at least one pass modified the module.
    #
    # ```
    # stats = Awsm::Opt::Stats.new(1, 0, [] of Awsm::Opt::PassResult)
    # stats.changed? # => false
    # ```
    def changed? : Bool
      @pass_results.any?(&.changed?)
    end
  end

  # Abstract base class for all WebAssembly AST optimization and transformation passes.
  #
  # Subclass `Pass` and implement `#name` and `#run` to plug custom passes into
  # `PassPipeline`.
  #
  # ```
  # class MyCustomPass < Awsm::Opt::Pass
  #   def name : String
  #     "my-custom-pass"
  #   end
  #
  #   def run(mod : Awsm::AST::Module) : Awsm::Opt::PassResult
  #     Awsm::Opt::PassResult.unchanged(name)
  #   end
  # end
  # ```
  abstract class Pass
    # Returns the unique human-readable name of this pass (e.g. `"constant-folding"`).
    abstract def name : String

    # Runs this pass in-place on *mod* and returns a `PassResult`.
    #
    # - *mod* : The WebAssembly module AST to transform.
    abstract def run(mod : Awsm::AST::Module) : PassResult

    # Returns `true` if this pass is safe to run across multiple fixed-point
    # iterations in a `PassPipeline`.
    #
    # Non-idempotent instrumentation passes such as `GasMeteringPass` override
    # this to `false` so they run at most once per pipeline invocation.
    #
    # ```
    # Awsm::Opt::ConstantFoldingPass.new.repeatable? # => true
    # Awsm::Opt::GasMeteringPass.new.repeatable?     # => false
    # ```
    def repeatable? : Bool
      true
    end
  end
end
