require "./spec_helper"

describe Awsm::Opt::PeepholePass do
  it "removes nops and algebraic identities" do
    wat = <<-WAT
      (module
        (func (export "identities") (param $x i32) (result i32)
          nop
          local.get $x
          i32.const 0
          i32.add
          nop
          i32.const 0
          i32.sub
          i32.const 0
          i32.or
          i32.const 0
          i32.xor
          i32.const 1
          i32.mul
          i32.const 0
          i32.shl
          i32.const 0
          i32.shr_s
          i32.const -1
          i32.and))
      WAT

    mod = assert_equivalent(wat, "identities", [Awsm::Runtime::Value.i32(12345)], level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "identities", [Awsm::Runtime::Value.i32(-99)], level: Awsm::Opt::OptLevel::O1)

    # Everything collapses down to just `local.get 0`
    mod.functions[0].body.size.should eq(1)
    mod.functions[0].body[0].opcode.should eq(Awsm::AST::Opcode::LocalGet)
  end

  it "removes const; drop and fuses local.set; local.get into local.tee" do
    wat = <<-WAT
      (module
        (func (export "tee_and_drop") (param $x i32) (result i32)
          i32.const 999
          drop
          local.get $x
          i32.const 5
          i32.add
          local.set $x
          local.get $x))
      WAT

    mod = assert_equivalent(wat, "tee_and_drop", [Awsm::Runtime::Value.i32(37)], level: Awsm::Opt::OptLevel::O1)
    opcodes = mod.functions[0].body.map(&.opcode)
    opcodes.should_not contain(Awsm::AST::Opcode::Drop)
    opcodes.should contain(Awsm::AST::Opcode::LocalTee)
  end

  it "eliminates double float negation, redundant reinterpret, and double eqz before br_if/if" do
    wat = <<-WAT
      (module
        (func (export "dbl_neg") (param $x f64) (result f64)
          local.get $x
          f64.neg
          f64.neg
          i64.reinterpret_f64
          f64.reinterpret_i64)
        (func (export "dbl_eqz") (param $c i32) (result i32)
          local.get $c
          i32.eqz
          i32.eqz
          if (result i32)
            i32.const 10
          else
            i32.const 20
          end)
        (func (export "br_eqz") (param $c i32) (result i32)
          block $b
            local.get $c
            i32.eqz
            i32.eqz
            br_if $b
            i32.const 1
            return
          end
          i32.const 2))
      WAT

    mod = assert_equivalent(wat, "dbl_neg", [Awsm::Runtime::Value.f64(3.25)], level: Awsm::Opt::OptLevel::O1)
    mod.functions[0].body.size.should eq(1)

    assert_equivalent(wat, "dbl_eqz", [Awsm::Runtime::Value.i32(0)], level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "dbl_eqz", [Awsm::Runtime::Value.i32(7)], level: Awsm::Opt::OptLevel::O1)
    mod.functions[1].body.map(&.opcode).should_not contain(Awsm::AST::Opcode::I32Eqz)

    assert_equivalent(wat, "br_eqz", [Awsm::Runtime::Value.i32(0)], level: Awsm::Opt::OptLevel::O1)
    assert_equivalent(wat, "br_eqz", [Awsm::Runtime::Value.i32(1)], level: Awsm::Opt::OptLevel::O1)
    blk = mod.functions[2].body[0].as(Awsm::AST::BlockInstruction)
    blk.body.map(&.opcode).should_not contain(Awsm::AST::Opcode::I32Eqz)
  end

  it "trims unreachable dead tail instructions inside blocks" do
    wat = <<-WAT
      (module
        (func (export "dead_tail") (param $c i32) (result i32)
          local.get $c
          if (result i32)
            i32.const 42
            return
            i32.const 1
            i32.const 2
            i32.add
            drop
            i32.const 0
          else
            unreachable
            i32.const 100
            i32.const 200
            i32.add
          end))
      WAT

    mod = assert_equivalent(wat, "dead_tail", [Awsm::Runtime::Value.i32(1)], level: Awsm::Opt::OptLevel::O1)
    if_inst = mod.functions[0].body[1].as(Awsm::AST::IfInstruction)
    # Then branch trimmed to [i32.const 42, return]
    if_inst.then_body.size.should eq(2)
    # Else branch trimmed to [unreachable]
    if_inst.else_body.size.should eq(1)
    if_inst.else_body[0].opcode.should eq(Awsm::AST::Opcode::Unreachable)
  end
end
