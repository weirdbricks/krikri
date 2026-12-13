require "json"
require "krikri-docker"
require "./archive_tar"
require "./docker_resources"

module Krikri
  module PluginHelpers
    # Builds a docker_image from a build context, the way
    # community.docker's docker_image module does for `source: build`:
    # the module process tars the context (honouring .dockerignore),
    # POSTs it to /build and reads the daemon's JSON progress lines.
    #
    # Mirrors the module's own build_image()/tar()/process_dockerfile()
    # helpers closely enough that everything a playbook can observe
    # matches ansible: the "Built image ... from ..." action, the
    # `stdout:` line list, and the "Error building <name> - ..." text a
    # stream error fails the task with.
    module DockerBuildApi
      # Real's build_image() fails a stream error through module.fail(),
      # so the wording it builds is the task's own msg.
      class StreamError < Exception
      end

      # build_image()'s DockerException raises (the container-limits key
      # check) reach the module's `except DockerException` wrapper, which
      # prefixes them with API_ERROR_PREFIX.
      class ConfigurationError < Exception
      end

      # The tar the daemon reads and the context-relative name of the
      # Dockerfile real passes as the `dockerfile` query parameter (nil
      # when the task names none).
      record Context, bytes : String, dockerfile : String?

      # Build paths real hands the daemon as a remote context instead of
      # tarring them (build_image's own scheme check).
      REMOTE_PREFIXES = ["http://", "https://", "git://", "github.com/", "git@"]

      # Ansible's own CONTAINER_LIMITS_KEYS - build_image() rejects any
      # other key with "Invalid container_limits key <key>".
      CONTAINER_LIMIT_KEYS = ["memory", "memswap", "cpushares", "cpusetcpus"]

      # Runs the build and returns the output lines real collects from
      # the daemon's progress stream (its results["stdout"]).
      def self.build(client : KrikriDocker::Client, settings : JSON::Any, name : String, tag : String) : String
        build_path = settings["path"]?.try(&.as_s?) || ""
        dockerfile = settings["dockerfile"]?.try(&.as_s?)
        headers = HTTP::Headers.new
        body : String? = nil
        context_dockerfile = dockerfile

        unless remote?(build_path)
          context = context_tar(build_path, dockerfile)
          context_dockerfile = context.dockerfile
          body = context.bytes
          headers["Content-Type"] = "application/tar"
        end

        response = client.request("POST", "/build?#{query(settings, name, tag, context_dockerfile)}", headers, body)
        raise KrikriDocker::Errors::DockerAPIError.new(response) unless response.success?

        parse_stream(response.body, name)
      end

      private def self.remote?(build_path : String) : Bool
        REMOTE_PREFIXES.any? { |prefix| build_path.starts_with?(prefix) }
      end

      # The build context tar, built in this (the target-side) process
      # exactly like the module's tar()/process_dockerfile() pair: the
      # .dockerignore patterns filter the walk, the named Dockerfile is
      # never filtered out, and one outside the context is injected under
      # a random ".dockerfile.<hex>" name alongside a .dockerignore that
      # keeps it.
      def self.context_tar(build_path : String, dockerfile : String?) : Context
        patterns = dockerignore_patterns(build_path)
        resolved = resolve_dockerfile(build_path, dockerfile)
        walk_patterns = patterns + ["!#{resolved.name || "Dockerfile"}"]
        members = context_members(build_path, walk_patterns)
        temp_path = nil

        begin
          if name = resolved.name
            if content_path = resolved.injected_path
              members = members.reject { |member| {".dockerignore", name}.includes?(member.name) }
              # The injected .dockerignore only exists inside the tar, so
              # its synthesized text is read from a short-lived temp file.
              temp_path = File.tempname("krikri-dockerignore", ".txt")
              File.write(temp_path, dockerignore_member(patterns, name))
              members << file_member(".dockerignore", temp_path)
              members << file_member(name, content_path)
            end
          end

          io = IO::Memory.new
          ArchiveTar.write(io, members)
          Context.new(io.to_s, resolved.name)
        ensure
          File.delete(temp_path) if temp_path && File.exists?(temp_path)
        end
      end

      private record ResolvedDockerfile, name : String?, injected_path : String?

      # process_dockerfile(): a Dockerfile inside the context is passed by
      # its context-relative path; one anywhere else is read and injected
      # into the tar under a random name.
      private def self.resolve_dockerfile(build_path : String, dockerfile : String?) : ResolvedDockerfile
        return ResolvedDockerfile.new(nil, nil) unless dockerfile

        absolute = File.expand_path(dockerfile, build_path)
        relative = relative_to(absolute, build_path)
        return ResolvedDockerfile.new(relative, nil) if relative

        ResolvedDockerfile.new(".dockerfile.#{Random::Secure.hex(20)}", absolute)
      end

      private def self.relative_to(path : String, root : String) : String?
        base = root.rstrip('/')
        return nil unless path.starts_with?("#{base}/")

        path[(base.size + 1)..]
      end

      # tar()'s synthesized .dockerignore: the context's own patterns plus
      # the injected Dockerfile's name, so the daemon keeps that member.
      private def self.dockerignore_member(patterns : Array(String), dockerfile : String) : String
        lines = patterns.empty? ? [".dockerignore"] : patterns
        (lines + [dockerfile]).join("\n")
      end

      private def self.dockerignore_patterns(build_path : String) : Array(String)
        path = File.join(build_path, ".dockerignore")
        return [] of String unless File.file?(path)

        File.read_lines(path).map(&.strip).reject { |line| line.empty? || line.starts_with?('#') }
      rescue File::Error
        [] of String
      end

      private def self.context_members(root : String, patterns : Array(String)) : Array(ArchiveTar::Member)
        matcher = ContextMatcher.new(root, patterns)
        matcher.files.compact_map do |relative|
          full = File.join(root, relative)
          next nil if File.info(full, follow_symlinks: false).type.socket?

          file_member(relative, full)
        end
      end

      private def self.file_member(relative : String, full_path : String) : ArchiveTar::Member
        info = File.info(full_path, follow_symlinks: false)
        typeflag = if info.symlink?
                     '2'
                   elsif info.directory?
                     '5'
                   elsif info.type.pipe?
                     '6'
                   elsif info.file?
                     '0'
                   else
                     '0'
                   end
        ArchiveTar::Member.new(
          name: relative,
          path: full_path,
          mode: info.permissions.value.to_i64,
          uid: info.owner_id.to_i64,
          gid: info.group_id.to_i64,
          size: typeflag == '0' ? info.size : 0_i64,
          mtime: info.modification_time,
          typeflag: typeflag,
          link_name: typeflag == '2' ? (File.readlink(full_path) rescue "") : "",
        )
      end

      # The daemon's build progress is one JSON object per line; real
      # extracts each line's stream/status text and fails the task on the
      # first line carrying an error.
      private def self.parse_stream(body : String, name : String) : String
        output = [] of String
        body.each_line do |line|
          text = line.strip
          next if text.empty?

          parsed = begin
            JSON.parse(text)
          rescue JSON::ParseException
            next
          end

          extract_output_line(parsed, output)
          error = parsed["error"]?
          raise StreamError.new(stream_error_message(parsed, error, name, output)) if error
        end
        output.join("\n")
      end

      private def self.extract_output_line(line : JSON::Any, output : Array(String)) : Nil
        hash = line.as_h?
        return unless hash && (hash.has_key?("stream") || hash.has_key?("status"))

        text = hash["stream"]?.try(&.as_s?) || hash["status"]?.try(&.as_s?) || ""
        output.concat(text.lines)
      end

      # build_image()'s two f-string shapes: an errorDetail carries code
      # and message, a bare error only its text - both end with the
      # Python list repr of the output lines collected so far.
      private def self.stream_error_message(parsed : JSON::Any, error : JSON::Any, name : String, output : Array(String)) : String
        if detail = parsed["errorDetail"]?
          "Error building #{name} - code: #{python_text(detail["code"]?)}, " \
          "message: #{python_text(detail["message"]?)}, logs: #{python_list_repr(output)}"
        else
          "Error building #{name} - message: #{python_text(error)}, logs: #{python_list_repr(output)}"
        end
      end

      private def self.python_text(value : JSON::Any?) : String
        case raw = value.try(&.raw)
        when Nil    then "None"
        when Bool   then raw ? "True" : "False"
        when String then raw
        else             raw.to_s
        end
      end

      # Python repr of a list of str, printed into the failure message
      # (copy.cr's same helper for its own list-shaped msg).
      private def self.python_list_repr(lines : Array(String)) : String
        "[" + lines.join(", ") do |line|
          line.includes?("'") && !line.includes?('"') ? %("#{line}") : "'#{line}'"
        end + "]"
      end

      private def self.query(settings : JSON::Any, name : String, tag : String, dockerfile : String?) : String
        pairs = [] of String
        pairs << "t=#{KrikriDocker::URL.form_encode("#{name}:#{tag}")}"
        pairs << "q=false"
        rm = boolean(settings, "rm", true)
        pairs << "nocache=#{KrikriDocker::URL.python_bool(boolean(settings, "nocache", false))}"
        pairs << "rm=#{KrikriDocker::URL.python_bool(rm)}"
        pairs << "forcerm=#{KrikriDocker::URL.python_bool(rm)}"
        pairs << "pull=#{KrikriDocker::URL.python_bool(boolean(settings, "pull", false))}"
        pairs << "dockerfile=#{KrikriDocker::URL.form_encode(dockerfile)}" if dockerfile
        add_container_limits(pairs, settings)
        add_json_param(pairs, "buildargs", build_args(settings["args"]?))
        add_json_param(pairs, "cachefrom", string_list(settings["cache_from"]?))
        add_text_param(pairs, "target", settings["target"]?)
        add_text_param(pairs, "networkmode", settings["network"]?)
        add_extra_hosts(pairs, settings["etc_hosts"]?)
        add_text_param(pairs, "platform", settings["platform"]?)
        add_text_param(pairs, "shmsize", settings["shm_size"]?)
        add_json_param(pairs, "labels", docker_dict(settings["labels"]?))
        pairs.join("&")
      end

      private def self.boolean(settings : JSON::Any, key : String, default : Bool) : Bool
        value = settings[key]?
        return default unless value
        value.as_bool? || default
      end

      private def self.add_text_param(pairs : Array(String), key : String, value : JSON::Any?) : Nil
        return unless value
        text = value.as_s? || value.raw.to_s
        pairs << "#{key}=#{KrikriDocker::URL.form_encode(text)}"
      end

      private def self.add_json_param(pairs : Array(String), key : String, value : String?) : Nil
        return unless value
        pairs << "#{key}=#{KrikriDocker::URL.form_encode(value)}"
      end

      # build_image()'s `if self.buildargs:` - an empty dict asks for no
      # buildargs parameter at all.
      private def self.build_args(value : JSON::Any?) : String?
        map = value.try(&.as_h?) || return nil
        return nil if map.empty?

        JSON.build do |json|
          json.object do
            map.each { |key, member| json.field(key, python_text(member)) }
          end
        end
      end

      # clean_dict_booleans_for_docker_api: Go does not accept Python's
      # True/False spellings, so a YAML boolean label/host value goes over
      # as "true"/"false".
      private def self.docker_dict(value : JSON::Any?) : String?
        map = value.try(&.as_h?) || return nil
        return nil if map.empty?

        JSON.build do |json|
          json.object do
            map.each { |key, member| json.field(key, docker_api_text(member)) }
          end
        end
      end

      private def self.docker_api_text(value : JSON::Any) : String
        case value.raw
        when true  then "true"
        when false then "false"
        else            python_text(value)
        end
      end

      private def self.string_list(value : JSON::Any?) : String?
        list = value.try(&.as_a?) || return nil
        return nil if list.empty?

        JSON.build do |json|
          json.array do
            list.each { |member| json.string(python_text(member)) }
          end
        end
      end

      private def self.add_extra_hosts(pairs : Array(String), value : JSON::Any?) : Nil
        map = value.try(&.as_h?) || return
        map.keys.sort!.each do |host|
          pairs << "extrahosts=#{KrikriDocker::URL.form_encode("#{host}:#{docker_api_text(map[host])}")}"
        end
      end

      # The plugin already ran ImageManager's convert_to_bytes over these.
      private def self.add_container_limits(pairs : Array(String), settings : JSON::Any) : Nil
        limits = settings["container_limits"]?.try(&.as_h?) || return
        limits.each_key do |key|
          unless CONTAINER_LIMIT_KEYS.includes?(key)
            raise ConfigurationError.new("Invalid container_limits key #{key}")
          end
        end
        limits.each do |key, value|
          pairs << "#{key}=#{KrikriDocker::URL.form_encode(python_text(value))}"
        end
      end

      # The vendored PatternMatcher/exclude_paths pair: a
      # case-insensitive shell-pattern match over the context-relative
      # paths, where a pattern also excludes everything under the
      # directory it names and a later "!pattern" re-includes.
      private class ContextMatcher
        @patterns : Array(Pattern)

        def initialize(@root : String, patterns : Array(String))
          @patterns = patterns.compact_map { |pattern| Pattern.parse(pattern) }
          @patterns << Pattern.new(false, [".dockerignore"])
        end

        # Sorted the way real's `sorted(exclude_paths(...))` hands the
        # names to tar().
        def files : Array(String)
          result = [] of String
          walk("", result)
          result.sort!
        end

        private def walk(relative_dir : String, result : Array(String)) : Nil
          directory = relative_dir.empty? ? @root : File.join(@root, relative_dir)
          Dir.children(directory).each do |child|
            relative = relative_dir.empty? ? child : "#{relative_dir}/#{child}"
            matched = matches?(relative)
            result << relative unless matched
            full = File.join(@root, relative)
            next unless File.directory?(full) && !File.symlink?(full)
            next if matched && !reinclude_under?(relative)
            walk(relative, result)
          end
        end

        private def matches?(path : String) : Bool
          matched = false
          parent = File.dirname(path)
          parent_dirs = parent.split('/').reject(&.empty?)
          @patterns.each do |pattern|
            hit = pattern.match?(path)
            if !hit && !parent.empty? && pattern.dirs.size <= parent_dirs.size
              hit = pattern.match?(parent_dirs[0, pattern.dirs.size].join("/"))
            end
            matched = !pattern.exclusion? if hit
          end
          matched
        end

        private def reinclude_under?(path : String) : Bool
          @patterns.any? { |pattern| pattern.exclusion? && pattern.cleaned.starts_with?(path) }
        end

        private struct Pattern
          getter? exclusion : Bool
          getter dirs : Array(String)

          def initialize(@exclusion : Bool, @dirs : Array(String))
          end

          def self.parse(raw : String) : Pattern?
            exclusion = raw.starts_with?('!')
            text = exclusion ? raw[1..] : raw
            dirs = normalize(text)
            return nil if dirs.empty?

            new(exclusion, dirs)
          end

          def cleaned : String
            @dirs.join("/")
          end

          def match?(path : String) : Bool
            Glob.match?(path, cleaned)
          end

          private def self.normalize(text : String) : Array(String)
            dirs = [] of String
            text.strip.split('/').each do |part|
              next if part.empty? || part == "."
              if part == ".."
                dirs.pop?
              else
                dirs << part
              end
            end
            dirs
          end
        end
      end

      # The vendored fnmatch: standard shell patterns, both sides
      # lowercased, and `*` crosses "/" (its translate is a plain `.*`).
      private module Glob
        def self.match?(name : String, pattern : String) : Bool
          Regex.new("\\A#{translate(pattern)}\\z", Regex::Options::IGNORE_CASE).matches?(name)
        end

        private def self.translate(pattern : String) : String
          chars = pattern.chars
          builder = String::Builder.new
          index = 0
          while index < chars.size
            char = chars[index]
            case char
            when '*'
              builder << ".*"
            when '?'
              builder << "."
            when '['
              index = append_class(builder, chars, index)
            else
              builder << Regex.escape(char.to_s)
            end
            index += 1
          end
          builder.to_s
        end

        private def self.append_class(builder : String::Builder, chars : Array(Char), start : Int32) : Int32
          close = ((start + 1)...chars.size).find { |index| chars[index] == ']' }
          if close && close > start + 1
            builder << '['
            chars[(start + 1)...close].each_with_index do |char, offset|
              if offset == 0 && char == '!'
                builder << '^'
              else
                builder << Regex.escape(char.to_s)
              end
            end
            builder << ']'
            close
          else
            builder << Regex.escape('['.to_s)
            start
          end
        end
      end
    end
  end
end
