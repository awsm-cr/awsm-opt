# Checks with random modules that awsm-opt changes nothing but size and speed.
#
# A third of the modules comes from `wasm-tools smith`, a third from awsm's
# `Generators::Dense`, and a third from `Generators::Patterns`, which writes what the
# passes look for. Each is rewritten in several ways (see fuzz.cr). The results have to be
# valid for wasm-tools, keep the names of functions, and do the same as the original in
# awsm: return the same, trap for the same reason, and leave the same behind. A sample of
# the calls is repeated in wasmtime with the rewritten module.
#
# Modules depend only on --seed. Needs `wasm-tools` and `wasmtime` on PATH (or WASM_TOOLS
# and WASMTIME), and a checkout of awsm, called that, in a directory of CRYSTAL_PATH.
require "awsm-ast/conformance/driver"
require "awsm/conformance/random_modules"
require "awsm/conformance/wasmtime"
require "./generators/patterns"

FEATURES = "wasm3,threads"
# How fuzz.cr rewrites each module.
MODES = %w(O1 O2 Oz gas peephole dead-code gas-Oz)
# Those that may drop the names of functions.
NAMELESS = %w(Oz gas-Oz)
# Modules for each process.
BATCH = 10

seed, count, sample, jobs = 1, 1000, 500, System.cpu_count.to_i
work = File.join(__DIR__, ".work", "fuzz")
parser = OptionParser.new do |options|
  options.banner = "Usage: run_fuzz RUNNER [options], where RUNNER is built from conformance/fuzz.cr"
  options.on("--seed N", "number of the first module (1)") { |number| seed = number.to_i }
  options.on("--count N", "modules to generate (1000)") { |number| count = number.to_i }
  options.on("--sample N", "calls to repeat in wasmtime (500)") { |number| sample = number.to_i }
  options.on("--work DIRECTORY", "where the modules go") { |directory| work = directory }
  options.on("-j N", "processes at a time") { |number| jobs = number.to_i }
end
parser.parse
runner = File.expand_path(ARGV[0]? || Driver.fail(parser.to_s))
TOOLS = Driver.tool("WASM_TOOLS", "wasm-tools")
wasmtime = Wasmtime.new(Driver.tool("WASMTIME", "wasmtime"))

def patterns?(number : Int32) : Bool
  number % 3 == 0
end

# Writes module *number*.
def make(directory : String, number : Int32) : String
  # That of awsm alternates between its two kinds.
  return RandomModules.new(TOOLS).write(directory, number) unless patterns?(number)
  path = File.join(directory, "#{number}.wasm")
  Driver.run!(TOOLS, ["parse", "-", "-o", path], input: Generators::Patterns.module(number, Driver.random("patterns", number)))
  path
end

# Has awsm rewrite and run *files*. Returns its calls and what went wrong.
def rewrite(runner : String, output : String, files : Array(String)) : {Array(Wasmtime::Call), Array(String)}
  outcome = Driver.run(runner, [output] + files, timeout: 2.minutes)
  calls, problems = [] of Wasmtime::Call, [] of String
  done = Set(String).new
  outcome.output.each_line do |line|
    fields = line.split('\t')
    case fields[0]
    when "DONE" then done << fields[1]
    when "DIFF" then problems << line
    else             calls << Wasmtime::Call.new(fields[0], fields[1], fields[2], fields[3]) if fields.size == 4
    end
  end
  missing = files.find { |file| !done.includes?(file) }
  if missing || !outcome.success?
    problems << "#{missing || files.last}: runner stopped, #{outcome.ending}: #{outcome.error[-500..]? || outcome.error}"
  end
  {calls, problems}
end

# What is wrong with module *number* after it was rewritten, or with the names in it.
def problem(output : String, number : Int32, mode : String) : String?
  path = File.join(output, "#{number}.#{mode}.wasm")
  return "#{path}: was not written" unless File.exists?(path)
  outcome = Driver.run(TOOLS, ["validate", "--features", FEATURES, path], timeout: 1.minute)
  return "#{path}: wasm-tools: #{outcome.ending} #{outcome.error.split.join(' ')[0, 300]}" unless outcome.success?
  # The others have no names.
  return if !patterns?(number) || NAMELESS.includes?(mode)
  exports = Driver.run(TOOLS, ["print", path], timeout: 1.minute).output.scan(/\(export "(f\d+)" \(func (\S+)\)\)/)
  wrong = exports.reject { |export| export[2] == "$#{export[1]}" }
  "#{path}: functions have the wrong names: #{wrong.join(", ", &.[0])}" if exports.empty? || !wrong.empty?
end

Driver.locked(work) do |place|
  output = Driver.empty(File.join(place, "optimized"))
  numbers = (seed...seed + count).to_a
  files = Driver.map(numbers, jobs) { |number| make(place, number) }
  results = Driver.map(files.each_slice(BATCH).to_a, jobs) { |batch| rewrite(runner, output, batch) }
  calls, problems = results.flat_map(&.[0]), results.flat_map(&.[1])
  rewritten = numbers.flat_map { |number| MODES.map { |mode| {number, mode} } }
  problems.concat(Driver.map(rewritten, jobs) { |number, mode| problem(output, number, mode) }.compact)
  random = Driver.random("sample", seed)
  # Both kinds of outcomes matter, and traps are fewer.
  trapped, returned = calls.partition(&.trap?)
  chosen = trapped.sample(sample // 3, random)
  chosen += returned.sample(sample - chosen.size, random)
  compared = Driver.map(chosen, jobs) { |call| wasmtime.compare(call) }
  problems.concat(compared.compact_map(&.[1]))
  Driver.report(problems)
  puts "#{files.size} modules rewritten to #{Dir.children(output).size}, #{calls.size} calls, #{problems.size} failures, seed #{seed}"
  outcomes = compared.map(&.[0]).tally
  puts "wasmtime: #{outcomes.to_a.sort_by { |_, number| -number }.join(", ") { |outcome, number| "#{number} #{outcome}" }}"
  Driver.fail("nothing was compared") unless outcomes.has_key?("same")
  exit 1 unless problems.empty?
end
