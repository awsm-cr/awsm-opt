# Checks that awsm-opt preserves the official WebAssembly core testsuite.
#
#     crystal build --release conformance/optimize.cr -o optimize
#     crystal run conformance/run.cr -- ./optimize
#
# For every script and mode: optimizes each module that the script expects to be valid,
# validates the result with wasm-tools, and runs the whole script in wasmtime with the
# optimized modules in place of the originals. A script that fails in wasmtime even with
# the original modules is a failure as well. There is no list of known failures.
#
# Needs `wasm-tools` and `wasmtime` on PATH (or WASM_TOOLS and WASMTIME).
require "./gate"

MODES = %w(O0 O1 O2 Os Oz gas gas-import)

modes, filter = [] of String, ""
work, jobs = File.join(__DIR__, ".work"), System.cpu_count.to_i
parser = OptionParser.new do |options|
  options.banner = "Usage: run OPTIMIZE [options], where OPTIMIZE is built from conformance/optimize.cr"
  options.on("--mode NAME", "one of #{MODES.join(", ")}; can be repeated (all)") do |name|
    modes << (MODES.includes?(name) ? name : Driver.fail("no mode #{name}"))
  end
  options.on("--filter TEXT", "only scripts whose name contains this") { |text| filter = text }
  options.on("--work DIRECTORY", "where scripts and modules go") { |directory| work = directory }
  options.on("-j N", "processes at a time") { |number| jobs = number.to_i }
end
parser.parse
optimize = File.expand_path(ARGV[0]? || Driver.fail(parser.to_s))
modes = MODES if modes.empty?

Driver.locked(work) do |place|
  scripts = Testsuite.scripts(place, Driver.tool("WASM_TOOLS", "wasm-tools"), jobs).select(&.name.includes?(filter))
  Driver.fail("there are no scripts with #{filter} in their name") if scripts.empty?
  gate = Gate.new(optimize, File.join(place, "optimized"))
  prepared = Driver.map(scripts, jobs) { |script| gate.prepare(script) }
  problems = prepared.compact_map { |some| some.problem.try { |problem| "original #{some.script.name}: #{problem}" } }
  runnable = prepared.count(&.problem.nil?)
  modes.each do |mode|
    results = Driver.map(prepared, jobs) { |some| gate.check(some, mode) }
    puts "%-11s %d modules, %d/%d scripts run, %d scripts failed" % {mode, results.sum(&.modules), runnable, scripts.size, results.count(&.problems.any?)}
    STDOUT.flush
    results.zip(scripts) { |result, script| problems.concat(result.problems.map { |problem| "#{mode} #{script.name}: #{problem}" }) }
  end
  Driver.report(problems)
  puts problems.empty? ? "OK" : "#{problems.size} failures"
  exit 1 unless problems.empty?
end
