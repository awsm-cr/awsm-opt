require "./spec_helper"

describe Awsm::Opt::PassPipeline do
  it "is a no-op at OptLevel::O0" do
    wat = <<-WAT
      (module
        (func (export "f") (result i32)
          nop
          i32.const 1
          i32.const 2
          i32.add))
      WAT

    mod = parse_wat(wat)
    stats = Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel::O0)
    stats.changed?.should be_false
    stats.iterations.should eq(0)
    mod.functions[0].body.size.should eq(4)
  end

  it "preserves exact runtime semantics across O1, O2, Os, and Oz and shrinks binary size" do
    wat = <<-WAT
      (module
        (func $unused_a (param i32) (result i32)
          local.get 0
          i32.const 100
          i32.mul
          i32.const 200
          i32.add)
        (func $unused_b (param i32) (result i32)
          local.get 0
          call $unused_a
          i32.const 50
          i32.sub)
        (func $square (param $x i32) (result i32)
          nop
          local.get $x
          i32.const 0
          i32.add
          local.get $x
          i32.const 1
          i32.mul
          i32.mul)
        (func (export "compute") (param $n i32) (result i32)
          i32.const 12345
          drop
          local.get $n
          call $square
          i32.const 2
          i32.const 3
          i32.add
          i32.const 4
          i32.mul
          i32.add))
      WAT

    raw_mod = parse_wat(wat)
    raw_mod.custom_sections << Awsm::AST::CustomSection.new("name", Bytes[0, 5, 4, 0x74, 0x65, 0x73, 0x74]) # module name "test"
    raw_mod.custom_sections << Awsm::AST::CustomSection.new(".debug_line", Bytes.new(128, 0x42_u8))
    raw_mod.custom_sections << Awsm::AST::CustomSection.new("custom_meta", Bytes.new(32, 0x43_u8))
    raw_bytes = Awsm::Binary::Encoder.encode(raw_mod)

    expected = instantiate(raw_mod).call("compute", [Awsm::Runtime::Value.i32(7)])
    expected[0].as_i32.should eq(69) # 7*7 + (2+3)*4 = 49 + 20 = 69

    sizes = {} of Awsm::Opt::OptLevel => Int32

    [
      Awsm::Opt::OptLevel::O1,
      Awsm::Opt::OptLevel::O2,
      Awsm::Opt::OptLevel::Os,
      Awsm::Opt::OptLevel::Oz,
    ].each do |level|
      opt_bytes = Awsm::Opt.optimize_bytes(raw_bytes, level)
      sizes[level] = opt_bytes.size

      decoded = Awsm::Binary::Parser.parse(opt_bytes)
      Awsm::Validation::Validator.validate(decoded)
      actual = instantiate(decoded).call("compute", [Awsm::Runtime::Value.i32(7)])
      actual.should eq(expected)
    end

    # Size monotonically shrinks: raw > O1 > O2 > Os > Oz
    raw_bytes.size.should be > sizes[Awsm::Opt::OptLevel::O1]
    sizes[Awsm::Opt::OptLevel::O1].should be > sizes[Awsm::Opt::OptLevel::O2]
    sizes[Awsm::Opt::OptLevel::O2].should be > sizes[Awsm::Opt::OptLevel::Os]
    sizes[Awsm::Opt::OptLevel::Os].should be > sizes[Awsm::Opt::OptLevel::Oz]
  end

  it "reaches fixed point across multiple iterations when peephole exposes new constant folding" do
    wat = <<-WAT
      (module
        (func (export "cascade") (result i32)
          i32.const 10
          i32.const 0
          i32.add
          i32.const 99
          drop
          i32.const 32
          i32.add))
      WAT

    mod = parse_wat(wat)
    stats = Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel::O1)
    stats.changed?.should be_true
    stats.iterations.should be >= 2
    mod.functions[0].body.size.should eq(1)
    mod.functions[0].body[0].as(Awsm::AST::I32ConstInstruction).value.should eq(42)
  end

  it "stops at a limit on work" do
    source = "(module (func (export \"f\") #{"i32.const 1 drop " * 20_000}))"
    limit = Awsm::WorkLimit.new
    limit.apply { Awsm::Opt.optimize(Awsm::Text::Parser.parse(source)) }
    parsed = Awsm::Text::Parser.parse(source)
    expect_raises(Awsm::Error::WorkLimitExceeded) do
      Awsm::WorkLimit.new(30_000_u64).apply { Awsm::Opt.optimize(parsed, validate: false) }
    end
    limit.used.should be > 80_000
  end
end
