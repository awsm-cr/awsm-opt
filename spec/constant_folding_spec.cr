require "./spec_helper"

describe Awsm::Opt::ConstantFoldingPass do
  it "folds chained i32 arithmetic, bitwise, shift, and comparison operations" do
    wat = <<-WAT
      (module
        (func (export "calc") (result i32)
          i32.const 10
          i32.const 20
          i32.add
          i32.const 3
          i32.mul
          i32.const 15
          i32.sub
          i32.const 5
          i32.div_s)
        (func (export "bits") (result i32)
          i32.const 255
          i32.const 15
          i32.and
          i32.const 4
          i32.shl
          i32.const 5
          i32.or)
        (func (export "cmp") (result i32)
          i32.const 42
          i32.const 100
          i32.lt_s)
        (func (export "neg_div_rem") (result i32)
          i32.const -7
          i32.const 2
          i32.div_s
          i32.const -7
          i32.const 2
          i32.rem_s
          i32.add))
      WAT

    mod = parse_wat(wat)
    pass = Awsm::Opt::ConstantFoldingPass.new
    result = pass.run(mod)

    result.changed?.should be_true
    result.changes.should be > 0

    # Each function should now be folded down to a single i32.const
    mod.functions.each do |fn|
      fn.body.size.should eq(1)
      fn.body[0].should be_a(Awsm::AST::I32ConstInstruction)
    end

    assert_equivalent(wat, "calc", level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "bits", level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "cmp", level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "neg_div_rem", level: Awsm::Opt::OptLevel::O1)
  end

  it "folds i64, f32, f64, and unary operations" do
    wat = <<-WAT
      (module
        (func (export "i64_math") (result i64)
          i64.const 1000000
          i64.const 2000000
          i64.mul
          i64.const 500
          i64.add)
        (func (export "f32_math") (result f32)
          f32.const -4.0
          f32.abs
          f32.sqrt
          f32.const 1.5
          f32.add)
        (func (export "f64_math") (result f64)
          f64.const 2.5
          f64.const 4.0
          f64.mul
          f64.neg)
        (func (export "unary") (result i32)
          i32.const 0
          i32.eqz
          i32.const 7
          i32.popcnt
          i32.add))
      WAT

    mod = assert_equivalent(wat, "i64_math", level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "f32_math", level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "f64_math", level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "unary", level: Awsm::Opt::OptLevel::O1)

    mod.functions[0].body.size.should eq(1)
    mod.functions[1].body.size.should eq(1)
    mod.functions[2].body.size.should eq(1)
    mod.functions[3].body.size.should eq(1)
  end

  it "never folds trapping division or remainder by zero or INT_MIN / -1" do
    wat = <<-WAT
      (module
        (func (export "div_zero") (result i32)
          i32.const 10
          i32.const 0
          i32.div_s)
        (func (export "rem_zero") (result i32)
          i32.const 10
          i32.const 0
          i32.rem_u)
        (func (export "div_overflow") (result i32)
          i32.const -2147483648
          i32.const -1
          i32.div_s)
        (func (export "div64_zero") (result i64)
          i64.const 10
          i64.const 0
          i64.div_u))
      WAT

    mod = parse_wat(wat)
    result = Awsm::Opt::ConstantFoldingPass.new.run(mod)
    result.changed?.should be_false
    result.changes.should eq(0)

    # Verify they still trap at runtime after optimization
    Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel::O2)
    inst = instantiate(mod)
    expect_raises(Awsm::Error::Base) { inst.call("div_zero", [] of Awsm::Runtime::Value) }
    expect_raises(Awsm::Error::Base) { inst.call("rem_zero", [] of Awsm::Runtime::Value) }
    expect_raises(Awsm::Error::Base) { inst.call("div_overflow", [] of Awsm::Runtime::Value) }
    expect_raises(Awsm::Error::Base) { inst.call("div64_zero", [] of Awsm::Runtime::Value) }
  end

  it "folds constants inside nested blocks and if/else branches" do
    wat = <<-WAT
      (module
        (func (export "choose") (param $c i32) (result i32)
          local.get $c
          if (result i32)
            i32.const 6
            i32.const 7
            i32.mul
          else
            i32.const 100
            i32.const 1
            i32.sub
          end))
      WAT

    mod = assert_equivalent(wat, "choose", [Awsm::Runtime::Value.i32(1)], level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "choose", [Awsm::Runtime::Value.i32(0)], level: Awsm::Opt::OptLevel::O1)

    if_inst = mod.functions[0].body[1].as(Awsm::AST::IfInstruction)
    if_inst.then_body.size.should eq(1)
    if_inst.else_body.size.should eq(1)
  end
end

describe "Awsm::Opt::ConstantFoldingPass, on edge cases" do
  it "demotes an f64 out of range to infinity" do
    mod = parse_wat(%((module (func (export "f") (result f32) (f32.demote_f64 (f64.const 1e300))))))
    Awsm::Opt::ConstantFoldingPass.new.run(mod).changes.should eq(1)
    mod.functions[0].body[0].as(Awsm::AST::F32ConstInstruction).value.should eq(Float32::INFINITY)
  end

  it "folds inside try_table" do
    mod = parse_wat(%((module (func (result i32) (try_table (result i32) (i32.add (i32.const 1) (i32.const 2)))))))
    Awsm::Opt::ConstantFoldingPass.new.run(mod).changes.should eq(1)
    mod.functions[0].body[0].as(Awsm::AST::TryTableInstruction).body.size.should eq(1)
  end
end
