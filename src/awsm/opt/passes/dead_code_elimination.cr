module Awsm::Opt
  # Removes everything a module defines but never uses: functions, tables,
  # memories, tags, globals, segments and types.
  #
  # What counts as used starts from the exports, the start function and the
  # active segments, which write to tables and memories during instantiation.
  # Imports always stay, since removing one would let a module instantiate
  # where it did not before.
  #
  # Types are removed by whole recursion groups, because a type's identity
  # depends on its group.
  #
  # ```
  # Awsm::Opt::DeadCodeEliminationPass.new.run(mod).changes # => number of definitions removed
  # ```
  class DeadCodeEliminationPass < Pass
    def name : String
      "dead-code-elimination"
    end

    def run(mod : AST::Module) : PassResult
      live = Liveness.new(mod)
      renumbering = Renumbering.new

      declarations = prune_declarations(mod, live)
      removed = sweep_types(mod, live, renumbering)
      removed += sweep(renumbering, :function, mod.import_func_count, mod.functions) { |index| live.include?(:function, index) }
      removed += sweep(renumbering, :table, mod.import_table_count, mod.tables) { |index| live.include?(:table, index) }
      removed += sweep(renumbering, :memory, mod.import_memory_count, mod.memories) { |index| live.include?(:memory, index) }
      removed += sweep(renumbering, :tag, mod.import_tag_count, mod.tags) { |index| live.include?(:tag, index) }
      removed += sweep(renumbering, :global, mod.import_global_count, mod.globals) { |index| live.include?(:global, index) }
      removed += sweep(renumbering, :data, 0_u32, mod.data) { |index| live.include?(:data, index) }
      removed += sweep(renumbering, :element, 0_u32, mod.elements) do |index|
        live.include?(:element, index) || declarations.includes?(index)
      end
      return PassResult.unchanged(name) if removed == 0

      renumbering.apply(mod)
      PassResult.new(name, true, removed)
    end

    # Removes the definitions the block rejects and records where the others
    # go. Returns how many were removed.
    private def sweep(renumbering : Renumbering, space : IndexSpace, imports : UInt32, definitions : Array, & : UInt32 -> Bool) : Int32
      total = imports + definitions.size
      map = Array(UInt32?).new(total)
      kept = 0_u32
      total.times do |index|
        if index < imports || yield index.to_u32
          map << kept
          kept += 1
        else
          map << nil
        end
      end
      return 0 if kept == total
      index = imports
      definitions.reject! { map[index].nil?.tap { index += 1 } }
      renumbering.map(space, map)
      (total - kept).to_i
    end

    private def sweep_types(mod : AST::Module, live : Liveness, renumbering : Renumbering) : Int32
      map = Array(UInt32?).new(mod.types.size, nil)
      kept = 0_u32
      groups = [] of Array(Types::SubType)
      mod.types.groups.each do |group|
        # The members of a group are live together.
        next unless group.any? && live.include?(:type, group.begin.to_u32)
        group.each do |index|
          map[index] = kept
          kept += 1
        end
        groups << group.map { |index| mod.types[index] }
      end
      removed = mod.types.size - kept.to_i
      if removed > 0
        mod.types.clear
        groups.each { |group| mod.types.add_group(group) }
        renumbering.map(:type, map)
      end
      removed
    end

    # Reduces declarative segments to what live code still needs, and returns
    # the indices of those that must stay. Adds one if the only declaration of
    # a function is about to be removed.
    private def prune_declarations(mod : AST::Module, live : Liveness) : Set(UInt32)
      missing = live.referenced - live.declared
      kept = Set(UInt32).new
      mod.elements.each_with_index do |element, i|
        next if !element.mode.declarative? || live.include?(:element, i.to_u32)
        needed = element.init.select { |init| (inst = init.first?).is_a?(AST::RefFuncInstruction) && missing.delete(inst.func_idx) }
        next if needed.empty?
        mod.elements[i] = AST::Element.declarative(element.elem_type, needed, element.shared?)
        kept << i.to_u32
      end
      return kept if missing.empty?
      # No reference type covers both shared and other functions.
      types = AST::IndexSpaces.new(mod).functions
      missing.to_a.sort!.group_by { |function| mod.types[types[function]].shared? }.each do |shared, functions|
        init = functions.map { |function| [AST::RefFuncInstruction.new(function)] of AST::Instruction }
        kept << mod.elements.size.to_u32
        type = shared ? Types::ValueType.ref(Types::AbstractHeapType::Func, sharedness: :shared) : Types::ValueType::FuncRef
        mod.elements << AST::Element.declarative(type, init, shared)
      end
      kept
    end
  end
end
