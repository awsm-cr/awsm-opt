# Makes the testsuite runner of awsm-core optimize every module and encode it
# again before running it. AWSM_OPT_LEVEL is the level. Built together with it:
#
#   crystal build --release optimized_runner.cr AWSM_CORE/conformance/wast_runner.cr -o runner
#   AWSM_OPT_LEVEL=Oz python3 AWSM_CORE/conformance/run.py runner
require "awsm"
require "awsm-opt"

class Awsm::Runtime::CompiledModule
  LEVEL = Opt::OptLevel.parse(ENV["AWSM_OPT_LEVEL"])

  def self.new(mod : AST::Module, tier : JIT::Tier = JIT::Tier::Automatic) : self
    Validation::Validator.validate(mod)
    Opt.optimize(mod, LEVEL)
    optimized = Binary::Parser.parse(Binary::Encoder.encode(mod))
    instance = allocate
    instance.initialize(optimized, tier)
    instance
  end
end
