require "./spec_helper"

private def optimize(source : String, level = Awsm::Opt::OptLevel::Oz) : Awsm::AST::Module
  mod = parse_wat("(module #{source})")
  Awsm::Opt.optimize(mod, level, shared_everything: true)
  mod
end

describe "Shared everything" do
  it "accepts the proposal only if told to" do
    source = %[(module (type (shared (func))) (global (export "g") (shared i32) (i32.const 1)))]
    expect_raises(Awsm::Error::ValidationError, "shared-everything-threads") { Awsm::Opt.optimize(parse_wat(source)) }
    expect_raises(Awsm::Error::ValidationError, "shared-everything-threads") { Awsm::Opt::GasMeteringPass.new.run(parse_wat(source)) }
    pipeline = Awsm::Opt::PassPipeline.for_level(Awsm::Opt::OptLevel::O2, shared_everything: true)
    pipeline.shared_everything?.should be_true
    pipeline.run(parse_wat(source)).changed?.should be_true
    bytes = Awsm::Binary::Encoder.encode(parse_wat(source))
    Awsm::Opt.optimize_bytes(bytes, shared_everything: true).size.should be < bytes.size
    Awsm::Opt::GasMeteringPass.new(shared_everything: true).shared_everything?.should be_true
  end

  it "renumbers what atomic instructions use, and keeps everything shared" do
    mod = optimize(<<-WAT)
      (type $dead (struct (field i64)))
      (type $f (shared (func)))
      (type $s (shared (struct (field i32) (field (mut i32)))))
      (type $a (sub (shared (array (mut (ref null (shared eq)))))))
      (global $unused i32 (i32.const 0))
      (global $g (shared mut i32) (i32.const 0))
      (table $none 1 funcref)
      (table $t shared 1 (ref null (shared eq)))
      (memory $m 1 1 shared)
      (elem $e (shared (ref null (shared eq))) (ref.null (shared eq)))
      (data $d shared "a")
      (func (export "f") (type $f) (local (ref null (shared any)))
        pause
        (global.atomic.set acqrel $g (i32.const 1))
        (table.atomic.set seqcst $t (i32.const 0) (ref.null (shared none)))
        (struct.atomic.set seqcst $s 1 (struct.new_default $s) (i32.const 0))
        (array.atomic.set acqrel $a (array.new_default $a (i32.const 1)) (i32.const 0) (ref.null (shared none)))
        (table.init $t $e (i32.const 0) (i32.const 0) (i32.const 0))
        (memory.init $m $d (i32.const 0) (i32.const 0) (i32.const 0)))
      WAT
    mod.types.map(&.shared?).should eq [true, true, true]
    mod.globals.map(&.global_type.shared?).should eq [true]
    mod.tables.map(&.table_type.shared?).should eq [true]
    {mod.elements.first.shared?, mod.data.first.shared?}.should eq({true, true})
    atomics = mod.functions.first.body.compact_map do |instruction|
      case instruction
      when Awsm::AST::AtomicPauseInstruction  then instruction.name
      when Awsm::AST::AtomicObjectInstruction then "#{instruction.name} #{instruction.ordering} #{instruction.index} #{instruction.field_idx}"
      end
    end
    atomics.should eq ["pause", "global.atomic.set AcqRel 0 0", "table.atomic.set SeqCst 0 0", "struct.atomic.set SeqCst 1 1", "array.atomic.set AcqRel 2 0"]
  end

  it "declares shared functions apart from others" do
    mod = optimize(<<-WAT)
      (type $f (shared (func)))
      (global $a (ref $f) (ref.func $shared)) (global $b funcref (ref.func $other))
      (func $shared (type $f)) (func $other)
      (func (export "f") (drop (ref.is_null (ref.func $shared))) (drop (ref.is_null (ref.func $other)))
        (call_ref $f (ref.func $shared)))
      WAT
    mod.elements.map(&.shared?).sort_by { |shared| shared ? 1 : 0 }.last.should be_true
  end

  it "charges threads by a shared counter that they subtract from atomically" do
    mod = parse_wat(<<-WAT)
      (module (type $f (shared (func (param i64))))
        (table $t shared i64 1 (ref null (shared eq)))
        (func (export "f") (type $f) (table.fill $t (i64.const 0) (ref.null (shared eq)) (local.get 0))))
      WAT
    Awsm::Opt::GasMeteringPass.new(shared_everything: true).run(mod)
    Awsm::Validation::Validator.validate(mod, shared_everything: true)
    mod.globals.last.global_type.shared?.should be_true
    body = mod.functions.first.body
    body.count { |instruction| instruction.is_a?(Awsm::AST::AtomicObjectInstruction) }.should eq 2
    body.none? { |instruction| instruction.is_a?(Awsm::AST::VarInstruction) && instruction.opcode.global_set? }.should be_true
    # A counter of its own cannot be had from the host unless that is shared too.
    mod = parse_wat(%[(module (type $f (shared (func))) (func (type $f)))])
    Awsm::Opt::GasMeteringPass.imported("env", "gas", shared_everything: true).run(mod)
    mod.imports.first.descriptor.as(Awsm::AST::Import::GlobalImport).global_type.shared?.should be_true
  end
end
