require "json"
require "../task_executor/result_display"

module Krikri
  # ansible-core's subelements lookup (`ansible/plugins/lookup/subelements.py`),
  # shared by the hand-rolled evaluator and krikri-jinja. Values stay JSON::Any
  # so both engines hand in their own representation; each wraps an Error as
  # "The lookup plugin 'subelements' failed: <message>".
  #
  # The plugin splits the subkey on '.', walks the parent's dicts, and POPS the
  # final list out of the copy the rows carry (the caller's own variable is
  # unchanged, because Ansible templates the terms into a copy first).
  module SubelementsLookup
    class Error < Exception
    end

    # FLAGS, the only key the third-term dict reads; other keys are ignored.
    FLAGS = {"skip_missing"}

    def self.evaluate(terms : Array(JSON::Any)) : Array(JSON::Any)
      unless terms.size >= 2 && terms.size <= 3
        # Real's empty msg leaves a trailing space that its error display
        # strips again, so the transcript ends at the comma.
        raise Error.new("subelements lookup expects a list of two or three items,")
      end

      source = terms[0]
      subkey_value = terms[1]
      unless (source.raw.is_a?(Array(JSON::Any)) || source.raw.is_a?(Hash(String, JSON::Any))) &&
             subkey_value.raw.is_a?(String)
        raise Error.new(
          "subelements lookup expects a list of two or three items, " \
          "first a dict or a list, second a string pointing to the subkey"
        )
      end
      subkeys = subkey_value.as_s.split('.')

      elementlist =
        if hash = source.raw.as?(Hash(String, JSON::Any))
          # A registered result's whole `skipped` dict means "nothing ran".
          if (skipped = hash["skipped"]?) && skipped.raw != false
            return [] of JSON::Any
          end
          hash.values
        else
          source.as_a
        end

      flags = terms.size == 3 ? terms[2] : nil
      flag_hash = validate_flags(flags)
      skip_missing = skip_missing?(flag_hash)

      rows = [] of JSON::Any
      elementlist.each do |item0|
        rows.concat(item_rows(item0, subkeys, skip_missing))
      end
      rows
    end

    private def self.item_rows(item0 : JSON::Any, subkeys : Array(String),
                               skip_missing : Bool) : Array(JSON::Any)
      hash = item0.raw.as?(Hash(String, JSON::Any))
      unless hash
        raise Error.new("subelements lookup expects a dictionary, got '#{python_str(item0)}'")
      end
      # `item0.get('skipped', False) is not False`: anything except the
      # boolean False (including 0/None) marks a skipped loop item.
      if (skipped = hash["skipped"]?) && skipped.raw != false
        return [] of JSON::Any
      end

      row_parent = deep_copy(item0)
      nested_sublist(row_parent, subkeys, skip_missing).map do |item1|
        JSON::Any.new([row_parent, item1])
      end
    end

    private def self.nested_sublist(row_parent : JSON::Any, subkeys : Array(String),
                                    skip_missing : Bool) : Array(JSON::Any)
      subvalue = row_parent
      sublist = [] of JSON::Any
      subkeys.each do |subkey|
        lastsubkey = subkey == subkeys[-1]
        current = subvalue.raw.as?(Hash(String, JSON::Any))
        if current.nil? || !current.has_key?(subkey)
          if skip_missing
            # The plugin's `continue` moves to the NEXT subkey, not the
            # next item - a shape only reachable with a multi-part key.
            next
          else
            raise Error.new(
              "could not find '#{subkey}' key in iterated item '#{python_str(subvalue)}'"
            )
          end
        end

        value = current[subkey]
        if !lastsubkey
          unless value.raw.is_a?(Hash(String, JSON::Any))
            if skip_missing
              next
            else
              raise Error.new(
                "the key #{subkey} should point to a dictionary, got '#{python_str(value)}'"
              )
            end
          end
          subvalue = value
        else
          unless value.raw.is_a?(Array(JSON::Any))
            raise Error.new(
              "the key #{subkey} should point to a list, got '#{python_str(value)}'"
            )
          end
          sublist = value.as_a
          current.delete(subkey)
        end
      end
      sublist
    end

    # The third term is the plugin's only way to enable skip_missing (`**kwargs`
    # is ignored). A dict is accepted whatever its keys; a non-dict must be an
    # iterable of FLAGS names to reach the plugin and then fails on `.get`,
    # which is the shape real reports.
    private def self.validate_flags(flags : JSON::Any?) : Hash(String, JSON::Any)?
      return nil if flags.nil?
      case raw = flags.raw
      when Hash(String, JSON::Any)
        raw
      when Array(JSON::Any)
        unless raw.all? { |key| (name = key.raw.as?(String)) && FLAGS.includes?(name) }
          raise Error.new(
            "subelements lookup expects a list of two or three items, " \
            "the optional third item must be a dict with flags skip_missing"
          )
        end
        raise Error.new("'_AnsibleLazyTemplateList' object has no attribute 'get'")
      else
        raise Error.new(
          "subelements lookup expects a list of two or three items, " \
          "the optional third item must be a dict with flags skip_missing"
        )
      end
    end

    # boolean(flags.get('skip_missing', False), strict=False).
    private def self.skip_missing?(flags : Hash(String, JSON::Any)?) : Bool
      return false unless flags
      flag = flags["skip_missing"]?
      return false unless flag
      case raw = flag.raw
      when Bool    then raw
      when String  then {"y", "yes", "on", "1", "true", "t"}.includes?(raw.downcase.strip)
      when Int64   then !raw.zero?
      when Float64 then raw == 1.0
      else              false
      end
    end

    private def self.deep_copy(value : JSON::Any) : JSON::Any
      case raw = value.raw
      when Hash(String, JSON::Any)
        JSON::Any.new(raw.map { |key, item| {key, deep_copy(item)} }.to_h)
      when Array(JSON::Any)
        JSON::Any.new(raw.map { |item| deep_copy(item) })
      else
        value
      end
    end

    # Python's str(): a string is unquoted, every container uses repr().
    private def self.python_str(value : JSON::Any) : String
      value.raw.as?(String) || ResultDisplay.python_repr(value)
    end
  end
end
