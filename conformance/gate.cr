require "awsm-ast/conformance/testsuite"
require "./script"

# Optimizes the modules of scripts and runs these in wasmtime.
class Gate
  FEATURES = "function-references=y,gc=y,exceptions=y,memory64=y,multi-memory=y,tail-call=y,relaxed-simd=y,extended-const=y"
  # What modules import that `gas-import` made.
  COUNTER = %[(module (global (export "gas") (mut i64) (i64.const 0x1000000000000000)))\n(register "awsm")\n]
  TIMEOUT = 1.minute

  # A script whose valid modules are in *directory* as binaries. *problem* is why it fails
  # without any optimization, if it does.
  record Prepared, script : Testsuite::Script, commands : Array(JSON::Any), directory : String, modules : Array(String), problem : String?

  # What a script did after its modules were rewritten.
  record Result, modules : Int32, problems : Array(String)

  @tools : String
  @wasmtime : String

  def initialize(@optimize : String, @directory : String)
    @tools = Driver.tool("WASM_TOOLS", "wasm-tools")
    @wasmtime = Driver.tool("WASMTIME", "wasmtime")
    @passed = Set({Symbol, String}).new
  end

  # Collects the valid modules of a script, and runs it with these.
  def prepare(script : Testsuite::Script) : Prepared
    directory = Driver.empty(File.join(@directory, "original", script.file_name))
    commands = script.commands
    commands.each do |command|
      next unless binary = binary_name(command)
      source, target = File.join(File.dirname(script.json), command["filename"].as_s), File.join(directory, binary)
      # The text of `module quote` has to become binary, too.
      source.ends_with?(".wat") ? Driver.run!(@tools, ["parse", source, "-o", target]) : File.copy(source, target)
    end
    modules = Dir.children(directory).sort!
    Prepared.new(script, commands, directory, modules, run(script, commands, directory))
  end

  # Rewrites the modules of a script, validates them, and runs the script with them unless
  # it fails anyway.
  def check(prepared : Prepared, mode : String) : Result
    directory = Driver.empty(File.join(@directory, mode, prepared.script.file_name))
    problems = [] of String
    execute(@optimize, [mode, prepared.directory, directory]).try { |problem| problems << "optimize: #{problem}" }
    prepared.modules.each do |name|
      path = File.join(directory, name)
      next problems << "missing: #{name}" unless File.exists?(path)
      validate(path).try { |problem| problems << "validate: #{name}: #{problem}" }
    end
    if problems.empty? && prepared.problem.nil?
      prefix = mode == "gas-import" && !prepared.modules.empty? ? COUNTER : ""
      run(prepared.script, prepared.commands, directory, prefix).try { |problem| problems << "run: #{problem}" }
    end
    Result.new(prepared.modules.size, problems)
  end

  # The name of the valid binary module that a command uses, if any.
  private def binary_name(command : JSON::Any) : String?
    return if rejected?(command)
    command["filename"]?.try { |file| "#{File.basename(file.as_s, File.extname(file.as_s))}.wasm" }
  end

  private def rejected?(command : JSON::Any) : Bool
    command["type"].as_s.in?("assert_invalid", "assert_malformed")
  end

  private def validate(path : String) : String?
    once(:validate, File.open(path, &.getb_to_end)) { execute(@tools, ["validate", "--features", "all", path]) }
  end

  # Runs a script in wasmtime with the modules in *directory*. Assertions that a module is
  # rejected are left out, because they concern wasmtime only.
  private def run(script : Testsuite::Script, commands : Array(JSON::Any), directory : String, prefix = "") : String?
    text = Script.new(File.read(script.path), script.name).substitute(commands.size) do |index|
      command = commands[index]
      next :drop if rejected?(command)
      (name = binary_name(command)) ? File.open(File.join(directory, name), &.getb_to_end) : :keep
    end
    return if Script.new(text, script.name).empty?
    text = prefix + text
    once(:run, text.to_slice) do
      path = File.join(directory, "script.wast")
      File.write(path, text)
      execute(@wasmtime, ["wast", "-W", FEATURES, path])
    end
  end

  # Yields unless that has succeeded with the same *data* before.
  private def once(step : Symbol, data : Bytes, & : -> String?) : String?
    key = {step, Digest::SHA256.hexdigest(data)}
    return if @passed.includes?(key)
    problem = yield
    @passed << key unless problem
    problem
  end

  # Runs a program. Returns what is wrong if it fails.
  private def execute(program : String, arguments : Array(String)) : String?
    outcome = Driver.run(program, arguments, timeout: TIMEOUT)
    "#{outcome.ending}: #{(outcome.output + outcome.error).split.join(' ')[0, 400]}" unless outcome.success?
  end
end
