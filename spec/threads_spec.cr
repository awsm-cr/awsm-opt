require "./spec_helper"

private def atomics(mod : Awsm::AST::Module) : Array(String)
  mod.functions.flat_map(&.body).compact_map do |instruction|
    case instruction
    when Awsm::AST::AtomicMemInstruction   then "#{instruction.name} #{instruction.memarg.mem_idx} #{instruction.memarg.offset}"
    when Awsm::AST::AtomicFenceInstruction then instruction.name
    end
  end
end

# Every atomic instruction with operands that invite optimization, and a result
# that nobody uses. `pause` and `publish` are not part of the threads proposal.
private OPCODES    = Awsm::AST::AtomicOpcode.values.reject { |opcode| opcode.pause? || opcode.publish? }
private EVERYTHING = OPCODES.join('\n') do |opcode|
  value = "(#{opcode.value_type}.const 0)"
  code = case opcode.operation
         in .fence?, .pause?, .publish? then ""
         in .load?                      then "(i32.const 0)"
         in .store?                     then "(i32.const 0) #{value}"
         in .wait?                      then "(i32.const 0) #{value} (i64.const 0)"
         in .cmpxchg?                   then "(i32.const 0) #{value} #{value}"
         in .notify?, .add?, .sub?, .and?, .or?, .xor?, .xchg?
           "(i32.const 0) #{value}"
         end
  "#{code} #{opcode.to_name} #{"drop" unless opcode.operation.fence? || opcode.operation.store?}"
end

describe "Threads" do
  it "keeps every atomic instruction, in order, at every level" do
    source = %[(module (memory 1 1 shared) (func (export "f") #{EVERYTHING}))]
    expected = atomics(parse_wat(source))
    expected.size.should eq OPCODES.size
    Awsm::Opt::OptLevel.each do |level|
      atomics(assert_equivalent(source, "f", level: level)).should eq expected
    end
  end

  it "does not move plain accesses across a fence" do
    mod = parse_wat(<<-WAT)
      (module (memory 1 1 shared)
        (func (export "f") (result i32)
          (i32.store (i32.const 0) (i32.const 1)) (atomic.fence) (nop) (i32.load (i32.const 4))))
      WAT
    Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel::Oz)
    names = mod.functions.first.body.map { |instruction| instruction.responds_to?(:name) ? instruction.name : instruction.opcode.to_name }
    names.should eq ["i32.const", "i32.const", "i32.store", "atomic.fence", "i32.const", "i32.load"]
  end

  it "renumbers the memories of atomic instructions, and keeps them shared" do
    mod = assert_equivalent(<<-WAT, "f")
      (module (memory $unused 1) (memory $used 1 1 shared)
        (func (export "f") (result i32)
          (i32.atomic.store $used offset=4 (i32.const 0) (i32.const 7))
          (i32.atomic.rmw.add $used offset=4 (i32.const 0) (i32.const 1))))
      WAT
    mod.memories.map(&.shared?).should eq [true]
    atomics(mod).should eq ["i32.atomic.store 0 4", "i32.atomic.rmw.add 0 4"]
  end

  it "charges for atomic accesses as for others" do
    model = Awsm::Opt::CostModel.new(default_cost: 1_i64, memory_cost: 9_i64)
    body = parse_wat("(module (memory 1 1 shared) (func atomic.fence (drop (i32.atomic.load (i32.const 0)))))").functions.first.body
    body.map { |instruction| model.cost_for(instruction) }.should eq [9, 1, 9, 1]
  end
end
