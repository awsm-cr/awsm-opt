require "random"

module Generators
  # Generates modules full of what awsm-opt rewrites: constant expressions with the numbers
  # that are easy to get wrong, identities, dead code, and definitions that nothing uses.
  #
  # Bits of a NaN that arithmetic produced may differ between machines. Such values are
  # "loose" here, and only used where their bits cannot be seen.
  module Patterns
    EDGES = {
      "i32" => %w(0 1 -1 2 7 31 32 33 -2147483648 2147483647 255 -128 65535),
      "i64" => %w(0 1 -1 2 63 64 65 -9223372036854775808 9223372036854775807 4294967295 4294967296 9007199254740993 -128),
      "f32" => %w(0 -0 1 -1 0.5 -0.5 1.5 2.5 -2.5 0x1p-149 0x1.fffffep+127 16777217 inf -inf nan -nan nan:0x200000 -nan:0x7fffff 4294967296),
      "f64" => %w(0 -0 1 -1 0.5 -0.5 1.5 2.5 -2.5 0x1p-1074 0x1.fffffffffffffp+1023 0x1.fffffefffffffp+127 0x1.ffffffp+127 0x1p-150
        9007199254740993 inf -inf nan -nan nan:0x4000000000000 18446744073709551616),
    }
    TYPES         = EDGES.keys
    INT           = %w(add sub mul div_s div_u rem_s rem_u and or xor shl shr_s shr_u rotl rotr)
    COMPARE       = %w(eq ne lt_s lt_u gt_s gt_u le_s le_u ge_s ge_u)
    FLOAT         = %w(add sub mul div min max copysign)
    FLOAT_COMPARE = %w(eq ne lt gt le ge)
    IDENTITIES    = { {"0", %w(add sub or xor shl shr_s shr_u rotl rotr)}, {"1", %w(mul div_s div_u)}, {"-1", %w(and)} }

    USELESS = ["nop", "i32.const 1 drop", "local.get $f640 drop", "ref.func $f0 drop", "ref.null func drop", "global.get $i64 drop",
               "nop nop", "f32.const nan drop", "ref.null $node drop"]
    # What makes an `i32` of objects and tables.
    OBJECTS = ["struct.new_default $node ref.test (ref $node)", "i32.const 3 i32.const 4 array.new $numbers array.len",
               "i32.const 0 i32.const 4 array.new_data $numbers $bytes array.len", "i32.const 9 ref.i31 i31.get_s",
               "ref.null $node ref.is_null", "i32.const 5 i32.const 0 call_indirect $used (type $plain)", "ref.func $f0 ref.test (ref $plain)"]

    # The text of module *number*. Exported functions have the same name as their identifier.
    def self.module(number : Int32, random : Random) : String
      functions = functions(random)
      fields = definitions(random, functions.size)
      functions << "(func $spare (param i32) (result i32) local.get 0)"
      if random.rand < 0.3
        functions << "(func $begin (global.set $i32 (i32.add (i32.const 1) (i32.const 2))))"
        fields << "(start $begin)"
      end
      "(module ;; #{number}\n  #{(fields + functions.shuffle(random)).join("\n  ")})\n"
    end

    # Everything but functions. Names that begin with `$unused` are used by nothing.
    private def self.definitions(random : Random, functions : Int32) : Array(String)
      sometimes = ->(text : String) { random.next_bool ? text : nil }
      [
        "(type $plain (func (param i32) (result i32)))",
        "(rec (type $unused_a (func (param (ref null $unused_b)))) (type $unused_b (struct (field (ref null $unused_a)))))",
        sometimes.call("(type $unused_c (struct (field i64)))"),
        "(rec (type $node (sub (struct (field (mut i32)) (field (ref null $node))))) (type $numbers (array (mut i32))))",
        sometimes.call("(memory $unused_m 1)"),
        "(memory $small 1)", "(memory $wide i64 1)",
        sometimes.call("(table $unused_t 3 funcref)"),
        "(table $used 4 funcref)", "(tag $unused_tag (param f32))", "(tag $number (param i32))",
        sometimes.call("(global $unused_g i32 (i32.const 4))"),
        "(global $i32 (mut i32) (i32.const 3))", "(global $i64 (mut i64) (i64.const -7))", "(global $unused_r funcref (ref.func $spare))",
        sometimes.call(%q[(data $unused_d "gone")]),
        %q[(data $bytes "\01\02\03\04\05\06\07\08\09\0a\0b\0c\0d\0e\0f\10\11\12\13")], %q[(data (memory $small) (i32.const 8) "abcdefgh")],
        sometimes.call("(elem $unused_e func $spare)"),
        "(elem (table $used) (i32.const 0) func $spare)", "(elem declare func #{(0...functions).join(' ') { |index| "$f#{index}" }})",
        %q[(export "i32" (global $i32))], %q[(export "i64" (global $i64))], %q[(export "small" (memory $small))], %q[(export "wide" (memory $wide))],
      ].compact
    end

    # Functions only call those before them, so that all of them end. The last one may
    # return something else than the others, which all have type `$plain`.
    private def self.functions(random : Random) : Array(String)
      functions = [] of String
      count = random.rand(3..8)
      count.times do |index|
        result = index == 0 || random.rand < 0.6 ? "i32" : TYPES.sample(random)
        plain = result == "i32"
        exported = random.rand < 0.8 || index == count - 1 || !plain
        functions << function(random, index, result, exported)
        break unless plain
      end
      functions
    end

    private def self.function(random : Random, index : Int32, result : String, exported : Bool) : String
      body = Body.new(random, callees: result == "i32" ? index : 0)
      body.fill({3, 10, 30}.sample(random))
      body.finish(result)
      ending = {nil, nil, "return i32.const 1 i32.const 2 i32.add drop unreachable", "unreachable"}.sample(random) if random.rand < 0.3
      String.build do |io|
        io << "(func $f" << index << ' '
        io << %[(export "f#{index}") ] if exported
        io << "(type $plain) " if result == "i32"
        io << "(param $i320 i32) (result " << result << ") "
        TYPES.each { |type| 2.times { |number| io << "(local $#{type}#{number} #{type}) " unless type == "i32" && number == 0 } }
        io << "(local $value i32)\n    "
        body.lines << ending if ending
        body.lines.join(io, "\n    ")
        io << ')'
      end
    end

    # Writes instructions while keeping track of the stack.
    class Body
      private record Entry, type : String, loose : Bool = false do
        def float? : Bool
          type.starts_with?('f')
        end

        # The bits of its type, as a text.
        def width : String
          type[1..]
        end
      end

      # Bodies inside of others do not go deeper than this.
      DEPTH = 3

      getter lines = [] of String

      # Calls only the first *callees* functions.
      def initialize(@random : Random, @callees : Int32, @depth = 0)
        @stack = [] of Entry
      end

      # Adds *count* steps, most of which are several instructions.
      def fill(count : Int32) : Nil
        count.times do
          case @random.rand(17)
          when 0    then constant
          when 1..3 then binary
          when 4..6 then unary
          when 7    then twice
          when 8    then identity
          when 9    then local_get
          when 10   then local_set
          when 11   then global_access
          when 12   then memory
          when 13   then @lines << USELESS.sample(@random)
          when 14   then call
          when 15   then add(OBJECTS.sample(@random), "i32")
          else           nested
          end
        end
      end

      # Leaves one value of type *result*, or nothing.
      def finish(result : String?) : Nil
        kept = false
        while entry = @stack.pop?
          if entry.type == result && !kept
            @lines << "local.set $#{result}0"
            kept = true
          else
            @lines << "drop"
          end
        end
        return unless result
        kept ? (@lines << "local.get $#{result}0") : constant(result)
      end

      # Adds an instruction whose result is of *type*.
      private def add(text : String, type : String, loose = false) : Nil
        @lines << text
        @stack << Entry.new(type, loose)
      end

      # The value on top of the stack, after making one if there is none.
      private def top : Entry
        constant if @stack.empty?
        @stack.last
      end

      private def top?(type : String) : Bool
        @stack.last?.try(&.type) == type
      end

      private def constant(type : String = TYPES.sample(@random)) : Nil
        add("#{type}.const #{EDGES[type].sample(@random)}", type)
      end

      # A local may hold any NaN.
      private def local_get(type : String = TYPES.sample(@random)) : Nil
        add("local.get #{local(type)}", type, loose: type.starts_with?('f'))
      end

      private def local(type : String) : String
        "$#{type}#{@random.rand(2)}"
      end

      private def binary : Nil
        type = TYPES.sample(@random)
        if @random.rand < 0.7 || !top?(type)
          @random.rand < 0.7 ? constant(type) : local_get(type)
        end
        constant(type)
        loose = {@stack.pop, @stack.pop}.any?(&.loose)
        names, comparisons = type.starts_with?('i') ? {INT, COMPARE} : {FLOAT, FLOAT_COMPARE}
        name = (names + comparisons).sample(@random)
        compares = comparisons.includes?(name)
        arithmetic = names == FLOAT && name != "copysign"
        add("#{type}.#{name}", compares ? "i32" : type, loose: !compares && (loose || arithmetic))
      end

      private def unary : Nil
        top
        entry = @stack.pop
        name, result, loose = (entry.float? ? float_operations(entry) : integer_operations(entry)).sample(@random)
        add(name, result, loose)
      end

      # Instructions with one operand, what they return, and whether that is loose. What
      # awsm-opt has more rules for is there several times.
      private def integer_operations(entry : Entry) : Array({String, String, Bool})
        type = entry.type
        all = %w(clz ctz popcnt extend8_s extend16_s).map { |name| {"#{type}.#{name}", type, false} }
        3.times { all << {"#{type}.eqz", "i32", false} << {"f#{entry.width}.reinterpret_#{type}", "f#{entry.width}", false} }
        {"f32", "f64"}.each { |float| {'s', 'u'}.each { |sign| all << {"#{float}.convert_#{type}_#{sign}", float, false} } }
        if type == "i64"
          all << {"i32.wrap_i64", "i32", false} << {"i64.extend32_s", "i64", false}
        else
          all << {"i64.extend_i32_s", "i64", false} << {"i64.extend_i32_u", "i64", false}
        end
      end

      private def float_operations(entry : Entry) : Array({String, String, Bool})
        type = entry.type
        all = %w(ceil floor trunc nearest sqrt).map { |name| {"#{type}.#{name}", type, true} }
        %w(abs neg neg neg).each { |name| all << {"#{type}.#{name}", type, entry.loose} }
        all << (type == "f32" ? {"f64.promote_f32", "f64", true} : {"f32.demote_f64", "f32", true})
        {"i32", "i64"}.each { |int| {'s', 'u'}.each { |sign| all << {"#{int}.trunc_sat_#{type}_#{sign}", int, false} } }
        all << {"i32.trunc_#{type}_s", "i32", false}
        3.times { all << {"i#{entry.width}.reinterpret_#{type}", "i#{entry.width}", false} } unless entry.loose
        all
      end

      # Pairs of instructions that undo each other.
      private def twice : Nil
        entry = top
        type, width = entry.type, entry.width
        if entry.float?
          if entry.loose || @random.next_bool
            2.times { @lines << "#{type}.neg" }
          else
            @lines << "i#{width}.reinterpret_#{type}" << "#{type}.reinterpret_i#{width}"
          end
        elsif @random.next_bool
          @lines << "f#{width}.reinterpret_#{type}" << "#{type}.reinterpret_f#{width}"
        else
          @stack.pop
          add("#{type}.eqz", "i32")
          @random.rand(4).times { @lines << "i32.eqz" }
        end
      end

      private def identity : Nil
        type = {"i32", "i64"}.sample(@random)
        local_get(type) unless top?(type)
        number, names = IDENTITIES.sample(@random)
        @lines << "#{type}.const #{number}" << "#{type}.#{names.sample(@random)}"
      end

      private def local_set : Nil
        top
        type = @stack.pop.type
        name = local(type)
        @lines << "local.set #{name}"
        add("local.get #{@random.rand < 0.8 ? name : local(type)}", type, loose: type.starts_with?('f'))
      end

      private def global_access : Nil
        type = {"i32", "i64"}.sample(@random)
        if top?(type)
          @stack.pop
          @lines << "global.set $#{type}"
        else
          add("global.get $#{type}", type)
        end
      end

      private def memory : Nil
        name, address = { {"$small", "i32"}, {"$wide", "i64"} }.sample(@random)
        if top?("i32") && @random.rand < 0.7
          @stack.pop
          @lines << "local.set $value" << "#{address}.const #{{0, 8, 65532, 65533, -1}.sample(@random)}"
          @lines << "local.get $value" << "i32.store #{name} offset=#{{0, 4}.sample(@random)}"
        else
          @lines << "#{address}.const #{{0, 8, 65532}.sample(@random)}"
          add("i32.load#{{"", "8_s", "16_u"}.sample(@random)} #{name}", "i32")
        end
      end

      private def call : Nil
        return if @callees == 0
        function = "$f#{@random.rand(@callees)}"
        if @random.next_bool
          @lines << "local.get $i320 call #{function}" << "local.set $value"
        else
          @lines << "ref.func #{function}" << "drop"
        end
      end

      # A block, loop, if or try_table, which gets nothing and returns one value or none.
      private def nested : Nil
        return if @depth > DEPTH
        kind = {"block", "loop", "if", "if", "try_table", "tail"}.sample(@random)
        return try_table if kind == "try_table"
        result = ([nil] + TYPES).sample(@random)
        if kind == "if"
          @lines << "local.get $i320"
          @random.rand(4).times { @lines << "i32.eqz" }
        end
        @lines << "#{kind == "tail" ? "block" : kind}#{" (result #{result})" if result}"
        inside(@random.rand(8), result)
        leave(result) if kind != "loop" && (kind == "tail" || @random.rand < 0.2)
        if kind == "if"
          @lines << "else"
          inside(@random.rand(4), result)
        end
        @lines << "end"
        @stack << Entry.new(result, loose: result.starts_with?('f')) if result
      end

      private def inside(count : Int32, result : String?, depth = @depth + 1) : Nil
        body = Body.new(@random, @callees, depth)
        body.fill(count)
        body.finish(result)
        @lines.concat(body.lines)
      end

      # Leaves a block, mostly with instructions after that which never run.
      private def leave(result : String?) : Nil
        branch = {"br 0", "br 0", "i32.const 0 br_table 0 0", "i32.const 1 br_if 0"}.sample(@random)
        @lines << branch
        return if branch.includes?("br_if")
        inside(@random.rand(5), result, depth: DEPTH + 1)
        case @random.rand(3)
        when 0 then @lines << "unreachable"
        when 1 then @lines << "ref.func $f0" << "drop"
        end
      end

      private def try_table : Nil
        @lines << "block (result i32)" << "try_table (catch $number 0)"
        inside(@random.rand(6), nil)
        @lines << "i32.const 5 throw $number i32.const 1 i32.add drop" if @random.next_bool
        add("end i32.const 3 end", "i32")
      end
    end
  end
end
