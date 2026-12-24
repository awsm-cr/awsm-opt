module Awsm::Opt
  # Strips custom sections from a WebAssembly module to reduce binary size.
  #
  # When `debug_only` is `false` (default), every custom section is removed.
  # When `debug_only` is `true`, only debug and metadata sections (`name`,
  # `sourceMappingURL`, `producers`, and `.debug_*` / `debug_*`) are stripped,
  # preserving user-defined custom sections.
  #
  # ```
  # pass = Awsm::Opt::StripCustomSectionsPass.new(debug_only: true)
  # result = pass.run(mod)
  # result.changes # => number of stripped custom sections
  # ```
  class StripCustomSectionsPass < Pass
    # Exact custom section names considered debug/metadata sections.
    DEBUG_SECTION_NAMES = {"name", "sourceMappingURL", "producers"}

    # Whether to strip only debug/metadata sections (`true`) or all custom sections (`false`).
    getter? debug_only : Bool

    # Creates a new `StripCustomSectionsPass`.
    #
    # - *debug_only* : If `true`, only debug and metadata sections are removed.
    def initialize(@debug_only : Bool = false)
    end

    # Returns `"strip-debug-sections"` when `debug_only?` is `true`,
    # or `"strip-custom-sections"` otherwise.
    def name : String
      @debug_only ? "strip-debug-sections" : "strip-custom-sections"
    end

    # Removes matching custom sections from *mod*.
    #
    # - *mod* : The WebAssembly module AST to modify in-place.
    #
    # Returns a `PassResult` reporting the number of stripped sections.
    def run(mod : Awsm::AST::Module) : PassResult
      before = mod.custom_sections.size
      return PassResult.unchanged(name) if before == 0

      if @debug_only
        mod.custom_sections.reject! { |sec| debug_section?(sec.name) }
      else
        mod.custom_sections.clear
      end

      removed = before - mod.custom_sections.size
      PassResult.new(name, removed > 0, removed)
    end

    private def debug_section?(section_name : String) : Bool
      DEBUG_SECTION_NAMES.includes?(section_name) ||
        section_name.starts_with?(".debug_") ||
        section_name.starts_with?("debug_")
    end
  end
end
