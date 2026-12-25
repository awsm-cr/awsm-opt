# The text of a `.wast` script, in which modules can be replaced by binaries.
class Script
  # White space, comments and annotations.
  private SPACE = /(?:\s|;;[^\n\r]*[\n\r]|\(;.*?;\)|\(@[^()]*\))/m
  # What a module starts with: the keyword, whether it is only a definition, and its name.
  private HEAD = /\A\(#{SPACE}*module\b(?:#{SPACE}+definition\b)?(?:#{SPACE}+\$[^\s()";]+)?/m

  # Where a form in parentheses starts and ends, in bytes.
  private record Form, start : Int32, finish : Int32 do
    def size : Int32
      finish - start
    end
  end

  # *file* is where the script is, for messages.
  def initialize(@text : String, @file : String)
    @forms = Array(Form).new
    each_form(0, @text.bytesize) { |form| @forms << form }
  end

  # Whether there is nothing to run.
  def empty? : Bool
    @forms.empty?
  end

  # The script with the module of every command replaced by a binary. The block gets the
  # index of a command, and returns the binary, `:keep` for commands that stay as they
  # are, or `:drop` for those that are left out. *commands* is how many there have to be.
  def substitute(commands : Int32, & : Int32 -> Bytes | Symbol) : String
    # The fields of a single module may stand there without `(module`.
    bare = commands == 1 && !@forms.first?.try { |form| head(form) }
    forms = bare ? [Form.new(0, @text.bytesize)] : @forms
    unless forms.size == commands
      raise ArgumentError.new("#{@file} has #{forms.size} commands, and #{commands} according to wasm-tools")
    end
    String.build do |io|
      position = 0
      forms.each_with_index do |form, index|
        replacement = yield index
        next if replacement == :keep
        form = mod(form) if replacement.is_a?(Bytes) && !bare
        write(io, position, form.start)
        write_module(io, bare ? "(module" : head(form).not_nil!, replacement) if replacement.is_a?(Bytes)
        position = form.finish
      end
      write(io, position, @text.bytesize)
    end
  end

  private def write_module(io : IO, head : String, binary : Bytes) : Nil
    io << head << %( binary ")
    binary.each { |byte| escape(io, byte) }
    io << %("\))
  end

  # Writes a part of the script. wasmtime rejects some characters in strings as confusing,
  # so all but ASCII is spelled out.
  private def write(io : IO, start : Int32, finish : Int32) : Nil
    @text.to_slice[start...finish].each { |byte| byte < 0x80 ? io.write_byte(byte) : escape(io, byte) }
  end

  private def escape(io : IO, byte : UInt8) : Nil
    io << '\\'
    byte.to_s(io, 16, precision: 2)
  end

  private def head(form : Form) : String?
    HEAD.match(@text.byte_slice(form.start, form.size)).try(&.[0])
  end

  # The module that a command is, or the first one in it.
  private def mod(form : Form) : Form
    return form if head(form)
    each_form(form.start + 1, form.finish - 1) { |inner| return inner if head(inner) }
    raise ArgumentError.new("#{@file} has no module at byte #{form.start}")
  end

  # Yields the outermost forms between two places, but for annotations.
  private def each_form(position : Int32, finish : Int32, & : Form ->) : Nil
    bytes = @text.to_slice
    depth = start = 0
    while position < finish
      following = position + 1 < finish ? bytes[position + 1] : 0_u8
      case bytes[position]
      when '"'
        position = after_string(bytes, position, finish)
        next
      when ';'
        if following === ';'
          until position >= finish || bytes[position].in?(0x0a_u8, 0x0d_u8)
            position += 1
          end
          next
        end
      when '('
        if following === ';'
          position = after_comment(bytes, position, finish)
          next
        end
        start = position if depth == 0
        depth += 1
      when ')'
        depth -= 1
        yield Form.new(start, position + 1) if depth == 0 && !(bytes[start + 1] === '@')
      end
      position += 1
    end
  end

  private def after_string(bytes : Bytes, position : Int32, finish : Int32) : Int32
    position += 1
    until position >= finish || bytes[position] === '"'
      position += bytes[position] === '\\' ? 2 : 1
    end
    position + 1
  end

  # Comments can contain others.
  private def after_comment(bytes : Bytes, position : Int32, finish : Int32) : Int32
    depth = 0
    while position + 1 < finish
      case {bytes[position], bytes[position + 1]}
      when {0x28_u8, 0x3b_u8} then depth += 1
      when {0x3b_u8, 0x29_u8} then depth -= 1
      else
        position += 1
        next
      end
      position += 2
      return position if depth == 0
    end
    finish
  end
end
