module Awsm::Opt
  # Configurable instruction cost model for `GasMeteringPass`.
  #
  # Assigns integer gas costs to WebAssembly instructions by category so
  # `GasMeteringPass` can charge basic blocks proportionally to their work.
  #
  # ```
  # model = Awsm::Opt::CostModel.new(default_cost: 1_i64, call_cost: 10_i64, memory_cost: 4_i64)
  # model.cost_for(Awsm::AST::SimpleInstruction.new(Awsm::AST::Opcode::I32Add)) # => 1_i64
  # ```
  struct CostModel
    # Gas cost for standard numeric, variable, and parametric instructions.
    getter default_cost : Int64

    # Gas cost for direct, indirect, and reference calls.
    getter call_cost : Int64

    # Gas cost for memory load, store, size, grow, and bulk memory operations.
    getter memory_cost : Int64

    # Extra gas cost charged on every loop header entry (ensuring even empty loops meter gas).
    getter loop_cost : Int64

    # Gas cost for control-flow instructions (`block`, `if`, `br`, `br_if`, `br_table`, `return`).
    getter control_cost : Int64

    # Creates a new `CostModel`.
    #
    # - *default_cost* : Base cost per instruction (default `1_i64`).
    # - *call_cost* : Cost for call instructions (default `5_i64`).
    # - *memory_cost* : Cost for memory operations (default `3_i64`).
    # - *loop_cost* : Extra cost per loop iteration header (default `2_i64`).
    # - *control_cost* : Cost for control-flow instructions (default `1_i64`).
    def initialize(
      @default_cost : Int64 = 1_i64,
      @call_cost : Int64 = 5_i64,
      @memory_cost : Int64 = 3_i64,
      @loop_cost : Int64 = 2_i64,
      @control_cost : Int64 = 1_i64,
    )
    end

    # Returns the gas cost for a single *inst*.
    #
    # - *inst* : The WebAssembly instruction to price.
    def cost_for(inst : Awsm::AST::Instruction) : Int64
      case inst
      when Awsm::AST::CallInstruction,
           Awsm::AST::CallIndirectInstruction,
           Awsm::AST::ReturnCallInstruction,
           Awsm::AST::ReturnCallIndirectInstruction,
           Awsm::AST::CallRefInstruction,
           Awsm::AST::ReturnCallRefInstruction
        @call_cost
      when Awsm::AST::MemoryInstruction,
           Awsm::AST::MemorySizeGrowInstruction,
           Awsm::AST::MemoryInitInstruction,
           Awsm::AST::MemoryCopyInstruction,
           Awsm::AST::MemoryFillInstruction
        @memory_cost
      when Awsm::AST::BlockInstruction
        inst.opcode.loop? ? @loop_cost : @control_cost
      when Awsm::AST::IfInstruction,
           Awsm::AST::BrInstruction,
           Awsm::AST::BrTableInstruction,
           Awsm::AST::TryTableInstruction
        @control_cost
      else
        @default_cost
      end
    end
  end

  # Static WebAssembly-level gas metering instrumentation pass.
  #
  # Instruments every defined function in a module to decrement a mutable `i64`
  # gas counter at function entries, loop headers, and basic-block boundaries,
  # trapping with `unreachable` as soon as remaining gas drops below `0`.
  #
  # Supports two gas counter storage modes:
  # - **Injected global** (default): appends a mutable `i64` global initialized
  #   to `initial_gas` and optionally exports it (default `"__gas"`).
  # - **Imported global** (`GasMeteringPass.imported`): imports a mutable `i64`
  #   global from the host and shifts existing defined global indices accordingly.
  #
  # This pass is non-repeatable (`#repeatable? == false`) so running it inside a
  # multi-iteration `PassPipeline` never double-instruments the module.
  #
  # ```
  # pass = Awsm::Opt::GasMeteringPass.new(initial_gas: 500_i64)
  # result = pass.run(mod)
  # result.changes # => number of gas-check points injected
  # ```
  class GasMeteringPass < Pass
    # Initial gas budget used when injecting a local mutable `i64` global.
    getter initial_gas : Int64

    # Cost model used to price instructions in each basic block.
    getter cost_model : CostModel

    # Optional export name for the injected gas global (ignored in imported mode).
    getter export_name : String?

    # Import module name when using an imported gas global, or `nil` for local mode.
    getter import_module : String?

    # Import field name when using an imported gas global, or `nil` for local mode.
    getter import_name : String?

    # Creates a `GasMeteringPass` backed by a newly injected mutable `i64` global.
    #
    # - *initial_gas* : Initial gas budget (default `10_000_i64`).
    # - *cost_model* : Instruction cost model (default `CostModel.new`).
    # - *export_name* : Optional export name for the gas global (default `"__gas"`; pass `nil` to keep internal).
    def initialize(
      @initial_gas : Int64 = 10_000_i64,
      @cost_model : CostModel = CostModel.new,
      @export_name : String? = "__gas",
      @import_module : String? = nil,
      @import_name : String? = nil,
    )
    end

    # Creates a `GasMeteringPass` backed by an imported mutable `i64` global.
    #
    # - *import_module* : Import module namespace (e.g. `"env"`).
    # - *import_name* : Imported global name (e.g. `"gas"`).
    # - *cost_model* : Instruction cost model (default `CostModel.new`).
    #
    # ```
    # pass = Awsm::Opt::GasMeteringPass.imported("env", "gas")
    # pass.run(mod)
    # ```
    def self.imported(
      import_module : String,
      import_name : String,
      cost_model : CostModel = CostModel.new,
    ) : GasMeteringPass
      new(
        initial_gas: 0_i64,
        cost_model: cost_model,
        export_name: nil,
        import_module: import_module,
        import_name: import_name
      )
    end

    # Returns `"gas-metering"`.
    def name : String
      "gas-metering"
    end

    # Returns `false` because gas metering must only be applied once per module.
    def repeatable? : Bool
      false
    end

    # Instruments all defined functions in *mod* with gas accounting checks.
    #
    # - *mod* : The WebAssembly module AST to instrument in-place.
    #
    # Returns a `PassResult` reporting the number of gas-check points inserted.
    def run(mod : Awsm::AST::Module) : PassResult
      return PassResult.unchanged(name) if mod.functions.empty?

      gas_global_idx = setup_gas_global(mod)
      check_count = 0

      mod.functions.each_with_index do |func, idx|
        new_body, inserted = instrument_expression(func.body, gas_global_idx, extra_entry_cost: @cost_model.control_cost)
        mod.functions[idx] = Awsm::AST::Function.new(func.type_idx, func.locals, new_body)
        check_count += inserted
      end

      PassResult.new(name, check_count > 0, check_count)
    end

    private def setup_gas_global(mod : Awsm::AST::Module) : UInt32
      if (imp_mod = @import_module) && (imp_name = @import_name)
        old_import_globals = mod.import_global_count
        global_type = Awsm::Types::GlobalType.new(Awsm::Types::ValueType::I64, mutable: true)
        mod.imports << Awsm::AST::Import.new(
          imp_mod,
          imp_name,
          Awsm::AST::Import::GlobalImport.new(global_type)
        )
        # Adding a global import shifts all defined global indices (>= old_import_globals) by +1.
        shift_defined_globals(mod, old_import_globals)
        old_import_globals
      else
        gas_idx = mod.import_global_count + mod.globals.size.to_u32
        global_type = Awsm::Types::GlobalType.new(Awsm::Types::ValueType::I64, mutable: true)
        init_expr = [Awsm::AST::I64ConstInstruction.new(@initial_gas).as(Awsm::AST::Instruction)]
        mod.globals << Awsm::AST::Global.new(global_type, init_expr)

        if (exp_name = @export_name) && !mod.exports.any? { |e| e.name == exp_name }
          mod.exports << Awsm::AST::Export.new(exp_name, Awsm::Types::ExternalKind::Global, gas_idx)
        end

        gas_idx
      end
    end

    private def instrument_expression(
      expr : Awsm::AST::Expression,
      gas_global_idx : UInt32,
      extra_entry_cost : Int64 = 0_i64,
    ) : {Awsm::AST::Expression, Int32}
      result = [] of Awsm::AST::Instruction
      checks = 0
      i = 0

      # Handle empty body that still requires an entry charge (e.g. empty loop or function).
      if expr.empty?
        if extra_entry_cost > 0_i64
          append_gas_check(result, gas_global_idx, extra_entry_cost)
          checks += 1
        end
        return {result, checks}
      end

      pending_extra = extra_entry_cost

      while i < expr.size
        # Collect a contiguous basic-block segment up to (and including) the next control transfer.
        seg_start = i
        seg_cost = pending_extra
        pending_extra = 0_i64

        while i < expr.size
          inst = expr[i]
          seg_cost += @cost_model.cost_for(inst)
          i += 1
          break if block_boundary?(inst)
        end

        if seg_cost > 0_i64
          append_gas_check(result, gas_global_idx, seg_cost)
          checks += 1
        end

        (seg_start...i).each do |j|
          inst = expr[j]
          case inst
          when Awsm::AST::BlockInstruction
            loop_extra = inst.opcode.loop? ? @cost_model.loop_cost : 0_i64
            new_body, sub_checks = instrument_expression(inst.body, gas_global_idx, extra_entry_cost: loop_extra)
            result << Awsm::AST::BlockInstruction.new(inst.opcode, inst.block_type, new_body)
            checks += sub_checks
          when Awsm::AST::IfInstruction
            new_then, then_checks = instrument_expression(inst.then_body, gas_global_idx)
            new_else, else_checks = if inst.else_body.empty?
                                      {inst.else_body, 0}
                                    else
                                      instrument_expression(inst.else_body, gas_global_idx)
                                    end
            result << Awsm::AST::IfInstruction.new(inst.block_type, new_then, new_else)
            checks += then_checks + else_checks
          when Awsm::AST::TryTableInstruction
            new_body, sub_checks = instrument_expression(inst.body, gas_global_idx)
            result << Awsm::AST::TryTableInstruction.new(inst.block_type, inst.catches, new_body)
            checks += sub_checks
          else
            result << inst
          end
        end
      end

      {result, checks}
    end

    private def block_boundary?(inst : Awsm::AST::Instruction) : Bool
      case inst
      when Awsm::AST::BlockInstruction,
           Awsm::AST::IfInstruction,
           Awsm::AST::TryTableInstruction,
           Awsm::AST::BrInstruction,
           Awsm::AST::BrTableInstruction,
           Awsm::AST::GcBrOnCastInstruction,
           Awsm::AST::CallInstruction,
           Awsm::AST::CallIndirectInstruction,
           Awsm::AST::ReturnCallInstruction,
           Awsm::AST::ReturnCallIndirectInstruction,
           Awsm::AST::CallRefInstruction,
           Awsm::AST::ReturnCallRefInstruction,
           Awsm::AST::ThrowInstruction
        true
      when Awsm::AST::SimpleInstruction
        inst.opcode.unreachable? || inst.opcode.return? || inst.opcode.throw_ref?
      else
        false
      end
    end

    private def append_gas_check(result : Array(Awsm::AST::Instruction), gas_global_idx : UInt32, cost : Int64) : Nil
      # global.get $gas; i64.const cost; i64.sub; global.set $gas
      result << Awsm::AST::VarInstruction.new(Awsm::AST::Opcode::GlobalGet, gas_global_idx)
      result << Awsm::AST::I64ConstInstruction.new(cost)
      result << Awsm::AST::SimpleInstruction.new(Awsm::AST::Opcode::I64Sub)
      result << Awsm::AST::VarInstruction.new(Awsm::AST::Opcode::GlobalSet, gas_global_idx)

      # global.get $gas; i64.const 0; i64.lt_s; if unreachable end
      result << Awsm::AST::VarInstruction.new(Awsm::AST::Opcode::GlobalGet, gas_global_idx)
      result << Awsm::AST::I64ConstInstruction.new(0_i64)
      result << Awsm::AST::SimpleInstruction.new(Awsm::AST::Opcode::I64LtS)
      result << Awsm::AST::IfInstruction.new(
        Awsm::AST::BlockType.empty,
        [Awsm::AST::SimpleInstruction.new(Awsm::AST::Opcode::Unreachable).as(Awsm::AST::Instruction)],
        [] of Awsm::AST::Instruction
      )
    end

    private def shift_defined_globals(mod : Awsm::AST::Module, threshold : UInt32) : Nil
      mod.exports.map! do |exp|
        if exp.kind.global? && exp.index >= threshold
          Awsm::AST::Export.new(exp.name, exp.kind, exp.index + 1_u32)
        else
          exp
        end
      end

      mod.globals.map! do |global|
        Awsm::AST::Global.new(global.global_type, shift_global_refs(global.init, threshold))
      end

      mod.tables.map! do |table|
        Awsm::AST::Table.new(table.table_type, table.init.try { |init| shift_global_refs(init, threshold) })
      end

      mod.elements.map! do |elem|
        new_offset = elem.offset.try { |expr| shift_global_refs(expr, threshold) }
        new_init = elem.init.map { |expr| shift_global_refs(expr, threshold) }
        Awsm::AST::Element.new(elem.mode, elem.table_idx, new_offset, elem.elem_type, new_init)
      end

      mod.data.map! do |seg|
        if offset = seg.offset
          Awsm::AST::Data.new(seg.mode, seg.mem_idx, shift_global_refs(offset, threshold), seg.init)
        else
          seg
        end
      end

      mod.functions.map! do |func|
        Awsm::AST::Function.new(func.type_idx, func.locals, shift_global_refs(func.body, threshold))
      end
    end

    private def shift_global_refs(expr : Awsm::AST::Expression, threshold : UInt32) : Awsm::AST::Expression
      expr.map do |inst|
        case inst
        when Awsm::AST::VarInstruction
          if (inst.opcode.global_get? || inst.opcode.global_set?) && inst.index >= threshold
            Awsm::AST::VarInstruction.new(inst.opcode, inst.index + 1_u32).as(Awsm::AST::Instruction)
          else
            inst
          end
        when Awsm::AST::BlockInstruction
          Awsm::AST::BlockInstruction.new(
            inst.opcode,
            inst.block_type,
            shift_global_refs(inst.body, threshold)
          ).as(Awsm::AST::Instruction)
        when Awsm::AST::IfInstruction
          Awsm::AST::IfInstruction.new(
            inst.block_type,
            shift_global_refs(inst.then_body, threshold),
            shift_global_refs(inst.else_body, threshold)
          ).as(Awsm::AST::Instruction)
        when Awsm::AST::TryTableInstruction
          Awsm::AST::TryTableInstruction.new(
            inst.block_type,
            inst.catches,
            shift_global_refs(inst.body, threshold)
          ).as(Awsm::AST::Instruction)
        else
          inst
        end
      end
    end
  end
end
