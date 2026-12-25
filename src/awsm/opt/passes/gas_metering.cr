module Awsm::Opt
  # Makes every function of a module pay for the instructions it runs from a
  # mutable `i64` global, and trap once the global drops below zero.
  #
  # Each straight run of instructions is paid for before it starts. Bulk
  # instructions additionally pay for the amount of data they process.
  # `memory.grow` does not; limit the size of memories instead. Neither does
  # instantiation: active segments and constant expressions are free, and
  # bounded by the size of the module.
  #
  # The counter is either defined by the module and exported, or imported:
  #
  # ```
  # Awsm::Opt::GasMeteringPass.new(initial_gas: 500_i64).run(mod)
  # Awsm::Opt::GasMeteringPass.imported("env", "gas").run(mod)
  # ```
  #
  # Shared functions, of the shared-everything-threads proposal, can only use
  # what is shared. In a module with shared types the counter is a shared
  # global, which threads subtract from atomically. An imported one has to be
  # shared as well.
  #
  # Runs once per pipeline. Running it on a module it has already instrumented
  # charges twice.
  class GasMeteringPass < Pass
    # Starting value of a counter defined by the module.
    getter initial_gas : Int64

    # Prices.
    getter cost_model : CostModel

    # Name the counter is exported as, if the module defines it.
    getter export_name : String?

    # Module and name the counter is imported from, if it is.
    getter import : {String, String}?

    # Whether the module may use the shared-everything-threads proposal.
    getter? shared_everything : Bool

    # Meters with a counter defined by the module, exported as *export_name*
    # unless that is `nil`.
    def initialize(
      @initial_gas : Int64 = 10_000_i64,
      @cost_model : CostModel = CostModel.new,
      @export_name : String? = "__gas",
      *,
      @shared_everything : Bool = false,
    )
    end

    # Meters with a counter imported from *module_name* as *name*.
    def self.imported(module_name : String, name : String, cost_model : CostModel = CostModel.new, *, shared_everything : Bool = false) : GasMeteringPass
      new({module_name, name}, cost_model, shared_everything)
    end

    protected def initialize(@import : {String, String}, @cost_model : CostModel, @shared_everything : Bool)
      @initial_gas = 0_i64
      @export_name = nil
    end

    def name : String
      "gas-metering"
    end

    def repeatable? : Bool
      false
    end

    # Raises `Error` if the module already exports something as `#export_name`, and
    # `Awsm::Error::ValidationError` if it is invalid. An index that is out of
    # bounds could otherwise refer to the counter once that exists.
    def run(mod : AST::Module) : PassResult
      Validation::Validator.validate(mod, shared_everything: @shared_everything)
      return PassResult.unchanged(name) if mod.functions.empty?

      shared = mod.types.any?(&.shared?)
      gas = add_counter(mod, shared)
      spaces = AST::IndexSpaces.new(mod)
      checks = 0
      mod.functions.map! do |function|
        params = mod.types.func_type(function.type_idx).params.size
        meter = FunctionMeter.new(@cost_model, spaces, gas, shared, (params + function.locals.size).to_u32)
        body = meter.instrument(function.body, @cost_model.control_cost)
        checks += meter.checks
        AST::Function.new(function.type_idx, function.locals + meter.locals, body)
      end
      Metadata.code_changed(mod, labels: true)
      PassResult.new(name, checks > 0, checks)
    end

    # Adds the counter and returns its index.
    private def add_counter(mod : AST::Module, shared : Bool) : UInt32
      type = Types::GlobalType.new(Types::ValueType::I64, mutable: true, shared: shared)
      imports = mod.import_global_count
      if import = @import
        map = Array(UInt32?).new(imports + mod.globals.size) { |index| (index < imports ? index : index + 1).to_u32 }
        Renumbering.new.map(:global, map).apply(mod)
        mod.imports << AST::Import.new(import[0], import[1], AST::Import::GlobalImport.new(type))
        imports
      else
        index = imports + mod.globals.size
        if export = @export_name
          raise Error.new("The module already exports #{export.inspect}") if mod.exports.any?(&.name.== export)
          mod.exports << AST::Export.new(export, Types::ExternalKind::Global, index)
        end
        mod.globals << AST::Global.new(type, [AST::I64ConstInstruction.new(@initial_gas)] of AST::Instruction)
        index
      end
    end

    # Instruments the body of one function.
    private class FunctionMeter
      # Locals the instrumented body needs in addition to its own.
      getter locals = [] of Types::ValueType

      # Number of checks inserted.
      getter checks = 0

      @scratch = {} of Types::ValueType => UInt32

      # The largest amount of data charged for if threads share the counter, so
      # that many of them at once cannot make it wrap around. No memory, table
      # or array is larger, so an instruction with a larger amount traps.
      MAX_BULK = 1_i64 << 48

      # *next_local* is the first unused local index.
      def initialize(@costs : CostModel, @spaces : AST::IndexSpaces, @gas : UInt32, @shared : Bool, @next_local : UInt32)
      end

      # Charges *entry_cost* on top of the first run of instructions.
      def instrument(body : AST::Expression, entry_cost : Int64 = 0_i64) : AST::Expression
        Work.spend(body.size)
        result = AST::Expression.new
        start = 0
        cost = entry_cost
        loop do
          stop = start
          bulk = false
          while stop < body.size
            cost += @costs.cost_for(body[stop])
            bulk ||= !bulk_count_type(body[stop]).nil?
            stop += 1
            break if ends_run?(body[stop - 1])
          end
          # A counter that is negative already must trap before a large amount is
          # subtracted, which could make it wrap around.
          charge(result) { result << AST::I64ConstInstruction.new(cost) } if cost > 0 || bulk
          body[start...stop].each do |inst|
            bulk_count_type(inst).try { |type| charge_bulk(result, type) }
            result << nested(inst)
          end
          start = stop
          cost = 0_i64
          break if start >= body.size
        end
        result
      end

      private def nested(inst : AST::Instruction) : AST::Instruction
        case inst
        when AST::BlockInstruction
          AST::BlockInstruction.new(inst.opcode, inst.block_type, instrument(inst.body, inst.opcode.loop? ? @costs.loop_cost : 0_i64))
        when AST::IfInstruction
          AST::IfInstruction.new(inst.block_type, instrument(inst.then_body), instrument(inst.else_body))
        when AST::TryTableInstruction
          AST::TryTableInstruction.new(inst.block_type, inst.catches, instrument(inst.body))
        else
          inst
        end
      end

      # Whether the instructions after *inst* may not run, or run after others.
      private def ends_run?(inst : AST::Instruction) : Bool
        case inst
        when AST::BlockInstruction, AST::IfInstruction, AST::TryTableInstruction,
             AST::BrInstruction, AST::BrTableInstruction, AST::GcBrOnCastInstruction, AST::ThrowInstruction,
             AST::CallInstruction, AST::CallIndirectInstruction, AST::CallRefInstruction,
             AST::ReturnCallInstruction, AST::ReturnCallIndirectInstruction, AST::ReturnCallRefInstruction
          true
        when AST::SimpleInstruction
          inst.opcode.unreachable? || inst.opcode.return? || inst.opcode.throw_ref?
        else
          false
        end
      end

      # Type of the operand on top of the stack if it says how much data *inst*
      # processes.
      private def bulk_count_type(inst : AST::Instruction) : Types::ValueType?
        case inst
        when AST::MemoryFillInstruction
          @spaces.memories[inst.mem_idx].index_type
        when AST::MemoryCopyInstruction
          narrower(@spaces.memories[inst.dest_mem].index_type, @spaces.memories[inst.src_mem].index_type)
        when AST::TableFillInstruction, AST::TableGrowInstruction
          @spaces.tables[inst.table_idx].index_type
        when AST::TableCopyInstruction
          narrower(@spaces.tables[inst.dest_table].index_type, @spaces.tables[inst.src_table].index_type)
        when AST::MemoryInitInstruction, AST::TableInitInstruction, AST::GcArraySegInstruction, AST::GcArrayCopyInstruction
          Types::ValueType::I32
        when AST::GcTypeInstruction
          op = inst.gc_opcode
          Types::ValueType::I32 if op.array_new? || op.array_new_default? || op.array_fill?
        end
      end

      private def narrower(a : Types::ValueType, b : Types::ValueType) : Types::ValueType
        a.i32? ? a : b
      end

      # Charges for the amount on top of the stack, which stays there.
      private def charge_bulk(result : AST::Expression, type : Types::ValueType) : Nil
        local = @scratch.put_if_absent(type) { (@next_local + @locals.size).to_u32.tap { @locals << type } }
        result << AST::VarInstruction.new(AST::Opcode::LocalTee, local)
        charge(result) do
          result << AST::VarInstruction.new(AST::Opcode::LocalGet, local)
          if type.i32?
            result << AST::SimpleInstruction.new(AST::Opcode::I64ExtendI32U)
          elsif @shared
            cap(result, local)
          end
          result << AST::I64ConstInstruction.new(@costs.bulk_unit)
          result << AST::SimpleInstruction.new(AST::Opcode::I64DivU)
        end
      end

      # Replaces the amount on top of the stack, which is that in *local*, by
      # `MAX_BULK` if it is larger.
      private def cap(result : AST::Expression, local : UInt32) : Nil
        result << AST::I64ConstInstruction.new(MAX_BULK)
        result << AST::VarInstruction.new(AST::Opcode::LocalGet, local)
        result << AST::I64ConstInstruction.new(MAX_BULK)
        result << AST::SimpleInstruction.new(AST::Opcode::I64LtU)
        result << AST::SimpleInstruction.new(AST::Opcode::Select)
      end

      # Subtracts the non-negative amount pushed by the block from the counter,
      # and traps if the result is negative. The counter cannot wrap around: a
      # negative one never gets here again unless the host lets it.
      private def charge(result : AST::Expression, &) : Nil
        @checks += 1
        if @shared
          yield
          result << AST::AtomicObjectInstruction.new(:global_atomic_rmw_sub, :seq_cst, @gas)
          result << AST::SimpleInstruction.new(AST::Opcode::Drop)
        else
          result << AST::VarInstruction.new(AST::Opcode::GlobalGet, @gas)
          yield
          result << AST::SimpleInstruction.new(AST::Opcode::I64Sub)
          result << AST::VarInstruction.new(AST::Opcode::GlobalSet, @gas)
        end
        result << AST::VarInstruction.new(AST::Opcode::GlobalGet, @gas)
        result << AST::I64ConstInstruction.new(0_i64)
        result << AST::SimpleInstruction.new(AST::Opcode::I64LtS)
        trap = [AST::SimpleInstruction.new(AST::Opcode::Unreachable)] of AST::Instruction
        result << AST::IfInstruction.new(AST::BlockType.empty, trap, AST::Expression.new)
      end
    end
  end
end
