require "./spec_helper"

private def dce(wat : String) : Awsm::AST::Module
  mod = parse_wat(wat)
  Awsm::Opt::DeadCodeEliminationPass.new.run(mod)
  Awsm::Validation::Validator.validate(mod)
  # Whatever was missed in the AST shows up as a dangling index in the binary.
  decoded = Awsm::Binary::Parser.parse(Awsm::Binary::Encoder.encode(mod))
  Awsm::Validation::Validator.validate(decoded)
  decoded
end

describe "Awsm::Opt::DeadCodeEliminationPass, in every index space" do
  it "removes whole recursion groups and renumbers the types that stay" do
    mod = dce(<<-WAT)
      (module
        (type $dead (func (param f64)))
        (rec (type $dead_a (struct (field (ref null $dead_b)))) (type $dead_b (struct)))
        (rec (type $node (struct (field (ref null $leaf)))) (type $leaf (array i8)))
        (type $sub (sub (struct)))
        (type $f (func (result (ref null $node))))
        (func (export "f") (type $f)
          (struct.new $node (array.new_fixed $leaf 0))))
      WAT
    mod.types.size.should eq(3)
    mod.types.groups.map(&.size).should eq([2, 1])
    mod.types.func_type(mod.functions[0].type_idx).results[0].ref_type.not_nil!.heap_type.type_index.should eq(0)
  end

  it "keeps a supertype and every member of a live group" do
    mod = dce(<<-WAT)
      (module
        (type $unused (struct (field i64)))
        (type $base (sub (struct (field i32))))
        (rec (type $derived (sub $base (struct (field i32) (field i32)))) (type $sibling (struct)))
        (func (export "f") (drop (struct.new_default $derived))))
      WAT
    mod.types.groups.map(&.size).should eq([1, 2, 1])
    mod.types[1].super_types.should eq([0_u32])
  end

  it "removes unused tables, memories, tags and globals, and renumbers uses of the others" do
    mod = dce(<<-WAT)
      (module
        (memory $m0 1) (memory $m1 2) (memory $m2 3)
        (table $t0 1 funcref) (table $t1 2 funcref)
        (tag $e0) (tag $e1 (param i32))
        (global $g0 i32 (i32.const 0)) (global $g1 i32 (i32.const 1))
        (func (export "f") (param i32)
          (block $h (result i32)
            (try_table (catch $e1 $h) (throw $e1 (global.get $g1)))
            unreachable)
          (memory.copy $m2 $m1 (i32.const 0) (i32.const 0) (i32.const 0))
          (drop (table.size $t1))
          drop))
      WAT
    mod.memories.map(&.limits.min).should eq([2, 3])
    mod.tables.size.should eq(1)
    mod.tags.size.should eq(1)
    mod.globals.size.should eq(1)
    copy = mod.functions[0].body.compact_map(&.as?(Awsm::AST::MemoryCopyInstruction)).first
    {copy.dest_mem, copy.src_mem}.should eq({1, 0})
  end

  it "keeps active segments and what they write to, and removes unused passive ones" do
    mod = dce(<<-WAT)
      (module
        (memory $m0 1) (memory $m1 1)
        (data $unused "a") (data (memory $m1) (i32.const 0) "b") (data $used "c")
        (table $t0 1 funcref) (table $t1 1 funcref)
        (func $callee)
        (elem $unused_elem func $callee) (elem (table $t1) (i32.const 0) func $callee)
        (func (export "f") (memory.init $m1 $used (i32.const 0) (i32.const 0) (i32.const 1)) (data.drop $used)))
      WAT
    mod.data.map { |data| String.new(data.init) }.should eq(["b", "c"])
    mod.memories.size.should eq(1)
    mod.tables.size.should eq(1)
    mod.elements.size.should eq(1)
    mod.functions.size.should eq(2)
  end

  it "keeps a function declared when the segment that declared it goes" do
    mod = dce(<<-WAT)
      (module
        (func $target) (func $other)
        (elem $passive func $other $target)
        (func (export "f") (result funcref) (ref.func $target)))
      WAT
    mod.functions.size.should eq(2)
    mod.elements.size.should eq(1)
    mod.elements[0].mode.declarative?.should be_true
    mod.elements[0].init.size.should eq(1)
  end

  it "keeps imports even if nothing uses them" do
    mod = dce(%((module (import "a" "f" (func)) (import "a" "m" (memory 1)) (import "a" "t" (tag)) (func))))
    mod.imports.size.should eq(3)
    mod.functions.should be_empty
  end
