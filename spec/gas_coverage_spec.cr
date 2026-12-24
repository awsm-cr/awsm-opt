require "./spec_helper"

private def charges(body : Awsm::AST::Expression) : Array(Int64)
  body.each_cons_pair.compact_map do |a, b|
    b.as(Awsm::AST::I64ConstInstruction).value if a.is_a?(Awsm::AST::VarInstruction) && a.opcode.global_get? && b.is_a?(Awsm::AST::I64ConstInstruction) && b.value != 0
  end.to_a
end

describe Awsm::Opt::GasMeteringPass do
  it "charges a run of instructions before it starts, and again after anything that may leave it" do
    mod = parse_wat(%((module (import "a" "f" (func)) (func (nop) (nop) (call 0) (nop)))))
    Awsm::Opt::GasMeteringPass.new.run(mod)
    # Function entry 1, two nops and a call at 5, then the last nop.
    charges(mod.functions[0].body).should eq([8, 1])
  end

  it "charges bulk instructions for the amount of data, in the index type of each memory" do
    mod = parse_wat(<<-WAT)
      (module (memory $a i64 1) (memory $b 1)
        (func (param i32)
          (memory.fill $a (i64.const 0) (i32.const 0) (i64.const 9))
          (memory.copy $a $b (i64.const 0) (i32.const 0) (i32.const 9))
          (memory.fill $b (i32.const 0) (i32.const 0) (i32.const 9))))
      WAT
    Awsm::Opt::GasMeteringPass.new.run(mod)
    Awsm::Validation::Validator.validate(mod)
    mod.functions[0].locals.should eq([Awsm::Types::ValueType::I64, Awsm::Types::ValueType::I32])
    mod.functions[0].body.count { |inst| inst.opcode.i64_div_u? }.should eq(3)
  end

  it "inserts an imported counter before the module's own globals" do
    mod = parse_wat(<<-WAT)
      (module (import "a" "g" (global i32)) (global $own (mut i32) (i32.const 1))
        (export "own" (global $own))
        (func (global.set $own (global.get 0))))
      WAT
    Awsm::Opt::GasMeteringPass.imported("host", "gas").run(mod)
    Awsm::Validation::Validator.validate(mod)
    mod.imports.map(&.name).should eq(["g", "gas"])
    mod.exports[0].index.should eq(2)
    set = mod.functions[0].body.last.as(Awsm::AST::VarInstruction)
    {set.opcode.global_set?, set.index}.should eq({true, 2})
  end

  it "refuses to take an export name that is in use" do
    mod = parse_wat(%((module (func (export "__gas")))))
    expect_raises(Awsm::Opt::Error, /__gas/) { Awsm::Opt::GasMeteringPass.new.run(mod) }
    Awsm::Opt::GasMeteringPass.new(export_name: nil).run(mod).changed?.should be_true
    mod.exports.size.should eq(1)
  end
end

describe Awsm::Opt::CostModel do
  it "prices instructions by kind" do
    costs = Awsm::Opt::CostModel.new(default_cost: 2, call_cost: 7, memory_cost: 4, control_cost: 3, bulk_unit: 10)
    costs.cost_for(Awsm::AST::I32ConstInstruction.new(1)).should eq(2)
    costs.cost_for(Awsm::AST::CallInstruction.new(0)).should eq(7)
    costs.cost_for(Awsm::AST::MemoryFillInstruction.new(0)).should eq(4)
    costs.cost_for(Awsm::AST::BlockInstruction.new(Awsm::AST::Opcode::Block, Awsm::AST::BlockType.empty, Awsm::AST::Expression.new)).should eq(3)
    costs.cost_for(Awsm::AST::GcArrayNewFixedInstruction.new(0, 100)).should eq(12)
  end

  it "rejects prices that would let code run for free or overflow" do
    expect_raises(Awsm::Opt::Error) { Awsm::Opt::CostModel.new(call_cost: -1) }
    expect_raises(Awsm::Opt::Error) { Awsm::Opt::CostModel.new(memory_cost: Awsm::Opt::CostModel::MAX_COST + 1) }
    expect_raises(Awsm::Opt::Error) { Awsm::Opt::CostModel.new(loop_cost: 0) }
    expect_raises(Awsm::Opt::Error) { Awsm::Opt::CostModel.new(bulk_unit: 1) }
  end
end
