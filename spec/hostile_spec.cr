require "./spec_helper"

private alias Opt = Awsm::Opt

private def gas_pass(costs = Opt::CostModel.new, gas = 50_i64) : Opt::GasMeteringPass
  Opt::GasMeteringPass.new(initial_gas: gas, cost_model: costs)
end

# Modules made to attack what rewrites them.
describe Awsm::Opt do
  it "does not let a module refer to the gas counter before it exists" do
    # Global 0 does not exist, but would be the counter afterwards.
    refill = %[(module (func (export "f") (loop i64.const 1000 global.set 0 br 0)))]
    expect_raises(Awsm::Error::ValidationError) { gas_pass.run(parse_wat(refill)) }
    expect_raises(Awsm::Error::ValidationError) { Opt::GasMeteringPass.imported("env", "gas").run(parse_wat(refill)) }
    pipeline = Opt::PassPipeline.new([gas_pass] of Opt::Pass)
    expect_raises(Awsm::Error::ValidationError) { pipeline.run(parse_wat(refill)) }
  end

  it "does not make an invalid module valid" do
    # Everything wrong is behind `return`, which optimization removes.
    text = %[(module (func (export "f") return i32.const 1 call 77))]
    expect_raises(Awsm::Error::ValidationError) { Opt.optimize(parse_wat(text)) }
    bytes = Awsm::Binary::Encoder.encode(parse_wat(text))
    expect_raises(Awsm::Error::ValidationError) { Opt.optimize_bytes(bytes) }
  end

  it "keeps an exhausted counter from wrapping around" do
    # Everything is free but data and calls, so only `memory.fill` charges.
    costs = Opt::CostModel.new(default_cost: 0, memory_cost: 0, control_cost: 0, bulk_unit: 2)
    mod = parse_wat(<<-WAT)
      (module (memory i64 1)
        (func (export "f") (memory.fill (i64.const 0) (i32.const 0) (i64.const -1))))
      WAT
    gas_pass(costs).run(mod)
    instance = instantiate(mod)
    counter = instance.exports["__gas"].as(Awsm::Runtime::Global)
    3.times do
      expect_raises(Awsm::Error::Trap, "unreachable") { instance.call("f", [] of Awsm::Runtime::Value) }
      counter.value.as_i64.should be < 0
    end
  end

  it "refuses prices with which tail calls run forever" do
    expect_raises(Opt::Error, "tail calls") { Opt::CostModel.new(call_cost: 0, control_cost: 0) }
  end

  it "takes linear time for a large recursion group" do
    count = 20_000
    text = String.build do |io|
      io << "(module (rec "
      count.times { io << "(type (func))" }
      io << %[) (func (export "f") (type 0)))]
    end
    mod = parse_wat(text)
    # Took minutes when each member visited all others.
    Time.measure { Opt::DeadCodeEliminationPass.new.run(mod) }.should be < 30.seconds
    mod.types.size.should eq count
  end
end
