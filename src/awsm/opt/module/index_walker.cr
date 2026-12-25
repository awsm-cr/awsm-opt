module Awsm::Opt
  # :nodoc:
  #
  # The things a module can refer to by number.
  enum IndexSpace
    Type
    Function
    Table
    Memory
    Tag
    Global
    Element
    Data
  end

  # :nodoc:
  #
  # Visits every index in a module and replaces it by `#index` of itself.
  #
  # This is the only place that knows which immediates are indices and into
  # which space. Subclasses decide what to do with them: `ReferenceCollector`
  # records them, `Renumbering` changes them.
  abstract class IndexWalker
    # Returns what *index* into *space* is to be replaced by.
    abstract def index(space : IndexSpace, index : UInt32) : UInt32

    def expression(expression : AST::Expression) : AST::Expression
      Work.spend(expression.size)
      expression.map { |instruction| instruction(instruction).as(AST::Instruction) }
    end

    def expression(expression : Nil) : Nil
    end

    # Instruction classes without an index in one of the index spaces.
    private PLAIN = [
      AST::SimpleInstruction, AST::FcInstruction, AST::GcSimpleInstruction,
      AST::BrInstruction, AST::BrTableInstruction,
      AST::I32ConstInstruction, AST::I64ConstInstruction, AST::F32ConstInstruction, AST::F64ConstInstruction,
      AST::SimdInstruction, AST::SimdConstInstruction, AST::SimdShuffleInstruction, AST::SimdLaneInstruction,
      AST::AtomicFenceInstruction, AST::AtomicPauseInstruction, AST::PublishInstruction,
    ]

    # Instruction classes handled one by one in `#instruction`.
    private INDEXED = [
      AST::BlockInstruction, AST::IfInstruction, AST::TryTableInstruction, AST::SelectTypedInstruction,
      AST::CallInstruction, AST::ReturnCallInstruction, AST::RefFuncInstruction,
      AST::CallIndirectInstruction, AST::ReturnCallIndirectInstruction, AST::CallRefInstruction, AST::ReturnCallRefInstruction,
      AST::ThrowInstruction, AST::VarInstruction, AST::RefNullInstruction,
      AST::TableInstruction, AST::TableInitInstruction, AST::ElemDropInstruction, AST::TableCopyInstruction,
      AST::TableGrowInstruction, AST::TableSizeInstruction, AST::TableFillInstruction,
      AST::MemoryInstruction, AST::MemorySizeGrowInstruction, AST::MemoryInitInstruction, AST::DataDropInstruction,
      AST::MemoryCopyInstruction, AST::MemoryFillInstruction, AST::SimdMemInstruction, AST::SimdMemLaneInstruction,
      AST::AtomicMemInstruction, AST::AtomicObjectInstruction, AST::WaitQueueInstruction,
      AST::GcTypeInstruction, AST::GcStructFieldInstruction, AST::GcArrayNewFixedInstruction, AST::GcArraySegInstruction,
      AST::GcArrayCopyInstruction, AST::GcRefCastInstruction, AST::GcBrOnCastInstruction,
    ]

    def instruction(inst : AST::Instruction) : AST::Instruction
      # An instruction missing here would keep a stale index, so a new class in
      # the AST has to break the build.
      {% for type in AST::Instruction.all_subclasses %}
        {% known = (PLAIN + INDEXED).map(&.resolve) %}
        {% raise "#{type} is not handled by Awsm::Opt::IndexWalker" unless type.abstract? || known.includes?(type) %}
      {% end %}

      case inst
      when AST::BlockInstruction
        AST::BlockInstruction.new(inst.opcode, block_type(inst.block_type), expression(inst.body))
      when AST::IfInstruction
        AST::IfInstruction.new(block_type(inst.block_type), expression(inst.then_body), expression(inst.else_body))
      when AST::TryTableInstruction
        catches = inst.catches.map { |clause| AST::CatchClause.new(clause.kind, clause.label_idx, clause.tag_idx.try { |tag| tag(tag) }) }
        AST::TryTableInstruction.new(block_type(inst.block_type), catches, expression(inst.body))
      when AST::SelectTypedInstruction
        AST::SelectTypedInstruction.new(inst.types.map { |type| value_type(type) })
      when AST::CallInstruction
        AST::CallInstruction.new(function(inst.func_idx))
      when AST::ReturnCallInstruction
        AST::ReturnCallInstruction.new(function(inst.func_idx))
      when AST::RefFuncInstruction
        AST::RefFuncInstruction.new(function(inst.func_idx))
      when AST::CallIndirectInstruction
        AST::CallIndirectInstruction.new(type(inst.type_idx), table(inst.table_idx))
      when AST::ReturnCallIndirectInstruction
        AST::ReturnCallIndirectInstruction.new(type(inst.type_idx), table(inst.table_idx))
      when AST::CallRefInstruction
        AST::CallRefInstruction.new(type(inst.type_idx))
      when AST::ReturnCallRefInstruction
        AST::ReturnCallRefInstruction.new(type(inst.type_idx))
      when AST::ThrowInstruction
        AST::ThrowInstruction.new(tag(inst.tag_idx))
      when AST::VarInstruction
        return inst unless inst.opcode.global_get? || inst.opcode.global_set?
        AST::VarInstruction.new(inst.opcode, global(inst.index))
      when AST::RefNullInstruction
        AST::RefNullInstruction.new(heap_type(inst.heap_type))
      when AST::TableInstruction
        AST::TableInstruction.new(inst.opcode, table(inst.table_idx))
      when AST::TableInitInstruction
        AST::TableInitInstruction.new(element(inst.elem_idx), table(inst.table_idx))
      when AST::ElemDropInstruction
        AST::ElemDropInstruction.new(element(inst.elem_idx))
      when AST::TableCopyInstruction
        AST::TableCopyInstruction.new(table(inst.dest_table), table(inst.src_table))
      when AST::TableGrowInstruction
        AST::TableGrowInstruction.new(table(inst.table_idx))
      when AST::TableSizeInstruction
        AST::TableSizeInstruction.new(table(inst.table_idx))
      when AST::TableFillInstruction
        AST::TableFillInstruction.new(table(inst.table_idx))
      when AST::MemoryInstruction
        AST::MemoryInstruction.new(inst.opcode, memarg(inst.memarg))
      when AST::MemorySizeGrowInstruction
        AST::MemorySizeGrowInstruction.new(inst.opcode, memory(inst.mem_idx))
      when AST::MemoryInitInstruction
        AST::MemoryInitInstruction.new(data(inst.data_idx), memory(inst.mem_idx))
      when AST::DataDropInstruction
        AST::DataDropInstruction.new(data(inst.data_idx))
      when AST::MemoryCopyInstruction
        AST::MemoryCopyInstruction.new(memory(inst.dest_mem), memory(inst.src_mem))
      when AST::MemoryFillInstruction
        AST::MemoryFillInstruction.new(memory(inst.mem_idx))
      when AST::SimdMemInstruction
        AST::SimdMemInstruction.new(inst.simd_opcode, memarg(inst.memarg))
      when AST::SimdMemLaneInstruction
        AST::SimdMemLaneInstruction.new(inst.simd_opcode, memarg(inst.memarg), inst.lane)
      when AST::AtomicMemInstruction
        AST::AtomicMemInstruction.new(inst.atomic_opcode, memarg(inst.memarg), inst.ordering)
      when AST::AtomicObjectInstruction
        index = case inst.object_opcode.place
                in .global?          then global(inst.index)
                in .table?           then table(inst.index)
                in .struct?, .array? then type(inst.index)
                end
        AST::AtomicObjectInstruction.new(inst.object_opcode, inst.ordering, index, inst.field_idx)
      when AST::WaitQueueInstruction
        index = case inst.wait_opcode.place
                in Nil               then return inst
                in .global?          then global(inst.index)
                in .table?           then table(inst.index)
                in .memory?          then memory(inst.index)
                in .struct?, .array? then type(inst.index)
                end
        AST::WaitQueueInstruction.new(inst.wait_opcode, index, inst.field_idx)
      when AST::GcTypeInstruction
        AST::GcTypeInstruction.new(inst.gc_opcode, type(inst.type_idx))
      when AST::GcStructFieldInstruction
        AST::GcStructFieldInstruction.new(inst.gc_opcode, type(inst.type_idx), inst.field_idx)
      when AST::GcArrayNewFixedInstruction
        AST::GcArrayNewFixedInstruction.new(type(inst.type_idx), inst.count)
      when AST::GcArraySegInstruction
        op = inst.gc_opcode
        segment = op.array_new_data? || op.array_init_data? ? data(inst.seg_idx) : element(inst.seg_idx)
        AST::GcArraySegInstruction.new(op, type(inst.type_idx), segment)
      when AST::GcArrayCopyInstruction
        AST::GcArrayCopyInstruction.new(type(inst.dst_type_idx), type(inst.src_type_idx))
      when AST::GcRefCastInstruction
        AST::GcRefCastInstruction.new(inst.gc_opcode, heap_type(inst.heap_type))
      when AST::GcBrOnCastInstruction
        AST::GcBrOnCastInstruction.new(inst.gc_opcode, inst.label_idx, ref_type(inst.source_type), ref_type(inst.target_type))
      else
        inst
      end
    end

    def heap_type(type : Types::HeapType) : Types::HeapType
      index = type.type_index
      index ? Types::HeapType.concrete(type(index)) : type
    end

    def ref_type(type : Types::RefType) : Types::RefType
      Types::RefType.new(heap_type(type.heap_type), type.nullable?)
    end

    def value_type(type : Types::ValueType) : Types::ValueType
      ref = type.ref_type
      ref ? Types::ValueType.ref(ref_type(ref)) : type
    end

    def block_type(type : AST::BlockType) : AST::BlockType
      if index = type.type_index
        AST::BlockType.type_idx(type(index))
      elsif value = type.value_type
        AST::BlockType.value(value_type(value))
      else
        type
      end
    end

    def sub_type(type : Types::SubType) : Types::SubType
      composite = case inner = type.composite
                  in Types::FuncType
                    Types::FuncType.new(inner.params.map { |param| value_type(param) }, inner.results.map { |result| value_type(result) })
                  in Types::StructType
                    Types::StructType.new(inner.fields.map { |field| field_type(field) })
                  in Types::ArrayType
                    Types::ArrayType.new(field_type(inner.element))
                  end
      Types::SubType.new(composite, type.final?, type.super_types.map { |parent| type(parent) }, type.shared?)
    end

    def import(import : AST::Import) : AST::Import
      descriptor = case inner = import.descriptor
                   in AST::Import::FunctionImport then AST::Import::FunctionImport.new(type(inner.type_idx))
                   in AST::Import::TableImport    then AST::Import::TableImport.new(table_type(inner.table_type))
                   in AST::Import::MemoryImport   then inner
                   in AST::Import::GlobalImport   then AST::Import::GlobalImport.new(global_type(inner.global_type))
                   in AST::Import::TagImport      then AST::Import::TagImport.new(tag_type(inner.tag_type))
                   end
      AST::Import.new(import.module_name, import.name, descriptor)
    end

    def function(function : AST::Function) : AST::Function
      AST::Function.new(type(function.type_idx), function.locals.map { |local| value_type(local) }, expression(function.body))
    end

    def table(table : AST::Table) : AST::Table
      AST::Table.new(table_type(table.table_type), expression(table.init))
    end

    def tag_type(tag : Types::TagType) : Types::TagType
      Types::TagType.new(type(tag.type_idx))
    end

    def global(global : AST::Global) : AST::Global
      AST::Global.new(global_type(global.global_type), expression(global.init))
    end

    def export(export : AST::Export) : AST::Export
      space = case export.kind
              in .function? then IndexSpace::Function
              in .table?    then IndexSpace::Table
              in .memory?   then IndexSpace::Memory
              in .global?   then IndexSpace::Global
              in .tag?      then IndexSpace::Tag
              end
      AST::Export.new(export.name, export.kind, index(space, export.index))
    end

    def element(element : AST::Element) : AST::Element
      AST::Element.new(
        element.mode, element.table_idx.try { |table| table(table) }, expression(element.offset),
        value_type(element.elem_type), element.init.map { |init| expression(init) }, element.shared?,
      )
    end

    def data(data : AST::Data) : AST::Data
      AST::Data.new(data.mode, data.mem_idx.try { |memory| memory(memory) }, expression(data.offset), data.init, data.shared?)
    end

    private def field_type(field : Types::FieldType) : Types::FieldType
      storage = field.storage_type
      storage = value_type(storage) if storage.is_a?(Types::ValueType)
      Types::FieldType.new(storage, field.mutable?)
    end

    private def table_type(type : Types::TableType) : Types::TableType
      Types::TableType.new(type.limits, value_type(type.elem_type), type.shared?)
    end

    private def global_type(type : Types::GlobalType) : Types::GlobalType
      Types::GlobalType.new(value_type(type.value_type), type.mutable, type.shared?, type.thread_local?)
    end

    private def memarg(memarg : AST::MemArg) : AST::MemArg
      AST::MemArg.new(memarg.align, memarg.offset, memory(memarg.mem_idx))
    end

    {% for space in IndexSpace.constants %}
      private def {{space.id.underscore}}(index : UInt32) : UInt32
        index(IndexSpace::{{space.id}}, index)
      end
    {% end %}
  end
end
