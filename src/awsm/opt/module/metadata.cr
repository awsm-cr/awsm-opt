module Awsm::Opt
  # :nodoc:
  #
  # Keeps custom sections truthful while a module changes. Sections that no
  # longer match the code are removed: a debugger is better off without line
  # numbers than with wrong ones.
  module Metadata
    # Raises `Error` if *mod* is a relocatable object file, whose relocations
    # refer to the exact bytes and symbols a linker expects.
    def self.check!(mod : AST::Module) : Nil
      mod.custom_sections.each do |section|
        if section.name == "linking" || section.name.starts_with?("reloc.")
          raise Error.new("Relocatable object files have to be linked before they are optimized")
        end
      end
    end

    # Whether *name* belongs to a section that addresses code by byte offset.
    def self.offset_based?(name : String) : Bool
      name.starts_with?(".debug_") || name.starts_with?("metadata.code.") || name.in?("sourceMappingURL", "external_debug_info")
    end

    # Records that instructions were changed. *labels* tells whether blocks
    # were added or removed, which shifts the numbers label names go by.
    def self.code_changed(mod : AST::Module, labels : Bool) : Nil
      mod.custom_sections.reject! { |section| offset_based?(section.name) }
      rewrite_names(mod, Renumbering.new, labels: false) if labels
    end

    # Records that definitions were renumbered.
    def self.renumber(mod : AST::Module, renumbering : Renumbering) : Nil
      mod.custom_sections.reject! { |section| offset_based?(section.name) }
      rewrite_names(mod, renumbering, labels: true)
    end

    private def self.rewrite_names(mod : AST::Module, renumbering : Renumbering, labels : Bool) : Nil
      sections = mod.custom_sections.compact_map do |section|
        next section unless section.name == "name"
        data = NameSection.rewrite(section.data, renumbering, labels)
        AST::CustomSection.new(section.name, data, section.after) if data
      end
      mod.custom_sections.replace(sections)
    end
  end
end
