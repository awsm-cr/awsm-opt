module Awsm::Opt
  # Local algebraic, stack, and dead-code peephole optimizer.
  #
  # Performs semantics-preserving local rewrites across every function body and
  # nested control block:
  # - Removes `nop` instructions
  # - Eliminates algebraic identities (`x + 0`, `x - 0`, `x | 0`, `x ^ 0`,
  #   `x * 1`, `x / 1`, `x & -1`, `x << 0`, `x >> 0`, `rotl/rotr 0`) for `i32` and `i64`
  # - Eliminates side-effect-free value producers immediately followed by `drop`
  # - Fuses `local.set $x; local.get $x` into `local.tee $x`
  # - Eliminates double float negation (`f32.neg; f32.neg`, `f64.neg; f64.neg`)
  # - Simplifies redundant `i32.eqz; i32.eqz` before `br_if`/`if` and triple `i32.eqz`
  # - Eliminates redundant reinterpret round-trips (`i32 <-> f32`, `i64 <-> f64`)
  # - Trims unreachable dead code after unconditional control transfers (`unreachable`,
  #   `br`, `br_table`, `return`, `return_call*`) up to the end of the enclosing block
  #
  # ```
  # pass = Awsm::Opt::PeepholePass.new
  # result = pass.run(mod)
  # result.changes # => number of peephole simplifications applied
  # ```
  class PeepholePass < Pass
    # Returns `"peephole"`.
    def name : String
      "peephole"
    end

    # Applies peephole simplifications across all defined functions in *mod*.
    #
    # - *mod* : The WebAssembly module AST to transform in-place.
    #
    # Returns a `PassResult` reporting the number of simplifications applied.
    def run(mod : Awsm::AST::Module) : PassResult
      changes = 0
      mod.functions.each_with_index do |func, idx|
        new_body, delta = optimize_expression(func.body)
        if delta > 0
          mod.functions[idx] = Awsm::AST::Function.new(func.type_idx, func.locals, new_body)
          changes += delta
        end
      end

      PassResult.new(name, changes > 0, changes)
    end

    private def optimize_expression(expr : Awsm::AST::Expression) : {Awsm::AST::Expression, Int32}
      result = Array(Awsm::AST::Instruction).new(expr.size)
      changes = 0
      i = 0

      while i < expr.size
        inst = expr[i]
        i += 1

        # 1. Remove explicit `nop` instructions (only SimpleInstruction, not extended FC/GC/SIMD nodes).
        if inst.is_a?(Awsm::AST::SimpleInstruction) && inst.opcode.nop?
          changes += 1
          next
        end

        # 2. Recursively optimize structured control blocks.
        case inst
        when Awsm::AST::BlockInstruction
          new_body, delta = optimize_expression(inst.body)
          if delta > 0
            result << Awsm::AST::BlockInstruction.new(inst.opcode, inst.block_type, new_body)
            changes += delta
          else
            result << inst
          end
          next
        when Awsm::AST::IfInstruction
          # Strip redundant `i32.eqz; i32.eqz` directly feeding `if`.
          if strip_double_eqz?(result)
            changes += 1
          end
          new_then, then_delta = optimize_expression(inst.then_body)
          new_else, else_delta = optimize_expression(inst.else_body)
          delta = then_delta + else_delta
          if delta > 0
            result << Awsm::AST::IfInstruction.new(inst.block_type, new_then, new_else)
            changes += delta
          else
            result << inst
          end
          next
        when Awsm::AST::TryTableInstruction
          new_body, delta = optimize_expression(inst.body)
          if delta > 0
            result << Awsm::AST::TryTableInstruction.new(inst.block_type, inst.catches, new_body)
            changes += delta
          else
            result << inst
          end
          next
        when Awsm::AST::BrInstruction
          if inst.opcode.br_if? && strip_double_eqz?(result)
            changes += 1
          end
          result << inst
          if inst.opcode.br? && i < expr.size
            changes += expr.size - i
            break
          end
          next
        when Awsm::AST::BrTableInstruction,
             Awsm::AST::ReturnCallInstruction,
             Awsm::AST::ReturnCallIndirectInstruction,
             Awsm::AST::ReturnCallRefInstruction
          result << inst
          if i < expr.size
            changes += expr.size - i
            break
          end
          next
        end

        # 3. `local.set $x; local.get $x` -> `local.tee $x`
        if inst.is_a?(Awsm::AST::VarInstruction) && inst.opcode.local_get?
          if (prev = result.last?) && prev.is_a?(Awsm::AST::VarInstruction) &&
             prev.opcode.local_set? && prev.index == inst.index
            result[-1] = Awsm::AST::VarInstruction.new(Awsm::AST::Opcode::LocalTee, inst.index)
            changes += 1
            next
          end
        end

        # 4. SimpleInstruction patterns
        if inst.is_a?(Awsm::AST::SimpleInstruction)
          op = inst.opcode

          # 4a. Dead-tail trimming after `unreachable` or `return`.
          if op.unreachable? || op.return?
            result << inst
            if i < expr.size
              changes += expr.size - i
              break
            end
            next
          end

          # 4b. Side-effect-free value producer followed by `drop`.
          if op.drop? && (prev = result.last?) && pure_value_producer?(prev)
            result.pop
            changes += 1
            next
          end

          # 4c. Algebraic identities with a preceding constant operand.
          if eliminate_algebraic_identity?(result, op)
            changes += 1
            next
          end

          # 4d. Double negation, triple eqz, and redundant reinterpret round-trips.
          if eliminate_redundant_unary?(result, op)
            changes += 1
            next
          end
        end

        result << inst
      end

      {result, changes}
    end

    private def pure_value_producer?(inst : Awsm::AST::Instruction) : Bool
      case inst
      when Awsm::AST::I32ConstInstruction,
           Awsm::AST::I64ConstInstruction,
           Awsm::AST::F32ConstInstruction,
           Awsm::AST::F64ConstInstruction,
           Awsm::AST::RefNullInstruction,
           Awsm::AST::RefFuncInstruction
        true
      when Awsm::AST::VarInstruction
        inst.opcode.local_get? || inst.opcode.global_get?
      else
        false
      end
    end

    private def strip_double_eqz?(result : Array(Awsm::AST::Instruction)) : Bool
      return false if result.size < 2
      a = result[-2]
      b = result[-1]
      if a.is_a?(Awsm::AST::SimpleInstruction) && a.opcode.i32_eqz? &&
         b.is_a?(Awsm::AST::SimpleInstruction) && b.opcode.i32_eqz?
        result.pop
        result.pop
        true
      else
        false
      end
    end

    private def eliminate_algebraic_identity?(result : Array(Awsm::AST::Instruction), op : Awsm::AST::Opcode) : Bool
      prev = result.last?
      return false unless prev

      case prev
      when Awsm::AST::I32ConstInstruction
        v = prev.value
        if v == 0_i32 && (op.i32_add? || op.i32_sub? || op.i32_or? || op.i32_xor? ||
           op.i32_shl? || op.i32_shr_s? || op.i32_shr_u? || op.i32_rotl? || op.i32_rotr?)
          result.pop
          return true
        elsif v == 1_i32 && (op.i32_mul? || op.i32_div_s? || op.i32_div_u?)
          result.pop
          return true
        elsif v == -1_i32 && op.i32_and?
          result.pop
          return true
        end
      when Awsm::AST::I64ConstInstruction
        v = prev.value
        if v == 0_i64 && (op.i64_add? || op.i64_sub? || op.i64_or? || op.i64_xor? ||
           op.i64_shl? || op.i64_shr_s? || op.i64_shr_u? || op.i64_rotl? || op.i64_rotr?)
          result.pop
          return true
        elsif v == 1_i64 && (op.i64_mul? || op.i64_div_s? || op.i64_div_u?)
          result.pop
          return true
        elsif v == -1_i64 && op.i64_and?
          result.pop
          return true
        end
      end

      false
    end

    private def eliminate_redundant_unary?(result : Array(Awsm::AST::Instruction), op : Awsm::AST::Opcode) : Bool
      prev = result.last?
      return false unless prev.is_a?(Awsm::AST::SimpleInstruction)
      prev_op = prev.opcode

      # Double float negation: f32.neg; f32.neg -> nothing
      if (op.f32_neg? && prev_op.f32_neg?) || (op.f64_neg? && prev_op.f64_neg?)
        result.pop
        return true
      end

      # Triple i32.eqz: i32.eqz; i32.eqz; i32.eqz -> i32.eqz
      if op.i32_eqz? && result.size >= 2
        prev2 = result[-2]
        if prev_op.i32_eqz? && prev2.is_a?(Awsm::AST::SimpleInstruction) && prev2.opcode.i32_eqz?
          result.pop
          return true
        end
      end

      # Redundant reinterpret round-trips
      if (prev_op.i32_reinterpret_f32? && op.f32_reinterpret_i32?) ||
         (prev_op.f32_reinterpret_i32? && op.i32_reinterpret_f32?) ||
         (prev_op.i64_reinterpret_f64? && op.f64_reinterpret_i64?) ||
         (prev_op.f64_reinterpret_i64? && op.i64_reinterpret_f64?)
        result.pop
        return true
      end

      false
    end
  end
end
