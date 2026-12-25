# Makes the testsuite runner of awsm-core optimize every module and encode it
# again before running it. AWSM_OPT_LEVEL is the level. Modules that were not
# optimized fail. Built together with it:
#
#   crystal build --release optimized_runner.cr AWSM_CORE/conformance/wast_runner.cr -o runner
#   AWSM_OPT_LEVEL=Oz crystal run AWSM_CORE/conformance/run.cr -- runner --removed nop
require "awsm"
require "awsm-opt"

class Awsm::Runtime::CompiledModule
  LEVEL = Opt::OptLevel.parse(ENV["AWSM_OPT_LEVEL"])

  @optimized = false
  protected setter optimized

  def self.new(mod : AST::Module, tier : JIT::Tier = JIT::Tier::Automatic, *, shared_everything : Bool = false) : self
    Validation::Validator.validate(mod, shared_everything: shared_everything)
    Opt.optimize(mod, LEVEL, shared_everything: shared_everything)
    optimized = Binary::Parser.parse(Binary::Encoder.encode(mod))
    instance = allocate
    instance.initialize(optimized, tier, shared_everything: shared_everything)
    instance.optimized = true
    instance
  end

  # Fails if a module was made in a way that the above does not replace.
  def code(metered : Bool = false) : JIT::ModuleCode
    raise "The module was not optimized" unless @optimized
    previous_def
  end
end
