module Awsm::Opt
  # Prices of instructions for `GasMeteringPass`.
  struct CostModel
    # Largest accepted price. Keeps the sum over any function body from
    # overflowing.
    MAX_COST = 1_i64 << 24

    # Price of instructions without a price of their own.
    getter default_cost : Int64

    # Price of a call.
    getter call_cost : Int64

    # Price of an instruction accessing a memory or table.
    getter memory_cost : Int64

    # Price of each iteration of a loop, on top of its instructions.
    getter loop_cost : Int64

    # Price of a block or branch.
    getter control_cost : Int64

    # How many bytes or elements instructions such as `memory.fill` and
    # `array.copy` process per unit of gas, on top of their price.
    getter bulk_unit : Int64

    # Raises `Error` if a price is negative or above `MAX_COST`, *loop_cost* is
    # zero, *call_cost* and *control_cost* are both zero, or *bulk_unit* is below 2.
    def initialize(
      @default_cost : Int64 = 1_i64,
      @call_cost : Int64 = 5_i64,
      @memory_cost : Int64 = 3_i64,
      @loop_cost : Int64 = 2_i64,
      @control_cost : Int64 = 1_i64,
      @bulk_unit : Int64 = 64_i64,
    )
      unless {@default_cost, @call_cost, @memory_cost, @loop_cost, @control_cost}.all? { |cost| 0 <= cost <= MAX_COST }
        raise Error.new("Gas prices must be between 0 and #{MAX_COST}")
      end
      raise Error.new("Loops must cost gas, or an empty one runs forever") if @loop_cost == 0
      raise Error.new("Calls or blocks must cost gas, or tail calls run forever") if @call_cost == 0 && @control_cost == 0
      raise Error.new("bulk_unit must be at least 2") if @bulk_unit < 2
    end

    # Price of *inst*, not counting instructions nested in it or, for bulk
    # instructions, the amount of data processed.
    def cost_for(inst : AST::Instruction) : Int64
      case inst
      when AST::CallInstruction, AST::CallIndirectInstruction, AST::CallRefInstruction,
           AST::ReturnCallInstruction, AST::ReturnCallIndirectInstruction, AST::ReturnCallRefInstruction
        @call_cost
      when AST::MemoryInstruction, AST::SimdMemInstruction, AST::SimdMemLaneInstruction, AST::MemorySizeGrowInstruction,
           AST::MemoryInitInstruction, AST::MemoryCopyInstruction, AST::MemoryFillInstruction, AST::DataDropInstruction,
           AST::AtomicMemInstruction, AST::AtomicFenceInstruction, AST::AtomicObjectInstruction,
           AST::PublishInstruction, AST::WaitQueueInstruction,
           AST::TableInstruction, AST::TableInitInstruction, AST::TableCopyInstruction, AST::TableFillInstruction,
           AST::TableGrowInstruction, AST::TableSizeInstruction, AST::ElemDropInstruction
        @memory_cost
      when AST::BlockInstruction, AST::IfInstruction, AST::TryTableInstruction, AST::BrInstruction, AST::BrTableInstruction,
           AST::GcBrOnCastInstruction
        @control_cost
      when AST::GcArrayNewFixedInstruction
        @default_cost + inst.count // @bulk_unit
      else
        @default_cost
      end
    end
  end
end
