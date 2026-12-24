require "./spec_helper"

describe Awsm::Opt::DeadCodeEliminationPass do
  it "removes unreachable defined functions and remaps calls, exports, start, and elem segments" do
    wat = <<-WAT
      (module
        (type (func (param i32) (result i32)))
        (table 2 funcref)
        (memory 1)

        ;; Dead functions (indices 0 and 1)
        (func (result i32)
          i32.const 111)
        (func (result i32)
          call 0
          i32.const 222
          i32.add)

        ;; Live helper (index 2) called by exported main
        (func (param i32) (result i32)
          local.get 0
          i32.const 2
          i32.mul
          i32.const 10
          i32.add)

        ;; Live via elem segment (index 3), called indirectly
        (func (param i32) (result i32)
          local.get 0
          i32.const 3
          i32.mul)

        ;; Live via start section (index 4)
        (func
          i32.const 0
          i32.const 7
          i32.store)

        ;; Dead function after live ones (index 5)
        (func (result i32)
          i32.const 333)

        ;; Exported entrypoint 1 (index 6): direct call + start memory write
        (func (param i32) (result i32)
          local.get 0
          call 2
          i32.const 0
          i32.load
          i32.add)

        ;; Exported entrypoint 2 (index 7): call_indirect via elem segment
        (func (param i32) (result i32)
          local.get 0
          i32.const 0
          call_indirect (type 0))

        (export "direct" (func 6))
        (export "indirect" (func 7))
        (elem (i32.const 0) 3)
        (start 4))
      WAT

    orig_mod = parse_wat(wat)
    orig_mod.functions.size.should eq(8)
    orig_inst = instantiate(orig_mod)
    expected_direct = orig_inst.call("direct", [Awsm::Runtime::Value.i32(5)])
    expected_indirect = orig_inst.call("indirect", [Awsm::Runtime::Value.i32(5)])
    # helper(5)=20 + mem[0]=7 => 27; via_table(5)=15
    expected_direct[0].as_i32.should eq(27)
    expected_indirect[0].as_i32.should eq(15)

    opt_mod = parse_wat(wat)
    res = Awsm::Opt::DeadCodeEliminationPass.new.run(opt_mod)
    res.changed?.should be_true
    res.changes.should eq(4) # three functions and the type only they had
    opt_mod.functions.size.should eq(5)
    opt_mod.start.should eq(2_u32)
    opt_mod.exports[0].index.should eq(3_u32)
    opt_mod.exports[1].index.should eq(4_u32)
    opt_mod.elements[0].init[0][0].as(Awsm::AST::RefFuncInstruction).func_idx.should eq(1_u32)

    Awsm::Validation::Validator.validate(opt_mod)

    opt_inst = instantiate(opt_mod)
    opt_inst.call("direct", [Awsm::Runtime::Value.i32(5)]).should eq(expected_direct)
    opt_inst.call("indirect", [Awsm::Runtime::Value.i32(5)]).should eq(expected_indirect)
  end

  it "never removes imported functions and remaps defined indices above import_func_count" do
    wat = <<-WAT
      (module
        (import "env" "ext" (func (param i32) (result i32)))
        ;; Dead defined functions (indices 1 and 2)
        (func (result i32) i32.const 10)
        (func (result i32) i32.const 20)
        ;; Live exported function calling imported func 0 (index 3 -> remapped to 1)
        (func (param i32) (result i32)
          local.get 0
          call 0)
        (export "call_ext" (func 3)))
      WAT

    linker = Awsm::Runtime::Linker.new
    i32 = [Awsm::Types::ValueType::I32]
    linker.define_host_function("env", "ext", Awsm::Types::FuncType.new(i32, i32)) do |_, args|
      [Awsm::Value.i32(args[0].as_i32 + 1)]
    end
    limits = Awsm::Runtime::ExecutionLimits.new(max_instructions: 100_000_u64)

    orig_mod = parse_wat(wat)
    expected = instantiate(orig_mod, linker, limits).call("call_ext", [Awsm::Runtime::Value.i32(41)])
    expected[0].as_i32.should eq(42)

    opt_mod = parse_wat(wat)
    res = Awsm::Opt::DeadCodeEliminationPass.new.run(opt_mod)
    res.changed?.should be_true
    res.changes.should eq(3) # two functions and the type only they had
    opt_mod.import_func_count.should eq(1_u32)
    opt_mod.functions.size.should eq(1)
    opt_mod.exports[0].index.should eq(1_u32)
    Awsm::Validation::Validator.validate(opt_mod)

    decoded = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(opt_mod))
    Awsm::Validation::Validator.validate(decoded)
    instantiate(decoded, linker, limits).call("call_ext", [Awsm::Runtime::Value.i32(41)]).should eq(expected)
  end

  it "preserves functions referenced via ref.func in globals" do
    wat = <<-WAT
      (module
        (func $dead (result i32) i32.const 1)
        (func $kept (result i32) i32.const 99)
        (global $fn_ref funcref (ref.func $kept))
        (func (export "has_ref") (result i32)
          global.get $fn_ref
          ref.is_null))
      WAT

    mod = parse_wat(wat)
    res = Awsm::Opt::DeadCodeEliminationPass.new.run(mod)
    res.changed?.should be_true
    res.changes.should eq(1)
    mod.functions.size.should eq(2)
    Awsm::Validation::Validator.validate(mod)

    # Verify the global's ref.func was remapped from index 1 -> index 0
    ref_inst = mod.globals[0].init[0].as(Awsm::AST::RefFuncInstruction)
    ref_inst.func_idx.should eq(0_u32)

    # Round-trip through binary format and validate again
    decoded = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(mod))
    Awsm::Validation::Validator.validate(decoded)
    decoded.globals[0].init[0].as(Awsm::AST::RefFuncInstruction).func_idx.should eq(0_u32)
  end
end
