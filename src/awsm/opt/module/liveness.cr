module Awsm::Opt
  # :nodoc:
  #
  # Finds the definitions of a module that can influence its behaviour.
  class Liveness < IndexWalker
    # Functions that live code takes references to with `ref.func`.
    getter referenced = Set(UInt32).new

    # Functions mentioned by live definitions outside of code. Validation
    # allows `ref.func` in code only for these.
    getter declared = Set(UInt32).new

    @live : Array(Set(UInt32))
    @pending = [] of {IndexSpace, UInt32}
    @in_code = false
    @group_of : Array(Range(Int32, Int32))
    @visited_groups = Set(Int32).new

    def initialize(@mod : AST::Module)
      @live = Array.new(IndexSpace.values.size) { Set(UInt32).new }
      @group_of = @mod.types.groups.flat_map { |group| Array.new(group.size, group) }
      mark_roots
      while entry = @pending.pop?
        visit(*entry)
      end
    end

    def include?(space : IndexSpace, index : UInt32) : Bool
      @live[space.value].includes?(index)
    end

    # Marks *index* as used, for `IndexWalker`.
    def index(space : IndexSpace, index : UInt32) : UInt32
      @declared << index if space.function? && !@in_code
      @pending << {space, index} if @live[space.value].add?(index)
      index
    end

    def instruction(inst : AST::Instruction) : AST::Instruction
      @referenced << inst.func_idx if @in_code && inst.is_a?(AST::RefFuncInstruction)
      super
    end

    private def mark_roots : Nil
      @mod.imports.each { |import| import(import) }
      @mod.exports.each { |export| export(export) }
      @mod.start.try { |start| in_code { index(:function, start) } }
      @mod.data.each_with_index { |data, i| index(:data, i.to_u32) if data.mode.active? }
      @mod.elements.each_with_index do |element, i|
        index(:element, i.to_u32) if element.mode.active? || element.init.any? { |init| may_trap?(init) }
      end
      @mod.tables.each_with_index do |table, i|
        index(:table, @mod.import_table_count + i) if table.init.try { |init| may_trap?(init) }
      end
      @mod.globals.each_with_index do |global, i|
        index(:global, @mod.import_global_count + i) if may_trap?(global.init)
      end
    end

    # Allocating an array can exhaust memory, which stops instantiation.
    private def may_trap?(init : AST::Expression) : Bool
      init.any? { |inst| inst.is_a?(AST::GcTypeInstruction) && (inst.gc_opcode.array_new? || inst.gc_opcode.array_new_default?) }
    end

    private def visit(space : IndexSpace, index : UInt32) : Nil
      case space
      in .type?     then visit_group(index)
      in .function? then defined(@mod.functions, index, @mod.import_func_count) { |function| in_code { function(function) } }
      in .table?    then defined(@mod.tables, index, @mod.import_table_count) { |table| table(table) }
      in .memory?   then nil
      in .tag?      then defined(@mod.tags, index, @mod.import_tag_count) { |tag| tag_type(tag) }
      in .global?   then defined(@mod.globals, index, @mod.import_global_count) { |global| global(global) }
      in .element?  then defined(@mod.elements, index, 0_u32) { |element| element(element) }
      in .data?     then defined(@mod.data, index, 0_u32) { |data| data(data) }
      end
    end

    # The members of a group are live together, and are visited along with the
    # first. Otherwise a large group would take quadratic time.
    private def visit_group(index : UInt32) : Nil
      return unless group = @group_of[index]?
      return unless @visited_groups.add?(group.begin)
      group.each do |i|
        index(:type, i.to_u32)
        sub_type(@mod.types[i])
      end
    end

    private def defined(definitions : Array, index : UInt32, imports : UInt32, &) : Nil
      return if index < imports
      definition = definitions[index - imports]?
      yield definition if definition
    end

    private def in_code(&) : Nil
      @in_code = true
      yield
    ensure
      @in_code = false
    end
  end
end
