module Awsm::Opt
  # Eliminates unreachable locally-defined functions and remaps all function indices.
  #
  # Computes the set of reachable functions starting from all module roots:
  # - Exported functions (`mod.exports`)
  # - The `start` function (`mod.start`)
  # - Functions referenced in element segments (`mod.elements`)
  # - Functions referenced via `ref.func` in globals, data offsets, or reachable code
  #
  # Reachability is propagated transitively through `call`, `return_call`, and
  # `ref.func` instructions. Imported functions are never removed. After dropping
  # unreachable defined functions, every remaining function index is accurately
  # remapped across exports, `start`, element segments, global/data initializers,
  # and all remaining function bodies.
  #
  # ```
  # pass = Awsm::Opt::DeadFunctionEliminationPass.new
  # result = pass.run(mod)
  # result.changes # => number of eliminated dead functions
  # ```
  class DeadFunctionEliminationPass < Pass
    # Returns `"dead-function-elimination"`.
    def name : String
      "dead-function-elimination"
    end

    # Removes unreachable defined functions from *mod* and remaps all function indices.
    #
    # - *mod* : The WebAssembly module AST to transform in-place.
    #
    # Returns a `PassResult` reporting the number of eliminated functions.
    def run(mod : Awsm::AST::Module) : PassResult
      return PassResult.unchanged(name) if mod.functions.empty?

      import_count = mod.import_func_count
      reachable = Set(UInt32).new
      worklist = [] of UInt32

      mark = ->(idx : UInt32) do
        unless reachable.includes?(idx)
          reachable << idx
          worklist << idx
        end
      end

      # 1. Seed roots from exports, start, elements, globals, and data offsets.
      mod.exports.each do |exp|
        mark.call(exp.index) if exp.kind.function?
      end

      if start_idx = mod.start
        mark.call(start_idx)
      end

      mod.elements.each do |elem|
        if offset = elem.offset
          collect_func_refs(offset, mark)
        end
        elem.init.each do |init_expr|
          collect_func_refs(init_expr, mark)
        end
      end

      mod.globals.each do |global|
        collect_func_refs(global.init, mark)
      end

      mod.tables.each do |table|
        table.init.try { |init| collect_func_refs(init, mark) }
      end

      mod.data.each do |seg|
        if offset = seg.offset
          collect_func_refs(offset, mark)
        end
      end

      # 2. Transitive closure through reachable function bodies.
      while func_idx = worklist.pop?
        next if func_idx < import_count
        local_idx = (func_idx - import_count).to_i
        next if local_idx >= mod.functions.size
        collect_func_refs(mod.functions[local_idx].body, mark)
      end

      # 3. Build compaction map (imported indices remain unchanged).
      remap = Hash(UInt32, UInt32).new
      import_count.times do |i|
        remap[i.to_u32] = i.to_u32
      end

      new_functions = [] of Awsm::AST::Function
      next_idx = import_count

      mod.functions.each_with_index do |func, i|
        old_idx = import_count + i.to_u32
        if reachable.includes?(old_idx)
          remap[old_idx] = next_idx
          new_functions << func
          next_idx += 1_u32
        end
      end

      removed = mod.functions.size - new_functions.size
      return PassResult.unchanged(name) if removed == 0

      # 4. Rewrite function tables and remap every reference in the module.
      mod.functions.replace(new_functions.map { |f| rewrite_function(f, remap) })

      mod.exports.map! do |exp|
        if exp.kind.function?
          Awsm::AST::Export.new(exp.name, exp.kind, remap[exp.index])
        else
          exp
        end
      end

      if start_idx = mod.start
        mod.start = remap[start_idx]
      end

      mod.elements.map! do |elem|
        new_offset = elem.offset.try { |expr| rewrite_expression(expr, remap) }
        new_init = elem.init.map { |expr| rewrite_expression(expr, remap) }
        Awsm::AST::Element.new(elem.mode, elem.table_idx, new_offset, elem.elem_type, new_init)
      end

      mod.globals.map! do |global|
        Awsm::AST::Global.new(global.global_type, rewrite_expression(global.init, remap))
      end

      mod.tables.map! do |table|
        Awsm::AST::Table.new(table.table_type, table.init.try { |init| rewrite_expression(init, remap) })
      end

      mod.data.map! do |seg|
        if offset = seg.offset
          Awsm::AST::Data.new(seg.mode, seg.mem_idx, rewrite_expression(offset, remap), seg.init)
        else
          seg
        end
      end

      PassResult.new(name, true, removed)
    end

    private def collect_func_refs(expr : Awsm::AST::Expression, mark : Proc(UInt32, Nil)) : Nil
      expr.each do |inst|
        case inst
        when Awsm::AST::CallInstruction
          mark.call(inst.func_idx)
        when Awsm::AST::ReturnCallInstruction
          mark.call(inst.func_idx)
        when Awsm::AST::RefFuncInstruction
          mark.call(inst.func_idx)
        when Awsm::AST::BlockInstruction
          collect_func_refs(inst.body, mark)
        when Awsm::AST::IfInstruction
          collect_func_refs(inst.then_body, mark)
          collect_func_refs(inst.else_body, mark)
        when Awsm::AST::TryTableInstruction
          collect_func_refs(inst.body, mark)
        end
      end
    end

    private def rewrite_function(func : Awsm::AST::Function, remap : Hash(UInt32, UInt32)) : Awsm::AST::Function
      Awsm::AST::Function.new(func.type_idx, func.locals, rewrite_expression(func.body, remap))
    end

    private def rewrite_expression(expr : Awsm::AST::Expression, remap : Hash(UInt32, UInt32)) : Awsm::AST::Expression
      expr.map do |inst|
        case inst
        when Awsm::AST::CallInstruction
          Awsm::AST::CallInstruction.new(remap[inst.func_idx]).as(Awsm::AST::Instruction)
        when Awsm::AST::ReturnCallInstruction
          Awsm::AST::ReturnCallInstruction.new(remap[inst.func_idx]).as(Awsm::AST::Instruction)
        when Awsm::AST::RefFuncInstruction
          Awsm::AST::RefFuncInstruction.new(remap[inst.func_idx]).as(Awsm::AST::Instruction)
        when Awsm::AST::BlockInstruction
          Awsm::AST::BlockInstruction.new(
            inst.opcode,
            inst.block_type,
            rewrite_expression(inst.body, remap)
          ).as(Awsm::AST::Instruction)
        when Awsm::AST::IfInstruction
          Awsm::AST::IfInstruction.new(
            inst.block_type,
            rewrite_expression(inst.then_body, remap),
            rewrite_expression(inst.else_body, remap)
          ).as(Awsm::AST::Instruction)
        when Awsm::AST::TryTableInstruction
          Awsm::AST::TryTableInstruction.new(
            inst.block_type,
            inst.catches,
            rewrite_expression(inst.body, remap)
          ).as(Awsm::AST::Instruction)
        else
          inst
        end
      end
    end
  end
end
