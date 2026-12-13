require "base64"
require "json"
require "random/secure"
require "./bool_conversion"

module Krikri
  module PluginHelpers
    # Pure logic behind plugins/docker_image_build.cr: the exact buildx argv
    # community.docker's ImageBuilder.add_args builds (the list real records
    # under `command`), and the conversions/checks ImageBuilder.__init__ runs
    # before it. Kept out of the plugin script so the unit suite can pin each
    # conversion against ansible-core/community.docker directly.
    #
    # Every wording and value in the comments below was verified against
    # ansible-playbook 2.21.6 + community.docker 5.2.1 (issue #2597).
    module DockerImageBuildArgs
      # ansible-core formatters.SIZE_RANGES, in its own iteration order -
      # the "suffix must be one of" failure joins the keys in this order.
      HUMAN_SIZES = {"Y" => 1208925819614629174706176_i128, "Z" => 1180591620717411303424_i128, "E" => 1152921504606846976_i128, "P" => 1125899906842624_i128, "T" => 1099511627776_i128, "G" => 1073741824_i128, "M" => 1048576_i128, "K" => 1024_i128, "B" => 1_i128}

      # formatters.VALID_UNITS' byte spellings (isbits=False): index 0 is the
      # lowercase long name, index 1 the exact-case short name.
      HUMAN_UNITS = {"B" => {"byte", "B"}, "K" => {"kilobyte", "KB"}, "M" => {"megabyte", "MB"}, "G" => {"gigabyte", "GB"}, "T" => {"terabyte", "TB"}, "P" => {"petabyte", "PB"}, "E" => {"exabyte", "EB"}, "Z" => {"zetabyte", "ZB"}, "Y" => {"yottabyte", "YB"}}

      # ansible-core's human_to_bytes on the shm_size string: {bytes, nil} or
      # {nil, message} carrying the function's own ValueError wording. real
      # runs this in ImageBuilder.__init__ BEFORE its buildx gate, so a bad
      # shm_size masks a missing buildx plugin and a nonexistent path too
      # (verified: "12X" fails that way on a host with no buildx plugin).
      def self.human_to_bytes(value : String) : {Int128?, String?}
        # ^([0-9]*\.?[0-9]+)(?:\s*([A-Za-z]+))?\s*$ - note this rejects a
        # LEADING space (" 12M") but accepts trailing whitespace ("12M ").
        match = value.match(/\A([0-9]*\.?[0-9]+)(?:\s*([A-Za-z]+))?\s*\z/)
        unless match
          return {nil, "human_to_bytes() can't interpret following string: #{value}"}
        end
        num = match[1].to_f
        unit = match[2]?
        return {python_round(num), nil} unless unit
        range_key = unit[0].upcase.to_s
        limit = HUMAN_SIZES[range_key]?
        unless limit
          return {nil, "human_to_bytes() failed to convert #{value} (unit = #{unit}). The suffix must be one of #{HUMAN_SIZES.keys.join(", ")}"}
        end
        if unit.size > 1
          # The dict's expect_message: "<K>B or <K>", except for the B range
          # where it names both byte spellings ("B or byte").
          expected = range_key == "B" ? "B or byte" : "#{range_key}B or #{range_key}"
          group = HUMAN_UNITS[range_key]
          unless unit.downcase == group[0] || unit == group[1]
            return {nil, "human_to_bytes() failed to convert #{value}. Value is not a valid string (expect #{expected})"}
          end
        end
        {python_round(num * limit.to_f64), nil}
      end

      # Python's round() is round-half-to-even, which human_to_bytes relies on
      # ("0.5" converts to 0, so no --shm-size is passed at all; "1.5" to 2).
      private def self.python_round(value : Float64) : Int128
        value.round_even.to_i128
      end

      # docker_image_build.py's _quote_csv: a subarg is csv-quoted (inner
      # quotes doubled) when it differs from its strip or holds a quote,
      # comma, CR or LF (a comma-joined name list hits exactly that).
      def self.quote_csv(text : String) : String
        return text if text.strip == text && !text.includes?('"') && !text.includes?(',') && !text.includes?('\r') && !text.includes?('\n')
        "\"#{text.gsub('"', "\"\"")}\""
      end

      # community.docker _api/utils parse_repository_tag: split on the LAST
      # "@" first (a digest ref yields the digest as the "tag"), else on the
      # last ":" when what follows contains no "/".
      def self.parse_repository_tag(name : String) : {String, String?}
        if (at = name.rindex('@'))
          return {name[0...at], name[(at + 1)..]}
        end
        if (colon = name.rindex(':'))
          suffix = name[(colon + 1)..]
          return {name[0...colon], suffix} unless suffix.includes?("/")
        end
        {name, nil}
      end

      # community.docker _util is_valid_tag:
      # ^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$ (empty only when allow_empty).
      def self.valid_tag?(tag : String, allow_empty : Bool = false) : Bool
        return allow_empty if tag.empty?
        tag.matches?(/\A[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}\z/)
      end

      # community.docker _util is_image_name_id: ^sha256:[0-9a-fA-F]{64}$.
      def self.image_name_id?(name : String) : Bool
        name.matches?(/\Asha256:[0-9a-fA-F]{64}\z/)
      end

      # ansible's compat LooseVersion (the vendored distutils copy) as the
      # buildx gates use it: the version splits into digit runs (ints),
      # lowercase letter runs and any other separator text, compared as
      # Python lists - so "0.13" < "0.13.0" and "0.6.0rc1" > "0.6.0" (no
      # crash), while the first differing component that pairs a str with an
      # int raises TypeError inside __init__ in real. {is_less, crash_detail}
      # with crash_detail holding the exception text real's module-outer
      # wrapper publishes as `Task failed: Module failed: <detail>`.
      def self.loose_version_compare(a : String, b : String) : {Bool, String?}
        # LooseVersion("") never calls parse(), so .version is unset and the
        # first compare raises AttributeError (verified vs a buildx plugin
        # reporting an empty Version).
        return {false, "'LooseVersion' object has no attribute 'version'"} if a.empty? || b.empty?
        pa = loose_version_components(a)
        pb = loose_version_components(b)
        size = {pa.size, pb.size}.max
        (0...size).each do |i|
          av = pa[i]?
          bv = pb[i]?
          # A shorter list is less when it is a prefix of the other, exactly
          # like Python's list comparison.
          return {pa.size < pb.size, nil} if av.nil? || bv.nil?
          next if av == bv
          if av.is_a?(Int64) && bv.is_a?(Int64)
            return {av < bv, nil}
          elsif av.is_a?(String) && bv.is_a?(String)
            return {av < bv, nil}
          end
          return {false, "'<' not supported between instances of '#{python_type_name(av)}' and '#{python_type_name(bv)}'"}
        end
        {false, nil}
      end

      private def self.loose_version_components(version : String) : Array(Int64 | String)
        version.split(/(\d+|[a-z]+|\.)/)
          .reject { |part| part.empty? || part == "." }
          .map { |part| part.to_i64? || part }
      end

      private def self.python_type_name(value : Int64 | String) : String
        value.is_a?(Int64) ? "int" : "str"
      end

      # Python str() for a JSON value: what a non-bool dict value renders as
      # through clean_dict_booleans_for_docker_api's sanitize (True/False are
      # the exception - it lowercases those for the Docker API).
      def self.dict_value(value : JSON::Any?) : String
        case raw = value.try(&.raw)
        when Nil     then "None"
        when Bool    then raw ? "true" : "false"
        when String  then raw
        when Int64   then raw.to_s
        when Float64 then python_str_float(raw)
        else              raw.to_s
        end
      end

      # Plain Python str() for Ansible's str-typed conversions (suboption
      # elements, f-string interpolation of a required suboption).
      def self.python_str(value : JSON::Any?) : String
        case raw = value.try(&.raw)
        when Nil     then "None"
        when Bool    then raw ? "True" : "False"
        when String  then raw
        when Int64   then raw.to_s
        when Float64 then python_str_float(raw)
        else              raw.to_s
        end
      end

      # Python str(float) for the values JSON carries here (an integral
      # float prints as "2.0").
      def self.python_str_float(value : Float64) : String
        value == value.trunc && value.abs < 1e16 ? "#{value.to_i}.0" : value.to_s
      end

      # Truthiness of an outputs[].push value. AnsibleModule converts the
      # suboption to a real bool, but krikri's wire keeps the YAML/JSON
      # spelling, so a "no"/"false" string has to read false too.
      def self.bool_true?(value : JSON::Any?) : Bool
        case raw = value.try(&.raw)
        when Nil    then false
        when Bool   then raw
        when String then BoolConversion::TRUE_STRINGS.includes?(raw.strip.downcase)
        else             true
        end
      end

      # outputs[].name after AnsibleModule's suboption conversion: the
      # suboption is a list of strings, and check_type_list turns a plain
      # string into its comma-split (so "a:v1,b:v2" is two names).
      def self.output_names(output : Hash(String, JSON::Any)) : Array(String)?
        raw = output["name"]?
        return nil unless raw
        case value = raw.raw
        when Array  then value.map { |entry| python_str(entry) }
        when String then value.split(',')
        else             [python_str(raw)]
        end
      end

      # ImageBuilder.__init__'s outputs fix-up, verbatim: since community.docker
      # 4.2.0 an image-type output without a name gets [name:tag], and when no
      # image output carries name:tag one is appended (buildx < 0.13.0 only
      # supports a single output, which turns the append into a failure).
      # Mutates *outputs* in place like real mutates self.outputs - the caller
      # must hand the returned list to #argv, because real's add_args reads the
      # post-fix-up list (that is how the appended --output reaches the argv).
      def self.normalize_outputs(outputs : Array(Hash(String, JSON::Any)), name_tag : String,
                                 buildx_version : String?) : NamedTuple(outputs: Array(Hash(String, JSON::Any)), error: String?, crash: String?)
        return {outputs: outputs, error: nil, crash: nil} if outputs.empty?
        found = false
        outputs.each do |output|
          next unless output["type"]?.try(&.as_s?) == "image"
          names = output_names(output)
          if names.nil? || names.empty?
            output["name"] = JSON::Any.new([JSON::Any.new(name_tag)])
            names = [name_tag]
          end
          found = true if names.includes?(name_tag)
        end
        return {outputs: outputs, error: nil, crash: nil} if found
        outputs << {
          "type" => JSON::Any.new("image"),
          "name" => JSON::Any.new([JSON::Any.new(name_tag)]),
          "push" => JSON::Any.new(false),
        }
        return {outputs: outputs, error: nil, crash: nil} unless buildx_version
        lt, crash = loose_version_compare(buildx_version, "0.13.0")
        return {outputs: outputs, error: nil, crash: crash} if crash
        if lt
          return {outputs: outputs, error: "The output does not include an image with name #{name_tag}, and the Docker buildx plugin has version #{buildx_version} which only supports one output.", crash: nil}
        end
        {outputs: outputs, error: nil, crash: nil}
      end

      # ImageBuilder.add_args: the argv real records under `command`, plus the
      # environ_update for type=value secrets. Field order is real's: --tag
      # (only when there are no outputs), --file, --cache-from, --pull,
      # --network, --no-cache, --add-host, --build-arg, --target, --platform,
      # --shm-size, --label, --secret, --output.
      def self.argv(params : Hash(String, String), name : String, tag : String, path : String,
                    shm_size : Int128?, outputs : Array(Hash(String, JSON::Any))) : {Array(String), Hash(String, String)}
        args = ["buildx", "build", "--progress", "plain"]
        args << "--tag" << "#{name}:#{tag}" if outputs.empty?
        append_early_args(args, params, path)
        append_host_and_build_args(args, params)
        append_late_args(args, params, shm_size)
        environ_update = append_secrets(args, params)
        append_outputs(args, outputs)
        args << "--" << path
        {args, environ_update}
      end

      # --file, --cache-from, --pull, --network, --no-cache: the flags
      # add_args renders before the dict params.
      private def self.append_early_args(args : Array(String), params : Hash(String, String), path : String) : Nil
        if dockerfile = params["dockerfile"]?.presence
          args << "--file" << File.join(path, dockerfile)
        end
        list_param(params["cache_from"]?).each { |value| args << "--cache-from" << value }
        args << "--pull" if bool_param?(params["pull"]?)
        if network = params["network"]?.presence
          args << "--network" << network
        end
        args << "--no-cache" if bool_param?(params["nocache"]?)
      end

      # etc_hosts and args render between --no-cache and --target
      # (clean_dict_booleans_for_docker_api + dict_to_list's key-sorted
      # pairs), while labels render after --shm-size.
      private def self.append_host_and_build_args(args : Array(String), params : Hash(String, String)) : Nil
        dict_param(params["etc_hosts"]?).each { |key, value| args << "--add-host" << "#{key}:#{value}" }
        dict_param(params["args"]?).each { |key, value| args << "--build-arg" << "#{key}=#{value}" }
      end

      private def self.append_late_args(args : Array(String), params : Hash(String, String), shm_size : Int128?) : Nil
        if target = params["target"]?.presence
          args << "--target" << target
        end
        list_param(params["platform"]?).each { |value| args << "--platform" << value }
        # real's `if self.shm_size:`: a converted 0 is falsy, so no flag.
        args << "--shm-size" << shm_size.to_s if shm_size && shm_size != 0
        dict_param(params["labels"]?).each { |key, value| args << "--label" << "#{key}=#{value}" }
      end

      private def self.append_secrets(args : Array(String), params : Hash(String, String)) : Hash(String, String)
        environ_update = {} of String => String
        random_prefix : String? = nil
        dict_list_param(params["secrets"]?).each_with_index do |secret, index|
          id = secret["id"]?.try(&.as_s?) || "None"
          case secret["type"]?.try(&.as_s?)
          when "file"
            args << "--secret" << "id=#{id},type=file,src=#{secret["src"]?.try(&.as_s?) || "None"}"
          when "env"
            # Real reads secret["src"] here while the suboption is named
            # "env" - an upstream bug that always renders env=None (the env
            # value is required at validation, so src cannot be given).
            args << "--secret" << "id=#{id},type=env,env=#{secret["src"]?.try(&.as_s?) || "None"}"
          when "value"
            random_prefix ||= Base64.strict_encode(Random::Secure.random_bytes(16)).rstrip("=")
            env_name = "ANSIBLE_DOCKER_COMPOSE_ENV_SECRET_#{random_prefix}_#{index}"
            environ_update[env_name] = secret["value"]?.try(&.as_s?) || "None"
            args << "--secret" << "id=#{id},type=env,env=#{env_name}"
          end
        end
        environ_update
      end

      private def self.append_outputs(args : Array(String), outputs : Array(Hash(String, JSON::Any))) : Nil
        outputs.each do |output|
          subargs = [] of String
          case output["type"]?.try(&.as_s?)
          when "local", "tar", "oci"
            subargs << "type=#{output["type"]?.try(&.as_s?)}" << "dest=#{python_str(output["dest"]?)}"
          when "docker"
            subargs << "type=docker"
            subargs << "dest=#{python_str(output["dest"]?)}" unless output["dest"]?.try(&.raw).nil?
            subargs << "context=#{python_str(output["context"]?)}" unless output["context"]?.try(&.raw).nil?
          when "image"
            subargs << "type=image"
            if names = output_names(output)
              subargs << "name=#{names.join(",")}"
            end
            subargs << "push=true" if bool_true?(output["push"]?)
          end
          args << "--output" << subargs.map { |subarg| quote_csv(subarg) }.join(",") unless subargs.empty?
        end
      end

      # A top-level dict param as the (key-sorted) pairs real's dict_to_list
      # renders. The wire keeps the value JSON-encoded or as the raw k=v
      # string AnsibleModule's check_type_dict accepts.
      private def self.dict_param(raw : String?) : Array({String, String})
        return [] of {String, String} unless raw
        pairs = {} of String => String
        case value = (JSON.parse(raw) rescue nil).try(&.raw)
        when Hash
          value.each { |key, entry| pairs[key] = dict_value(entry) }
        when String
          pairs = key_value_pairs(value)
        when Nil
          pairs = key_value_pairs(raw)
        else
          return [] of {String, String}
        end
        pairs.keys.sort!.map { |key| {key, pairs[key]} }
      end

      private def self.key_value_pairs(raw : String) : Hash(String, String)
        return {} of String => String unless raw.includes?('=')
        pairs = {} of String => String
        raw.split(',').each do |entry|
          key, value = entry.split('=', 2)
          pairs[key] = value || ""
        end
        pairs
      end

      # A top-level list param the way AnsibleModule's check_type_list leaves
      # it: a JSON array, or a comma-split string.
      private def self.list_param(raw : String?) : Array(String)
        return [] of String unless raw
        case value = (JSON.parse(raw) rescue nil).try(&.raw)
        when Array
          value.map { |entry| python_str(entry) }
        when String
          value.split(',')
        else
          raw.split(',')
        end
      end

      # A list-of-dict param (secrets/outputs); non-dict elements contribute
      # nothing (validation already rejected every such shape by now).
      private def self.dict_list_param(raw : String?) : Array(Hash(String, JSON::Any))
        return [] of Hash(String, JSON::Any) unless raw
        elements = case value = (JSON.parse(raw) rescue nil).try(&.raw)
                   when Array  then value
                   when String then value.split(',').map { |entry| JSON::Any.new(entry) }
                   when Nil    then raw.split(',').map { |entry| JSON::Any.new(entry) }
                   else             [JSON::Any.new(value)]
                   end
        elements.compact_map(&.as_h?)
      end

      private def self.bool_param?(raw : String?) : Bool
        return false unless raw
        BoolConversion::TRUE_STRINGS.includes?(raw.strip.downcase)
      end
    end
  end
end
