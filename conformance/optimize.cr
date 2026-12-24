# Rewrites every module of a directory.
#
#   optimize MODE INPUT_DIR OUTPUT_DIR
#
# Writes each `*.wasm` of INPUT_DIR to OUTPUT_DIR under the same name after
# optimization. MODE is an optimization level, `gas` or `gas-import`. Prints a
# line for each module that could not be rewritten, and fails if there was one.
require "../src/awsm-opt"

mode, input, output = ARGV
failed = false
Dir.children(input).sort!.each do |file|
  next unless file.ends_with?(".wasm")
  mod = Awsm::Binary::Parser.parse(File.read(File.join(input, file)).to_slice)
  case mode
  when "gas"        then Awsm::Opt::GasMeteringPass.new(initial_gas: 1_i64 << 60).run(mod)
  when "gas-import" then Awsm::Opt::GasMeteringPass.imported("awsm", "gas").run(mod)
  else                   Awsm::Opt.optimize(mod, Awsm::Opt::OptLevel.parse(mode), validate: false)
  end
  File.write(File.join(output, file), Awsm::Binary::Encoder.encode(mod))
rescue ex
  failed = true
  puts "#{file}\t#{ex.class}: #{ex.message.try(&.lines.first?)}"
end
exit 1 if failed
