require "awsm-ast"
require "awsm-wasm"
require "awsm-validator"

require "./awsm/opt/errors"
require "./awsm/opt/module/index_walker"
require "./awsm/opt/module/renumbering"
require "./awsm/opt/module/name_section"
require "./awsm/opt/module/metadata"
require "./awsm/opt/module/liveness"
require "./awsm/opt/opt_level"
require "./awsm/opt/pass"
require "./awsm/opt/cost_model"
require "./awsm/opt/passes/*"
require "./awsm/opt/pipeline"

# WebAssembly in pure Crystal, made of the shards at https://github.com/awsm-cr.
module Awsm
end
