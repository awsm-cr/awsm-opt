module Awsm::Opt
  # :nodoc:
  #
  # Rewrites a module after definitions were removed or inserted.
  class Renumbering < IndexWalker
    @maps = {} of IndexSpace => Array(UInt32?)

    # Declares the new index of every old one in *space*; `nil` marks a removed
    # definition. Spaces without a map keep their numbers.
    def map(space : IndexSpace, indices : Array(UInt32?)) : self
      @maps[space] = indices
      self
    end

    # Raises `Error` if something still refers to a removed definition.
    def index(space : IndexSpace, index : UInt32) : UInt32
      index?(space, index) || raise Error.new("Reference to #{index}, which is not in the #{space.to_s.downcase} index space")
    end

    # The new index, or `nil` if the definition is gone or never existed.
    def index?(space : IndexSpace, index : UInt32) : UInt32?
      map = @maps[space]?
      map ? map[index]? : index
    end

    # Updates every reference in *mod*, whose definitions must already have
    # been removed or inserted, and its name section.
    def apply(mod : AST::Module) : Nil
      groups = mod.types.groups.map { |range| range.map { |index| sub_type(mod.types[index]) } }
      mod.types.clear
      groups.each { |group| mod.types.add_group(group) }
      mod.imports.map! { |import| import(import) }
      mod.functions.map! { |function| function(function) }
      mod.tables.map! { |table| table(table) }
      mod.tags.map! { |tag| tag_type(tag) }
      mod.globals.map! { |global| global(global) }
      mod.exports.map! { |export| export(export) }
      mod.start = mod.start.try { |start| index(:function, start) }
      mod.elements.map! { |element| element(element) }
      mod.data.map! { |data| data(data) }
      Metadata.renumber(mod, self)
    end
  end
end
