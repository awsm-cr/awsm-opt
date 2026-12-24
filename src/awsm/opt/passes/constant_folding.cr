module Awsm::Opt
  # Folds constant unary and binary numeric expressions at compile time.
  #
  # Evaluates constant `i32`, `i64`, `f32`, and `f64` arithmetic, bitwise,
  # comparison, conversion, and sign-extension operations when their operands
  # are known constants. Trapping operations (such as division or remainder by
  # zero, or signed `INT_MIN / -1` overflow) and NaN-producing float arithmetic
  # are never folded so runtime trap and NaN semantics are strictly preserved.
  #
  # ```
  # pass = Awsm::Opt::ConstantFoldingPass.new
  # result = pass.run(mod)
  # result.changes # => number of folded operations
  # ```
  class ConstantFoldingPass < Pass
    # Returns `"constant-folding"`.
    def name : String
      "constant-folding"
    end

    # Folds constant expressions across all defined functions in *mod*.
    #
    # - *mod* : The WebAssembly module AST to transform in-place.
    #
    # Returns a `PassResult` reporting how many constant operations were folded.
    def run(mod : Awsm::AST::Module) : PassResult
      changes = 0
      mod.functions.each_with_index do |func, idx|
        new_body, delta = fold_expression(func.body)
        if delta > 0
          mod.functions[idx] = Awsm::AST::Function.new(func.type_idx, func.locals, new_body)
          changes += delta
        end
      end

      PassResult.new(name, changes > 0, changes)
    end

    private def fold_expression(expr : Awsm::AST::Expression) : {Awsm::AST::Expression, Int32}
      result = Array(Awsm::AST::Instruction).new(expr.size)
      changes = 0

      expr.each do |inst|
        case inst
        when Awsm::AST::BlockInstruction
          new_body, delta = fold_expression(inst.body)
          if delta > 0
            result << Awsm::AST::BlockInstruction.new(inst.opcode, inst.block_type, new_body)
            changes += delta
          else
            result << inst
          end
        when Awsm::AST::IfInstruction
          new_then, then_delta = fold_expression(inst.then_body)
          new_else, else_delta = fold_expression(inst.else_body)
          delta = then_delta + else_delta
          if delta > 0
            result << Awsm::AST::IfInstruction.new(inst.block_type, new_then, new_else)
            changes += delta
          else
            result << inst
          end
        when Awsm::AST::TryTableInstruction
          new_body, delta = fold_expression(inst.body)
          if delta > 0
            result << Awsm::AST::TryTableInstruction.new(inst.block_type, inst.catches, new_body)
            changes += delta
          else
            result << inst
          end
        when Awsm::AST::SimpleInstruction
          if folded = try_fold_binary(result, inst.opcode)
            result.pop
            result[-1] = folded
            changes += 1
          elsif folded = try_fold_unary(result, inst.opcode)
            result[-1] = folded
            changes += 1
          else
            result << inst
          end
        else
          result << inst
        end
      end

      {result, changes}
    end

    private def try_fold_unary(result : Array(Awsm::AST::Instruction), op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      return nil if result.empty?
      top = result[-1]

      case top
      when Awsm::AST::I32ConstInstruction
        fold_i32_unary(top.value, op)
      when Awsm::AST::I64ConstInstruction
        fold_i64_unary(top.value, op)
      when Awsm::AST::F32ConstInstruction
        fold_f32_unary(top.value, op)
      when Awsm::AST::F64ConstInstruction
        fold_f64_unary(top.value, op)
      else
        nil
      end
    end

    private def try_fold_binary(result : Array(Awsm::AST::Instruction), op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      return nil if result.size < 2
      lhs = result[-2]
      rhs = result[-1]

      if lhs.is_a?(Awsm::AST::I32ConstInstruction) && rhs.is_a?(Awsm::AST::I32ConstInstruction)
        fold_i32_binary(lhs.value, rhs.value, op)
      elsif lhs.is_a?(Awsm::AST::I64ConstInstruction) && rhs.is_a?(Awsm::AST::I64ConstInstruction)
        fold_i64_binary(lhs.value, rhs.value, op)
      elsif lhs.is_a?(Awsm::AST::F32ConstInstruction) && rhs.is_a?(Awsm::AST::F32ConstInstruction)
        fold_f32_binary(lhs.value, rhs.value, op)
      elsif lhs.is_a?(Awsm::AST::F64ConstInstruction) && rhs.is_a?(Awsm::AST::F64ConstInstruction)
        fold_f64_binary(lhs.value, rhs.value, op)
      else
        nil
      end
    end

    private def fold_i32_unary(v : Int32, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      case op
      when .i32_eqz?
        Awsm::AST::I32ConstInstruction.new(v == 0 ? 1_i32 : 0_i32)
      when .i32_clz?
        Awsm::AST::I32ConstInstruction.new(v.to_u32!.leading_zeros_count.to_i32)
      when .i32_ctz?
        Awsm::AST::I32ConstInstruction.new(v.to_u32!.trailing_zeros_count.to_i32)
      when .i32_popcnt?
        Awsm::AST::I32ConstInstruction.new(v.to_u32!.popcount.to_i32)
      when .i32_extend8_s?
        Awsm::AST::I32ConstInstruction.new(v.to_i8!.to_i32)
      when .i32_extend16_s?
        Awsm::AST::I32ConstInstruction.new(v.to_i16!.to_i32)
      when .i64_extend_i32_s?
        Awsm::AST::I64ConstInstruction.new(v.to_i64)
      when .i64_extend_i32_u?
        Awsm::AST::I64ConstInstruction.new(v.to_u32!.to_i64)
      when .f32_convert_i32_s?
        Awsm::AST::F32ConstInstruction.new(v.to_f32)
      when .f32_convert_i32_u?
        Awsm::AST::F32ConstInstruction.new(v.to_u32!.to_f32)
      when .f64_convert_i32_s?
        Awsm::AST::F64ConstInstruction.new(v.to_f64)
      when .f64_convert_i32_u?
        Awsm::AST::F64ConstInstruction.new(v.to_u32!.to_f64)
      when .f32_reinterpret_i32?
        f = v.unsafe_as(Float32)
        f.nan? ? nil : Awsm::AST::F32ConstInstruction.new(f)
      else
        nil
      end
    end

    private def fold_i64_unary(v : Int64, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      case op
      when .i64_eqz?
        Awsm::AST::I32ConstInstruction.new(v == 0_i64 ? 1_i32 : 0_i32)
      when .i64_clz?
        Awsm::AST::I64ConstInstruction.new(v.to_u64!.leading_zeros_count.to_i64)
      when .i64_ctz?
        Awsm::AST::I64ConstInstruction.new(v.to_u64!.trailing_zeros_count.to_i64)
      when .i64_popcnt?
        Awsm::AST::I64ConstInstruction.new(v.to_u64!.popcount.to_i64)
      when .i32_wrap_i64?
        Awsm::AST::I32ConstInstruction.new(v.to_i32!)
      when .i64_extend8_s?
        Awsm::AST::I64ConstInstruction.new(v.to_i8!.to_i64)
      when .i64_extend16_s?
        Awsm::AST::I64ConstInstruction.new(v.to_i16!.to_i64)
      when .i64_extend32_s?
        Awsm::AST::I64ConstInstruction.new(v.to_i32!.to_i64)
      when .f32_convert_i64_s?
        Awsm::AST::F32ConstInstruction.new(v.to_f32)
      when .f32_convert_i64_u?
        Awsm::AST::F32ConstInstruction.new(v.to_u64!.to_f32)
      when .f64_convert_i64_s?
        Awsm::AST::F64ConstInstruction.new(v.to_f64)
      when .f64_convert_i64_u?
        Awsm::AST::F64ConstInstruction.new(v.to_u64!.to_f64)
      when .f64_reinterpret_i64?
        f = v.unsafe_as(Float64)
        f.nan? ? nil : Awsm::AST::F64ConstInstruction.new(f)
      else
        nil
      end
    end

    private def fold_f32_unary(v : Float32, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      return nil if v.nan?
      case op
      when .f32_abs?
        Awsm::AST::F32ConstInstruction.new(v.abs)
      when .f32_neg?
        Awsm::AST::F32ConstInstruction.new(-v)
      when .f32_ceil?
        Awsm::AST::F32ConstInstruction.new(v.ceil)
      when .f32_floor?
        Awsm::AST::F32ConstInstruction.new(v.floor)
      when .f32_trunc?
        Awsm::AST::F32ConstInstruction.new(v.trunc)
      when .f32_nearest?
        Awsm::AST::F32ConstInstruction.new(v.round_even)
      when .f32_sqrt?
        res = Math.sqrt(v)
        res.nan? ? nil : Awsm::AST::F32ConstInstruction.new(res)
      when .f64_promote_f32?
        Awsm::AST::F64ConstInstruction.new(v.to_f64)
      when .i32_reinterpret_f32?
        Awsm::AST::I32ConstInstruction.new(v.unsafe_as(Int32))
      else
        nil
      end
    end

    private def fold_f64_unary(v : Float64, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      return nil if v.nan?
      case op
      when .f64_abs?
        Awsm::AST::F64ConstInstruction.new(v.abs)
      when .f64_neg?
        Awsm::AST::F64ConstInstruction.new(-v)
      when .f64_ceil?
        Awsm::AST::F64ConstInstruction.new(v.ceil)
      when .f64_floor?
        Awsm::AST::F64ConstInstruction.new(v.floor)
      when .f64_trunc?
        Awsm::AST::F64ConstInstruction.new(v.trunc)
      when .f64_nearest?
        Awsm::AST::F64ConstInstruction.new(v.round_even)
      when .f64_sqrt?
        res = Math.sqrt(v)
        res.nan? ? nil : Awsm::AST::F64ConstInstruction.new(res)
      when .f32_demote_f64?
        Awsm::AST::F32ConstInstruction.new(v.to_f32)
      when .i64_reinterpret_f64?
        Awsm::AST::I64ConstInstruction.new(v.unsafe_as(Int64))
      else
        nil
      end
    end

    private def fold_i32_binary(a : Int32, b : Int32, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      case op
      when .i32_add?
        Awsm::AST::I32ConstInstruction.new(a &+ b)
      when .i32_sub?
        Awsm::AST::I32ConstInstruction.new(a &- b)
      when .i32_mul?
        Awsm::AST::I32ConstInstruction.new(a &* b)
      when .i32_div_s?
        return nil if b == 0 || (a == Int32::MIN && b == -1)
        Awsm::AST::I32ConstInstruction.new(a.tdiv(b))
      when .i32_div_u?
        return nil if b == 0
        Awsm::AST::I32ConstInstruction.new((a.to_u32! // b.to_u32!).to_i32!)
      when .i32_rem_s?
        return nil if b == 0
        res = (a == Int32::MIN && b == -1) ? 0_i32 : a.remainder(b)
        Awsm::AST::I32ConstInstruction.new(res)
      when .i32_rem_u?
        return nil if b == 0
        Awsm::AST::I32ConstInstruction.new((a.to_u32! % b.to_u32!).to_i32!)
      when .i32_and?
        Awsm::AST::I32ConstInstruction.new(a & b)
      when .i32_or?
        Awsm::AST::I32ConstInstruction.new(a | b)
      when .i32_xor?
        Awsm::AST::I32ConstInstruction.new(a ^ b)
      when .i32_shl?
        shift = b.to_u32! & 31_u32
        Awsm::AST::I32ConstInstruction.new((a.to_u32! << shift).to_i32!)
      when .i32_shr_s?
        shift = b.to_u32! & 31_u32
        Awsm::AST::I32ConstInstruction.new(a >> shift)
      when .i32_shr_u?
        shift = b.to_u32! & 31_u32
        Awsm::AST::I32ConstInstruction.new((a.to_u32! >> shift).to_i32!)
      when .i32_rotl?
        u = a.to_u32!
        s = b.to_u32! & 31_u32
        res = s == 0 ? u : ((u << s) | (u >> (32_u32 - s)))
        Awsm::AST::I32ConstInstruction.new(res.to_i32!)
      when .i32_rotr?
        u = a.to_u32!
        s = b.to_u32! & 31_u32
        res = s == 0 ? u : ((u >> s) | (u << (32_u32 - s)))
        Awsm::AST::I32ConstInstruction.new(res.to_i32!)
      when .i32_eq?
        Awsm::AST::I32ConstInstruction.new(a == b ? 1_i32 : 0_i32)
      when .i32_ne?
        Awsm::AST::I32ConstInstruction.new(a != b ? 1_i32 : 0_i32)
      when .i32_lt_s?
        Awsm::AST::I32ConstInstruction.new(a < b ? 1_i32 : 0_i32)
      when .i32_lt_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u32! < b.to_u32! ? 1_i32 : 0_i32)
      when .i32_gt_s?
        Awsm::AST::I32ConstInstruction.new(a > b ? 1_i32 : 0_i32)
      when .i32_gt_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u32! > b.to_u32! ? 1_i32 : 0_i32)
      when .i32_le_s?
        Awsm::AST::I32ConstInstruction.new(a <= b ? 1_i32 : 0_i32)
      when .i32_le_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u32! <= b.to_u32! ? 1_i32 : 0_i32)
      when .i32_ge_s?
        Awsm::AST::I32ConstInstruction.new(a >= b ? 1_i32 : 0_i32)
      when .i32_ge_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u32! >= b.to_u32! ? 1_i32 : 0_i32)
      else
        nil
      end
    end

    private def fold_i64_binary(a : Int64, b : Int64, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      case op
      when .i64_add?
        Awsm::AST::I64ConstInstruction.new(a &+ b)
      when .i64_sub?
        Awsm::AST::I64ConstInstruction.new(a &- b)
      when .i64_mul?
        Awsm::AST::I64ConstInstruction.new(a &* b)
      when .i64_div_s?
        return nil if b == 0_i64 || (a == Int64::MIN && b == -1_i64)
        Awsm::AST::I64ConstInstruction.new(a.tdiv(b))
      when .i64_div_u?
        return nil if b == 0_i64
        Awsm::AST::I64ConstInstruction.new((a.to_u64! // b.to_u64!).to_i64!)
      when .i64_rem_s?
        return nil if b == 0_i64
        res = (a == Int64::MIN && b == -1_i64) ? 0_i64 : a.remainder(b)
        Awsm::AST::I64ConstInstruction.new(res)
      when .i64_rem_u?
        return nil if b == 0_i64
        Awsm::AST::I64ConstInstruction.new((a.to_u64! % b.to_u64!).to_i64!)
      when .i64_and?
        Awsm::AST::I64ConstInstruction.new(a & b)
      when .i64_or?
        Awsm::AST::I64ConstInstruction.new(a | b)
      when .i64_xor?
        Awsm::AST::I64ConstInstruction.new(a ^ b)
      when .i64_shl?
        shift = b.to_u64! & 63_u64
        Awsm::AST::I64ConstInstruction.new((a.to_u64! << shift).to_i64!)
      when .i64_shr_s?
        shift = b.to_u64! & 63_u64
        Awsm::AST::I64ConstInstruction.new(a >> shift)
      when .i64_shr_u?
        shift = b.to_u64! & 63_u64
        Awsm::AST::I64ConstInstruction.new((a.to_u64! >> shift).to_i64!)
      when .i64_rotl?
        u = a.to_u64!
        s = b.to_u64! & 63_u64
        res = s == 0 ? u : ((u << s) | (u >> (64_u64 - s)))
        Awsm::AST::I64ConstInstruction.new(res.to_i64!)
      when .i64_rotr?
        u = a.to_u64!
        s = b.to_u64! & 63_u64
        res = s == 0 ? u : ((u >> s) | (u << (64_u64 - s)))
        Awsm::AST::I64ConstInstruction.new(res.to_i64!)
      when .i64_eq?
        Awsm::AST::I32ConstInstruction.new(a == b ? 1_i32 : 0_i32)
      when .i64_ne?
        Awsm::AST::I32ConstInstruction.new(a != b ? 1_i32 : 0_i32)
      when .i64_lt_s?
        Awsm::AST::I32ConstInstruction.new(a < b ? 1_i32 : 0_i32)
      when .i64_lt_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u64! < b.to_u64! ? 1_i32 : 0_i32)
      when .i64_gt_s?
        Awsm::AST::I32ConstInstruction.new(a > b ? 1_i32 : 0_i32)
      when .i64_gt_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u64! > b.to_u64! ? 1_i32 : 0_i32)
      when .i64_le_s?
        Awsm::AST::I32ConstInstruction.new(a <= b ? 1_i32 : 0_i32)
      when .i64_le_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u64! <= b.to_u64! ? 1_i32 : 0_i32)
      when .i64_ge_s?
        Awsm::AST::I32ConstInstruction.new(a >= b ? 1_i32 : 0_i32)
      when .i64_ge_u?
        Awsm::AST::I32ConstInstruction.new(a.to_u64! >= b.to_u64! ? 1_i32 : 0_i32)
      else
        nil
      end
    end

    private def fold_f32_binary(a : Float32, b : Float32, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      case op
      when .f32_eq? then return Awsm::AST::I32ConstInstruction.new(a == b ? 1_i32 : 0_i32)
      when .f32_ne? then return Awsm::AST::I32ConstInstruction.new(a != b ? 1_i32 : 0_i32)
      when .f32_lt? then return Awsm::AST::I32ConstInstruction.new(a < b ? 1_i32 : 0_i32)
      when .f32_gt? then return Awsm::AST::I32ConstInstruction.new(a > b ? 1_i32 : 0_i32)
      when .f32_le? then return Awsm::AST::I32ConstInstruction.new(a <= b ? 1_i32 : 0_i32)
      when .f32_ge? then return Awsm::AST::I32ConstInstruction.new(a >= b ? 1_i32 : 0_i32)
      end

      return nil if a.nan? || b.nan?

      res = case op
            when .f32_add?      then a + b
            when .f32_sub?      then a - b
            when .f32_mul?      then a * b
            when .f32_div?      then a / b
            when .f32_copysign? then Math.copysign(a, b)
            when .f32_min?
              if a == 0.0_f32 && b == 0.0_f32
                (a.unsafe_as(UInt32) & 0x8000_0000_u32) != 0 ? a : b
              else
                a < b ? a : b
              end
            when .f32_max?
              if a == 0.0_f32 && b == 0.0_f32
                (a.unsafe_as(UInt32) & 0x8000_0000_u32) == 0 ? a : b
              else
                a > b ? a : b
              end
            else
              return nil
            end

      res.nan? ? nil : Awsm::AST::F32ConstInstruction.new(res)
    end

    private def fold_f64_binary(a : Float64, b : Float64, op : Awsm::AST::Opcode) : Awsm::AST::Instruction?
      case op
      when .f64_eq? then return Awsm::AST::I32ConstInstruction.new(a == b ? 1_i32 : 0_i32)
      when .f64_ne? then return Awsm::AST::I32ConstInstruction.new(a != b ? 1_i32 : 0_i32)
      when .f64_lt? then return Awsm::AST::I32ConstInstruction.new(a < b ? 1_i32 : 0_i32)
      when .f64_gt? then return Awsm::AST::I32ConstInstruction.new(a > b ? 1_i32 : 0_i32)
      when .f64_le? then return Awsm::AST::I32ConstInstruction.new(a <= b ? 1_i32 : 0_i32)
      when .f64_ge? then return Awsm::AST::I32ConstInstruction.new(a >= b ? 1_i32 : 0_i32)
      end

      return nil if a.nan? || b.nan?

      res = case op
            when .f64_add?      then a + b
            when .f64_sub?      then a - b
            when .f64_mul?      then a * b
            when .f64_div?      then a / b
            when .f64_copysign? then Math.copysign(a, b)
            when .f64_min?
              if a == 0.0_f64 && b == 0.0_f64
                (a.unsafe_as(UInt64) & 0x8000_0000_0000_0000_u64) != 0 ? a : b
              else
                a < b ? a : b
              end
            when .f64_max?
              if a == 0.0_f64 && b == 0.0_f64
                (a.unsafe_as(UInt64) & 0x8000_0000_0000_0000_u64) == 0 ? a : b
              else
                a > b ? a : b
              end
            else
              return nil
            end

      res.nan? ? nil : Awsm::AST::F64ConstInstruction.new(res)
    end
  end
end
