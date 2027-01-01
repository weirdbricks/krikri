require "krikri-jinja/krikri_jinja"

module Krikri
  # The template action plugin encodes variable-value newlines with a
  # private-use marker for its post-render newline_sequence pass. Markers
  # already present in literal template text (TOKEN_DATA) must reach the
  # output verbatim, so they are escaped once here. String-literal content is
  # deliberately left alone: it is evaluated as a value and escaped again by
  # the output-value protection, and escaping it in the source too would
  # produce a stray trailing 'E' (issue #3913).
  module TemplateNewlineMarkEscape
    MARK = '\u{F8FF}'

    def self.escape_literal_text(source : String, options : KrikriJinja::LexerOptions) : String
      return source unless source.includes?(MARK)
      io = String::Builder.new(source.bytesize + 16)
      pos = 0
      size = source.size
      while pos < size
        found = KrikriJinja::Lexer.find_next_tag(source, pos, options)
        if found.nil?
          append_escaped(io, source[pos..])
          break
        end
        tag_pos, opening = found
        append_escaped(io, source[pos...tag_pos]) if tag_pos > pos
        delim_end = closing_delimiter(opening, options)
        is_comment = opening == options.comment_start
        content_start = content_start(source, tag_pos, opening)
        close_idx, right_strip, plus_right = KrikriJinja::Lexer.scan_tag_end(source, content_start, delim_end, is_comment)
        unless close_idx
          # Unclosed tag: the lexer reads the rest as tag expression (or drops
          # an unclosed comment), so no literal text reaches the output.
          io << source[tag_pos..]
          break
        end
        after = right_strip ? close_idx + 1 + delim_end.size : close_idx + delim_end.size
        if !is_comment && opening == options.block_start && raw_tag?(source, content_start, close_idx, plus_right)
          io << source[tag_pos...after]
          pos = append_raw_body(io, source, after, options)
          next
        end
        io << source[tag_pos...after]
        pos = after
      end
      io.to_s
    end

    private def self.content_start(source : String, tag_pos : Int32, opening : String) : Int32
      start = tag_pos + opening.size
      if marker = source[start]?
        start += 1 if marker == '-' || marker == '+'
      end
      start
    end

    private def self.append_escaped(io : String::Builder, text : String) : Nil
      text.each_char do |char|
        if char == MARK
          io << MARK << 'E'
        else
          io << char
        end
      end
    end

    private def self.closing_delimiter(opening : String, options : KrikriJinja::LexerOptions) : String
      if opening == options.var_start
        options.var_end
      elsif opening == options.block_start
        options.block_end
      else
        options.comment_end
      end
    end

    private def self.tag_content(source : String, start : Int32, close_idx : Int32, plus_right : Bool) : String
      content = source[start...close_idx]
      plus_right && content.ends_with?('+') ? content.rchop : content
    end

    private def self.raw_tag?(source : String, start : Int32, close_idx : Int32, plus_right : Bool) : Bool
      stripped = tag_content(source, start, close_idx, plus_right).strip
      stripped.starts_with?("raw") && stripped.gsub(/[-\s]/, "") == "raw"
    end

    private def self.endraw_tag?(source : String, start : Int32, close_idx : Int32, plus_right : Bool) : Bool
      tag_content(source, start, close_idx, plus_right).strip.gsub(/[-\s]/, "") == "endraw"
    end

    # Escapes the text between a raw block's opener and its `{% endraw %}`.
    # The raw body is TOKEN_DATA to Jinja, so markers there are literal text
    # even when they sit inside `{{ }}`-looking characters.
    private def self.append_raw_body(io : String::Builder, source : String,
                                     from_pos : Int32, options : KrikriJinja::LexerOptions) : Int32
      pos = from_pos
      size = source.size
      while pos < size
        found = KrikriJinja::Lexer.find_next_tag(source, pos, options)
        unless found
          append_escaped(io, source[pos..])
          return size
        end
        tag_pos, opening = found
        append_escaped(io, source[pos...tag_pos]) if tag_pos > pos
        delim_end = closing_delimiter(opening, options)
        is_comment = opening == options.comment_start
        content_start = content_start(source, tag_pos, opening)
        close_idx, right_strip, plus_right = KrikriJinja::Lexer.scan_tag_end(source, content_start, delim_end, is_comment)
        unless close_idx
          io << source[tag_pos..]
          return size
        end
        after = right_strip ? close_idx + 1 + delim_end.size : close_idx + delim_end.size
        if !is_comment && opening == options.block_start && endraw_tag?(source, content_start, close_idx, plus_right)
          io << source[tag_pos...after]
          return after
        end
        append_escaped(io, source[tag_pos...after])
        pos = after
      end
      size
    end
  end

  # Ansible searches a role's template includes across the template's own
  # directory, its `templates/` ancestors, and the role root (a template can
  # `{% include 'templates/other.j2' %}` by a role-root-relative path), while
  # krikri-jinja's FileSystemLoader is rooted at a single directory.
  class TemplateSearchPathLoader < KrikriJinja::Loader
    getter paths : Array(String)

    # Every include/import/extends this loader RESOLVED, in load order,
    # as absolute paths. The template action plugin walks these to find a
    # fact read that only an included file makes: real runs the includes
    # inside the outer template's templating operation, so their reads
    # warn with the outer file's Origin (issue #1603).
    getter resolved_templates = [] of String

    def initialize(paths : Array(String), @newline_mark_options : KrikriJinja::LexerOptions? = nil)
      @paths = paths.map { |path| File.expand_path(path) }
    end

    def get_source(name : String) : String?
      @paths.each do |root|
        path = File.expand_path(name, root)
        next unless path == root || path.starts_with?(root + File::SEPARATOR)
        next unless File.file?(path)
        @resolved_templates << path unless @resolved_templates.includes?(path)
        source = File.read(path)
        if opts = @newline_mark_options
          source = TemplateNewlineMarkEscape.escape_literal_text(source, opts)
        end
        return source
      end
      nil
    end
  end
end
