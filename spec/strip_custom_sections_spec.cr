require "./spec_helper"

describe Awsm::Opt::StripCustomSectionsPass do
  it "strips only debug/name sections when debug_only is true" do
    mod = parse_wat("(module (func (export \"f\") (result i32) i32.const 1))")
    mod.custom_sections << Awsm::AST::CustomSection.new("name", Bytes[1, 2, 3])
    mod.custom_sections << Awsm::AST::CustomSection.new(".debug_info", Bytes[4, 5, 6])
    mod.custom_sections << Awsm::AST::CustomSection.new("sourceMappingURL", "a.map".to_slice)
    mod.custom_sections << Awsm::AST::CustomSection.new("producers", Bytes[7, 8])
    mod.custom_sections << Awsm::AST::CustomSection.new("my_app_metadata", Bytes[9, 10])

    pass = Awsm::Opt::StripCustomSectionsPass.new(debug_only: true)
    res = pass.run(mod)

    res.changed?.should be_true
    res.changes.should eq(4)
    mod.custom_sections.map(&.name).should eq(["my_app_metadata"])
  end

  it "strips all custom sections when debug_only is false" do
    mod = parse_wat("(module (func (export \"f\") (result i32) i32.const 1))")
    mod.custom_sections << Awsm::AST::CustomSection.new("name", Bytes[1, 2, 3])
    mod.custom_sections << Awsm::AST::CustomSection.new("my_app_metadata", Bytes[9, 10])

    pass = Awsm::Opt::StripCustomSectionsPass.new(debug_only: false)
    res = pass.run(mod)

    res.changed?.should be_true
    res.changes.should eq(2)
    mod.custom_sections.should be_empty
  end
end
