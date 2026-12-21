module Krikri
  module PluginHelpers
    # FindModeFilter - pure logic for find:'s mode:/exact_mode: filter,
    # ported from Ansible's own `mode_filter` and AnsibleModule's
    # `_symbolic_mode_to_octal` / `_get_octal_mode_from_symbolic_perms` /
    # `_apply_operation_to_mode` (ansible-core 2.21.6). The full symbolic
    # chmod grammar is supported - `=`/`+`/`-`, `X`, `s`/`t`, the `u`/`g`/`o`
    # copy permissions and umask-relative clauses with an empty user list -
    # because real find accepts all of them while the old narrow `=`-only
    # parser silently matched nothing. A malformed mode is user-visible as
    # find's per-search-path skip ("bad symbolic permission for mode: ..."),
    # so parse_mode raises SymbolicModeError with Python's exact wording
    # instead of quietly returning false.
    module FindModeFilter
      class SymbolicModeError < Exception
      end

      PERM_BITS = 0o7777
      S_IRWXU   =  0o700
      S_IRWXG   =  0o070
      S_IRWXO   =  0o007
      S_ISUID   = 0o4000
      S_ISGID   = 0o2000
      S_ISVTX   = 0o1000
      S_IRUSR   =  0o400
      S_IWUSR   =  0o200
      S_IXUSR   =  0o100
      S_IRGRP   =  0o040
      S_IWGRP   =  0o020
      S_IXGRP   =  0o010
      S_IROTH   =  0o004
      S_IWOTH   =  0o002
      S_IXOTH   =  0o001
      S_IXANY   =  0o111

      def self.matches?(actual_octal_mode : Int32, wanted : String, exact : Bool, umask : Int32? = nil) : Bool
        wanted_octal = parse_mode(wanted, umask || current_umask)
        exact ? actual_octal_mode == wanted_octal : (actual_octal_mode & wanted_octal) != 0
      end

      def self.parse_mode(mode_str : String, umask : Int32 = 0o022) : Int32
        if octal = parse_octal(mode_str)
          return octal
        end
        parse_symbolic(mode_str, umask)
      end

      # POSIX has no read-only umask call; the set-and-restore pair is the
      # same one BasePlugin#creation_umask uses. The find plugin reads it
      # once per invocation, so no file creation races inside a module run.
      def self.current_umask : Int32
        umask = LibC.umask(0o022)
        LibC.umask(umask)
        umask.to_i32
      end

      # Python int(mode, 8) followed by stat.S_IMODE. Only the low 12 bits
      # survive S_IMODE, so the digits are reduced mod 0o10000 as they are
      # read rather than overflowing on arbitrarily long input.
      private def self.parse_octal(mode : String) : Int32? # ameba:disable Metrics/CyclomaticComplexity
        text = mode.strip
        return nil if text.empty?
        negative = false
        if text[0] == '+' || text[0] == '-'
          negative = text[0] == '-'
          text = text[1..]
        end
        if text.starts_with?("0o") || text.starts_with?("0O")
          text = text[2..]
        end
        return nil if text.empty?
        digits = [] of Char
        text.each_char_with_index do |char, index|
          if char == '_'
            return nil if index == 0 || index == text.size - 1
            prev = text[index - 1]
            nxt = text[index + 1]
            return nil unless prev.in?('0', '1', '2', '3', '4', '5', '6', '7') &&
                              nxt.in?('0', '1', '2', '3', '4', '5', '6', '7')
          elsif char.in?('0', '1', '2', '3', '4', '5', '6', '7')
            digits << char
          else
            return nil
          end
        end
        return nil if digits.empty?
        # Python's int(mode, 8) accepts a leading '-', but stat.S_IMODE on
        # the resulting negative int raises ("can't convert negative value
        # to unsigned int"), which find.py's path-level handler turns into
        # a skipped path; only "-0"/"-000" is the integer zero.
        if negative && digits.any? { |char| char != '0' }
          raise SymbolicModeError.new("can't convert negative value to unsigned int")
        end
        low = 0
        digits.each do |char|
          low = ((low * 8) + (char.ord - 48)) & 0o7777
        end
        low
      end

      private def self.parse_symbolic(mode_str : String, umask : Int32) : Int32
        new_mode = 0
        mode_str.split(',').each do |clause|
          permlist = split_on_operators(clause)
          opers = clause.scan(/[+=-]/).map(&.[0])
          users = permlist.shift? || ""
          use_umask = users.empty?
          users = "ugo" if users == "a" || users.empty?
          unless users.each_char.all? { |char| char.in?('u', 'g', 'o') }
            raise SymbolicModeError.new("bad symbolic permission for mode: #{clause}")
          end
          permlist.each_with_index do |perms, idx|
            unless perms.each_char.all? { |char| "rwxXstugo".includes?(char) }
              raise SymbolicModeError.new("bad symbolic permission for mode: #{clause}")
            end
            users.each_char do |user|
              user_text = user.to_s
              mode_to_apply = symbolic_perms_mode(user_text, perms, use_umask, umask, new_mode)
              operator = opers[idx]? || "="
              new_mode = apply_operation(user_text, operator, mode_to_apply, new_mode)
            end
          end
        end
        new_mode & PERM_BITS
      end

      # Python re.split('[+=-]', clause): keeps leading/trailing/interior
      # empty fields (an empty permission list is valid and contributes 0).
      private def self.split_on_operators(clause : String) : Array(String)
        parts = [] of String
        current = String::Builder.new
        clause.each_char do |char|
          if char.in?('+', '=', '-')
            parts << current.to_s
            current = String::Builder.new
          else
            current << char
          end
        end
        parts << current.to_s
        parts
      end

      private def self.symbolic_perms_mode(user : String, perms : String, use_umask : Bool, umask : Int32, prev_mode : Int32) : Int32 # ameba:disable Metrics/CyclomaticComplexity
        rev_umask = umask ^ PERM_BITS
        has_x = (prev_mode & S_IXANY) > 0
        result = 0
        perms.each_char do |perm|
          result |= case perm
                    when 'r'
                      bit = case user
                            when "u" then S_IRUSR
                            when "g" then S_IRGRP
                            else          S_IROTH
                            end
                      use_umask ? (rev_umask & bit) : bit
                    when 'w'
                      bit = case user
                            when "u" then S_IWUSR
                            when "g" then S_IWGRP
                            else          S_IWOTH
                            end
                      use_umask ? (rev_umask & bit) : bit
                    when 'x'
                      bit = case user
                            when "u" then S_IXUSR
                            when "g" then S_IXGRP
                            else          S_IXOTH
                            end
                      use_umask ? (rev_umask & bit) : bit
                    when 'X'
                      if has_x
                        case user
                        when "u" then S_IXUSR
                        when "g" then S_IXGRP
                        else          S_IXOTH
                        end
                      else
                        0
                      end
                    when 's'
                      case user
                      when "u" then S_ISUID
                      when "g" then S_ISGID
                      else          0
                      end
                    when 't'
                      user == "o" ? S_ISVTX : 0
                    when 'u'
                      case user
                      when "u" then prev_mode & S_IRWXU
                      when "g" then (prev_mode & S_IRWXU) >> 3
                      else          (prev_mode & S_IRWXU) >> 6
                      end
                    when 'g'
                      case user
                      when "u" then (prev_mode & S_IRWXG) << 3
                      when "g" then prev_mode & S_IRWXG
                      else          (prev_mode & S_IRWXG) >> 3
                      end
                    when 'o'
                      case user
                      when "u" then (prev_mode & S_IRWXO) << 6
                      when "g" then (prev_mode & S_IRWXO) << 3
                      else          prev_mode & S_IRWXO
                      end
                    else 0
                    end
        end
        result
      end

      private def self.apply_operation(user : String, operator : String, mode_to_apply : Int32, current_mode : Int32) : Int32
        case operator
        when "="
          mask = case user
                 when "u" then S_IRWXU | S_ISUID
                 when "g" then S_IRWXG | S_ISGID
                 else          S_IRWXO | S_ISVTX
                 end
          inverse_mask = mask ^ PERM_BITS
          (current_mode & inverse_mask) | mode_to_apply
        when "+"
          current_mode | mode_to_apply
        when "-"
          current_mode - (current_mode & mode_to_apply)
        else
          current_mode
        end
      end
    end
  end
end