end

private def names(entries : Array({Int32, String})) : Bytes
  io = IO::Memory.new
  io.write_byte(entries.size.to_u8)
  entries.each { |(index, name)| io.write_byte(index.to_u8); io.write_byte(name.bytesize.to_u8); io << name }
  io.to_slice
end

private def subsection(id : Int32, contents : Bytes) : Bytes
  Bytes[id, contents.size] + contents
end

describe "custom sections of an optimized module" do
  wat = <<-WAT
    (module
      (func (result i32) i32.const 1)
      (func (export "f") (result i32) i32.const 1 i32.const 2 i32.add))
    WAT

  it "renames functions, locals and labels along with their indices" do
    mod = parse_wat(wat)
    mod.custom_sections.clear
    nested = Bytes[2, 0] + names([{0, "gone"}]) + Bytes[1] + names([{0, "kept"}])
    data = subsection(0, Bytes[1, 'm'.ord]) + subsection(1, names([{0, "dead"}, {1, "live"}])) +
           subsection(2, nested) + subsection(3, nested) + subsection(99, Bytes[7])
    mod.custom_sections << Awsm::AST::CustomSection.new("name", data)
    Awsm::Opt::DeadCodeEliminationPass.new.run(mod)

    kept = Bytes[1, 0] + names([{0, "kept"}])
    mod.custom_sections[0].data.should eq(
      subsection(0, Bytes[1, 'm'.ord]) + subsection(1, names([{0, "live"}])) +
      subsection(2, kept) + subsection(3, kept) + subsection(99, Bytes[7]))
  end

  it "drops a malformed name section instead of failing" do
    [Bytes[1], Bytes[1, 200, 1], Bytes[1, 2, 255, 255], Bytes[1, 5, 255, 255, 255, 255, 15], Bytes[1, 1, 128]].each do |data|
      mod = parse_wat(wat)
      mod.custom_sections.clear
      mod.custom_sections << Awsm::AST::CustomSection.new("name", data)
      Awsm::Opt::DeadCodeEliminationPass.new.run(mod)
      mod.custom_sections.should be_empty
    end
  end

  it "drops what addresses code by offset once code changed, and only then" do
    sections = [".debug_line", "sourceMappingURL", "metadata.code.branch_hint", "producers"]
    mod = parse_wat(wat)
    mod.custom_sections.clear
    sections.each { |name| mod.custom_sections << Awsm::AST::CustomSection.new(name, Bytes[0]) }
    unchanged = parse_wat(%((module (func (export "f")))))
    unchanged.custom_sections.replace(mod.custom_sections)

    Awsm::Opt.optimize(mod, :o1)
    mod.custom_sections.map(&.name).should eq(["producers"])
    Awsm::Opt.optimize(unchanged, :o2)
    unchanged.custom_sections.map(&.name).should eq(sections)
  end

  it "refuses relocatable object files" do
    {"linking", "reloc.CODE"}.each do |name|
      mod = parse_wat(wat)
      mod.custom_sections << Awsm::AST::CustomSection.new(name, Bytes[2])
      expect_raises(Awsm::Opt::Error, /linked/) { Awsm::Opt.optimize(mod) }
    end
  end

  it "returns the original bytes if there is nothing to optimize" do
    # A size with a redundant byte, which encoding again would shorten.
    bytes = Bytes[0, 0x61, 0x73, 0x6d, 1, 0, 0, 0, 0, 0x83, 0, 1, 'x'.ord, 7]
    Awsm::Opt.optimize_bytes(bytes, :o2).should eq(bytes)
  end
end
