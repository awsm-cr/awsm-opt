module Awsm::Opt
  # :nodoc:
  #
  # Rewrites the contents of a `name` section to follow a renumbered module.
  class NameSection
    # Subsection identifiers. Those not listed name things without an index.
    private enum Subsection : UInt8
      Functions =  1
      Locals    =  2
      Labels    =  3
      Types     =  4
      Tables    =  5
      Memories  =  6
      Globals   =  7
      Elements  =  8
      Data      =  9
      Fields    = 10
      Tags      = 11

      # Index space of the outer index.
      def space : IndexSpace
        case self
        in Functions, Locals, Labels then IndexSpace::Function
        in Types, Fields             then IndexSpace::Type
        in Tables                    then IndexSpace::Table
        in Memories                  then IndexSpace::Memory
        in Globals                   then IndexSpace::Global
        in Elements                  then IndexSpace::Element
        in Data                      then IndexSpace::Data
        in Tags                      then IndexSpace::Tag
        end
      end

      # Whether each entry holds a name map instead of a name.
      def nested? : Bool
        locals? || labels? || fields?
      end
    end

    # Rewrites *data*, or returns `nil` if it is malformed. Validation ignores
    # malformed name sections, but nothing useful can be done with one.
    #
    # Entries of removed definitions are dropped, as are all label names if
    # *labels* is `false`.
    def self.rewrite(data : Bytes, renumbering : Renumbering, labels : Bool = true) : Bytes?
      new(renumbering, labels).rewrite(data)
    rescue Awsm::Error::ParseError | IO::EOFError
      nil
    end

    private def initialize(@renumbering : Renumbering, @labels : Bool)
    end

    protected def rewrite(data : Bytes) : Bytes
      input, output = IO::Memory.new(data), IO::Memory.new
      while id = input.read_byte
        contents = take(input)
        subsection = Subsection.from_value?(id)
        next if subsection.try(&.labels?) && !@labels
        contents = rewrite(subsection, contents) if subsection
        output.write_byte(id)
        write(output, contents)
      end
      output.to_slice
    end

    private def rewrite(subsection : Subsection, contents : Bytes) : Bytes
      input = IO::Memory.new(contents)
      entries = [] of {UInt32, Bytes}
      LEB128.read_u32(input).times do
        index = LEB128.read_u32(input)
        entry = subsection.nested? ? take_map(input) : take_name(input)
        renumbered = @renumbering.index?(subsection.space, index)
        entries << {renumbered, entry} if renumbered
      end

      output = IO::Memory.new
      LEB128.write_u32(output, entries.size.to_u32)
      # Name maps are ordered by index.
      entries.sort_by!(&.first).each do |index, entry|
        LEB128.write_u32(output, index)
        output.write(entry)
      end
      output.to_slice
    end

    # Reads the name map of one entry, unchanged.
    private def take_map(input : IO::Memory) : Bytes
      span(input) do
        LEB128.read_u32(input).times do
          LEB128.read_u32(input)
          take(input)
        end
      end
    end

    # Reads a name along with its length.
    private def take_name(input : IO::Memory) : Bytes
      span(input) { take(input) }
    end

    # Returns the bytes the block reads.
    private def span(input : IO::Memory, &) : Bytes
      start = input.pos
      yield
      input.to_slice[start, input.pos - start]
    end

    # Reads a length and as many bytes.
    private def take(input : IO::Memory) : Bytes
      size = LEB128.read_u32(input)
      raise IO::EOFError.new if size > input.size - input.pos
      bytes = input.to_slice[input.pos, size.to_i]
      input.skip(size)
      bytes
    end

    private def write(output : IO, bytes : Bytes) : Nil
      LEB128.write_u32(output, bytes.size.to_u32)
      output.write(bytes)
    end
  end
end
