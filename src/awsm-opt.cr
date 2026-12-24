require "awsm-ast"
require "awsm-wasm"
require "awsm-validator"

# Root namespace for the `awsm` pure-Crystal WebAssembly toolkit.
module Awsm
end

require "./awsm/opt/opt_level"
require "./awsm/opt/pass"
require "./awsm/opt/passes/strip_custom_sections"
require "./awsm/opt/passes/constant_folding"
require "./awsm/opt/passes/peephole"
require "./awsm/opt/passes/dead_function_elimination"
require "./awsm/opt/passes/gas_metering"
require "./awsm/opt/pipeline"
