require "spec"

# `crystal spec -Dmt` spreads the fibers of the specs over several threads.
{% if flag?(:mt) %}
  Fiber::ExecutionContext.default.resize(4)
{% end %}

require "../src/awsm-opt"
require "awsm-wast"
require "awsm-runtime"

def parse_wat(source : String) : Awsm::AST::Module
  Awsm::Text::Parser.parse(source)
end

def instantiate(
  mod : Awsm::AST::Module,
  linker : Awsm::Runtime::Linker = Awsm::Runtime::Linker.new,
  limits : Awsm::Runtime::ExecutionLimits = Awsm::Runtime::ExecutionLimits.default,
) : Awsm::Runtime::ModuleInstance
  store = Awsm::Runtime::Store.new
  Awsm::Runtime::ModuleInstance.new(store, mod, linker, limits)
end

def run_wat(source : String, func_name : String, args : Array(Awsm::Runtime::Value) = [] of Awsm::Runtime::Value) : Array(Awsm::Runtime::Value)
  mod = parse_wat(source)
  instantiate(mod).call(func_name, args)
end

def assert_equivalent(
  wat : String,
  func_name : String,
  args : Array(Awsm::Runtime::Value) = [] of Awsm::Runtime::Value,
  level : Awsm::Opt::OptLevel = Awsm::Opt::OptLevel::O2,
) : Awsm::AST::Module
  before_mod = parse_wat(wat)
  expected = instantiate(before_mod).call(func_name, args)

  opt_mod = parse_wat(wat)
  Awsm::Opt.optimize(opt_mod, level, validate: true)

  # Also round-trip through binary encoder & parser to ensure valid binary output.
  encoded = Awsm::Binary::Encoder.encode(opt_mod)
  decoded = Awsm::Binary::Parser.parse(encoded)
  Awsm::Validation::Validator.validate(decoded)

  actual = instantiate(decoded).call(func_name, args)
  actual.should eq(expected)
  decoded
end
