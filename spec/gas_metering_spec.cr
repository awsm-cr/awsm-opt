require "./spec_helper"

describe Awsm::Opt::GasMeteringPass do
  it "succeeds with sufficient gas and traps when gas is exhausted in a loop" do
    wat = <<-WAT
      (module
        (func (export "sum_to") (param $n i32) (result i32)
          (local $i i32)
          (local $acc i32)
          block $done
            loop $loop
              local.get $i
              local.get $n
              i32.gt_s
              br_if $done
              local.get $acc
              local.get $i
              i32.add
              local.set $acc
              local.get $i
              i32.const 1
              i32.add
              local.set $i
              br $loop
            end
          end
          local.get $acc))
      WAT

    # With ample gas: computes sum(0..10) = 55
    mod_ok = parse_wat(wat)
    pass_ok = Awsm::Opt::GasMeteringPass.new(initial_gas: 5_000_i64)
    res_ok = pass_ok.run(mod_ok)
    res_ok.changed?.should be_true
    res_ok.changes.should be > 0
    Awsm::Validation::Validator.validate(mod_ok)

    # Round-trip through binary format
    decoded_ok = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(mod_ok))
    Awsm::Validation::Validator.validate(decoded_ok)
    inst_ok = instantiate(decoded_ok)
    inst_ok.call("sum_to", [Awsm::Runtime::Value.i32(10)])[0].as_i32.should eq(55)

    # With tiny gas: must trap with unreachable
    mod_oom = parse_wat(wat)
    Awsm::Opt::GasMeteringPass.new(initial_gas: 25_i64).run(mod_oom)
    Awsm::Validation::Validator.validate(mod_oom)
    inst_oom = instantiate(mod_oom)
    expect_raises(Awsm::Error::Base) do
      inst_oom.call("sum_to", [Awsm::Runtime::Value.i32(100)])
    end
  end

  it "terminates even an empty infinite loop when gas runs out" do
    wat = <<-WAT
      (module
        (func (export "spin")
          loop $inf
            br $inf
          end))
      WAT

    mod = parse_wat(wat)
    Awsm::Opt::GasMeteringPass.new(initial_gas: 20_i64).run(mod)
    Awsm::Validation::Validator.validate(mod)

    inst = instantiate(mod)
    expect_raises(Awsm::Error::Base) do
      inst.call("spin", [] of Awsm::Runtime::Value)
    end
  end

  it "supports an imported mutable i64 gas global and shifts existing globals" do
    wat = <<-WAT
      (module
        (global $counter (mut i32) (i32.const 40))
        (func (export "inc") (result i32)
          global.get $counter
          i32.const 2
          i32.add
          global.set $counter
          global.get $counter))
      WAT

    mod = parse_wat(wat)
    Awsm::Opt::GasMeteringPass.imported("env", "gas").run(mod)

    # Round-trip through binary format and execute with host-provided i64 global
    decoded = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(mod))

    store = Awsm::Runtime::Store.new
    linker = Awsm::Runtime::Linker.new
    gas_global = Awsm::Runtime::Store::GlobalInstance.new(
      Awsm::Types::GlobalType.new(Awsm::Types::ValueType::I64, mutable: true),
      Awsm::Runtime::Value.i64(1_000_i64)
    )
    linker.define_global("env", "gas", gas_global)

    inst = Awsm::Runtime::ModuleInstance.new(store, decoded, linker)
    inst.call("inc", [] of Awsm::Runtime::Value)[0].as_i32.should eq(42)
    gas_global.get.as_i64.should be < 1_000_i64
  end

  it "runs only once inside a multi-iteration PassPipeline" do
    wat = "(module (func (export \"f\") (result i32) i32.const 1 i32.const 2 i32.add))"
    mod = parse_wat(wat)

    pipeline = Awsm::Opt::PassPipeline.new(max_iterations: 4)
      .add(Awsm::Opt::ConstantFoldingPass.new)
      .add(Awsm::Opt::GasMeteringPass.new(initial_gas: 100_i64))

    stats = pipeline.run(mod)
    gas_runs = stats.pass_results.count { |r| r.pass_name == "gas-metering" }
    gas_runs.should eq(1)
    mod.globals.size.should eq(1)
  end
end
