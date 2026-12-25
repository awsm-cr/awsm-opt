# Optimizes modules and compares what they do before and after. Driven by run_fuzz.cr.
#
#   fuzz OUTPUT_DIR MODULE...
#
# Prints lines with tabs between their fields. A call of a function: the module,
# after optimization, the function, the arguments, and the result. DIFF: the module,
# the mode, and what is wrong. DONE: the module.
require "awsm"
require "awsm-opt"
include Awsm

# How modules are rewritten. run_fuzz.cr has a list of these as well. The last three run passes alone or in another order.
MODES = {
  "O1"        => ->(mod : AST::Module) { Opt.optimize(mod, Opt::OptLevel::O1); nil },
  "O2"        => ->(mod : AST::Module) { Opt.optimize(mod, Opt::OptLevel::O2); nil },
  "Oz"        => ->(mod : AST::Module) { Opt.optimize(mod, Opt::OptLevel::Oz); nil },
  "gas"       => ->(mod : AST::Module) { Opt::GasMeteringPass.new(initial_gas: 1_i64 << 60).run(mod); nil },
  "peephole"  => ->(mod : AST::Module) { Opt::PeepholePass.new.run(mod); nil },
  "dead-code" => ->(mod : AST::Module) { Opt::DeadCodeEliminationPass.new.run(mod); nil },
  "gas-Oz"    => ->(mod : AST::Module) { Opt::GasMeteringPass.new(initial_gas: 1_i64 << 60).run(mod); Opt.optimize(mod, Opt::OptLevel::Oz); nil },
}

LIMITS  = Runtime::ExecutionLimits.new(max_instructions: 100_000_000_u64, max_memory_pages: 100_u64, max_table_elements: 100_000_u64, max_array_size: 1_u64 << 20)
NUMBERS = {0_u64, 1_u64, UInt64::MAX, 0x8000000080000000_u64, 0x7fffffff7fffffff_u64}

def argument(type : Types::ValueType, random : Random) : Awsm::Value?
  bits = random.rand(2) == 0 ? random.rand(200_u64) : NUMBERS.sample(random)
  case type
  when .i32?  then Awsm::Value.i32(bits.to_i32!)
  when .i64?  then Awsm::Value.i64(bits.to_i64!)
  when .f32?  then Awsm::Value.f32({-0_f32, 1.5_f32, Float32::INFINITY, bits.to_f32}.sample(random))
  when .f64?  then Awsm::Value.f64({-0_f64, 1.5, Float64::INFINITY, bits.to_f64}.sample(random))
  when .v128? then Awsm::Value.v128(Runtime::V128.new(bits, random.rand(UInt64)))
  end
end

def show(value : Awsm::Value) : String
  case value.kind
  when .i32?  then "i32:#{value.as_i32.to_u32!}"
  when .i64?  then "i64:#{value.as_i64.to_u64!}"
  when .f32?  then value.as_f32.nan? ? "f32:nan" : "f32:#{value.as_f32.unsafe_as(UInt32)}"
  when .f64?  then value.as_f64.nan? ? "f64:nan" : "f64:#{value.as_f64.unsafe_as(UInt64)}"
  when .v128? then "v128:#{value.high_bits.to_u128 << 64 | value.low_bits}"
  else             value.null? ? "ref:null" : "ref:#{value.kind}"
  end
end

# What a call may have changed, as far as the exports of *original* show it.
def state(instance : Runtime::ModuleInstance, original : AST::Module) : String
  original.exports.compact_map do |export|
    case item = instance.export?(export.name)
    when Runtime::Global then show(item.value)
    when Runtime::Table  then item.size.to_s
    when Runtime::Memory
      bytes = Bytes.new(item.byte_size.to_i)
      item.read(0, bytes)
      "#{bytes.size} #{bytes.hash}"
    end
  end.join(' ')
end

def instantiate(mod : AST::Module) : Runtime::ModuleInstance
  Runtime::ModuleInstance.new(Runtime::Store.new, Runtime::CompiledModule.new(mod), Runtime::Linker.new, LIMITS)
end

record Call, name : String, arguments : Array(Awsm::Value)

# What happens in each call, or nil where that depends on more than the module:
# how much fits on the stack.
def outcomes(mod : AST::Module, original : AST::Module, calls : Array(Call)) : Array({String, String}?)
  compiled = Runtime::CompiledModule.new(mod)
  calls.map do |call|
    instance = Runtime::ModuleInstance.new(Runtime::Store.new, compiled, Runtime::Linker.new, LIMITS)
    result = begin
      instance.call(call.name, call.arguments).map { |value| show(value) }.join(' ')
    rescue Runtime::WasmException
      "exception"
    rescue Runtime::GasExhausted
      next
    rescue error : Error::Trap
      next if error.message.try(&.ends_with?("exhausted"))
      "trap #{error.message}"
    end
    {result, state(instance, original)}
  end
end

def instantiation(mod : AST::Module) : String
  instantiate(mod)
  "works"
rescue error : Error::Base | Runtime::WasmException
  "#{error.class}: #{error.message}"
end

def calls(mod : AST::Module, random : Random) : Array(Call)
  instance = instantiate(mod)
  mod.exports.select(&.kind.function?).flat_map do |export|
    type = instance.export?(export.name).as(Runtime::Function).type
    Array.new(3) { Call.new(export.name, type.params.types.map { |param| argument(param, random) || return [] of Call }) }
  end
end

def check(output : String, file : String) : Nil
  bytes = File.open(file, &.getb_to_end)
  original = Binary::Parser.parse(bytes)
  random = Random.new(File.basename(file, ".wasm").to_u64)
  start = instantiation(original)
  calls = start == "works" ? calls(original, random) : [] of Call
  expected = outcomes(original, original, calls)
  MODES.each do |mode, rewrite|
    mod = Binary::Parser.parse(bytes)
    rewrite.call(mod)
    encoded = Binary::Encoder.encode(mod)
    path = File.join(output, "#{File.basename(file, ".wasm")}.#{mode}.wasm")
    File.write(path, encoded)
    mod = Binary::Parser.parse(encoded)
    Validation::Validator.validate(mod)
    next puts "DIFF\t#{path}\t#{mode}\tinstantiation: #{instantiation(mod)}, not #{start}" unless instantiation(mod) == start
    outcomes(mod, original, calls).zip(expected, calls) do |found, wanted, call|
      next unless found && wanted
      arguments = call.arguments.map { |value| show(value) }.join(' ')
      puts "#{path}\t#{call.name}\t#{arguments}\t#{wanted[0]}"
      puts "DIFF\t#{path}\t#{mode}\t#{call.name} (#{arguments}): #{found}, not #{wanted}" unless found == wanted
    end
  rescue error
    puts "DIFF\t#{file}\t#{mode}\t#{error.class}: #{error.message}"
  end
end

output = ARGV.shift
ARGV.each do |file|
  check(output, file)
rescue error
  puts "DIFF\t#{file}\t\t#{error.class}: #{error.message}"
ensure
  puts "DONE\t#{file}"
  STDOUT.flush
end
