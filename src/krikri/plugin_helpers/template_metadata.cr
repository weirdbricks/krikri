require "json"
require "c/pwd"
require "c/sys/stat"
require "c/unistd"
require "../ansible_config"
require "../task_executor/result_display"

module Krikri
  module PluginHelpers
    # ansible-core's `_internal/_templating/_template_vars.generate_ansible_template_vars`:
    # the metadata variables shared by `template:` and `lookup('template')`.
    # One generator keeps the action plugin and the lookup plugin from
    # drifting on the magic-var set (issue #3744).
    module TemplateMetadata
      DEFAULT_MANAGED_STR = "Ansible managed"

      # ansible-core substitutes these three names into the configured
      # DEFAULT_MANAGED_STR with str.format before strftime, then marks the
      # result trusted-as-template so the metadata variables render.
      MANAGED_FIELDS = {
        "host" => "{{ template_host }}",
        "uid"  => "{{ template_uid }}",
        "file" => "{{ template_path }}",
      }

      # Metadata for one template source file, matching ansible-core's
      # generate_ansible_template_vars: path is the src/term AS GIVEN,
      # fullpath its absolute path, host uname()[1], uid the passwd name (or
      # numeric uid when no entry), destpath None for a lookup, mtime the
      # file's local mtime, run_date now, and ansible_managed only when the
      # caller did not already define that variable.
      struct Metadata
        getter path : String
        getter fullpath : String
        getter host : String
        getter uid : JSON::Any
        getter destpath : JSON::Any
        getter mtime : Time?
        getter run_date : Time
        getter ansible_managed : String?

        def initialize(@path : String, @fullpath : String, @host : String, @uid : JSON::Any,
                       @destpath : JSON::Any, @mtime : Time?, @run_date : Time,
                       @ansible_managed : String?)
        end

        # JSON-friendly values (the hand-rolled evaluator's variable store is
        # JSON::Any); the datetime fields are Python str(datetime) text here
        # and are overlaid with real DateTime host objects by the caller's
        # extra-values scope.
        def to_json_vars : Hash(String, JSON::Any)
          vars = {} of String => JSON::Any
          vars["template_path"] = JSON::Any.new(@path)
          vars["template_fullpath"] = JSON::Any.new(@fullpath)
          vars["template_host"] = JSON::Any.new(@host)
          vars["template_uid"] = @uid
          vars["template_destpath"] = @destpath
          if mtime = @mtime
            vars["template_mtime"] = JSON::Any.new(TemplateMetadata.format_datetime(mtime))
          end
          vars["template_run_date"] = JSON::Any.new(TemplateMetadata.format_datetime(@run_date))
          if managed = @ansible_managed
            vars["ansible_managed"] = JSON::Any.new(managed)
          end
          vars
        end
      end

      def self.format_datetime(time : Time) : String
        text = time.to_s("%Y-%m-%d %H:%M:%S")
        microsecond = time.nanosecond // 1000
        text += ".#{microsecond.to_s.rjust(6, '0')}" if microsecond != 0
        text
      end

      def self.generate(path : String, resolved : String,
                        include_ansible_managed : Bool,
                        dest_path : String? = nil) : Metadata
        fullpath = File.expand_path(resolved)
        uid : LibC::UidT = LibC.getuid
        stat = LibC::Stat.new
        uid = stat.st_uid if LibC.stat(fullpath, pointerof(stat)) == 0
        mtime : Time? = nil
        begin
          mtime = File.info(fullpath).modification_time.in(Time::Location.local)
        rescue
        end
        host = System.hostname
        uid_json = uid_value(uid)
        managed = if include_ansible_managed
                    configured = AnsibleConfig.get("defaults", "ansible_managed")
                    ResultDisplay.emit_default_managed_str_deprecation if configured
                    build_ansible_managed(configured || DEFAULT_MANAGED_STR, path, host, uid_json, mtime)
                  end
        destpath = dest_path ? JSON::Any.new(dest_path) : JSON::Any.new(nil)
        Metadata.new(path, fullpath, host, uid_json,
          destpath, mtime, Time.local, managed)
      end

      # Python's str.format over the three named fields ansible offers,
      # including `{{`/`}}` escaping; then platform strftime at the source
      # file's mtime; then the trusted-as-template metadata references.
      private def self.build_ansible_managed(template : String, path : String, host : String,
                                             uid : JSON::Any, mtime : Time?) : String
        formatted = format_managed_template(template)
        stamped = (mtime || Time.local).to_s(formatted)
        stamped
          .gsub("{{ template_host }}") { host }
          .gsub("{{ template_uid }}") { uid.raw.to_s }
          .gsub("{{ template_path }}") { path }
      end

      private def self.format_managed_template(template : String) : String
        String.build do |io|
          chars = template.chars
          i = 0
          while i < chars.size
            char = chars[i]
            if char == '{'
              if i + 1 < chars.size && chars[i + 1] == '{'
                io << '{'
                i += 2
                next
              end
              close = chars.index('}', i + 1)
              raise KeyError.new("unknown DEFAULT_MANAGED_STR field") unless close
              field = chars[(i + 1)...close].join
              field = field.split('!', 2).first.split(':', 2).first
              value = MANAGED_FIELDS[field]?
              raise KeyError.new("unknown DEFAULT_MANAGED_STR field") unless value
              io << value
              i = close + 1
            elsif char == '}'
              if i + 1 < chars.size && chars[i + 1] == '}'
                io << '}'
                i += 2
              else
                raise ArgumentError.new("invalid DEFAULT_MANAGED_STR format")
              end
            else
              io << char
              i += 1
            end
          end
        end
      end

      private def self.uid_value(uid : LibC::UidT) : JSON::Any
        if name = passwd_name(uid)
          JSON::Any.new(name)
        else
          JSON::Any.new(uid.to_i64)
        end
      end

      # getpwuid_r's passwd name for *uid* (stdlib struct layout via c/pwd),
      # nil when the uid has no passwd entry.
      private def self.passwd_name(uid : LibC::UidT) : String?
        buffer_size = 16 * 1024
        loop do
          buffer = Bytes.new(buffer_size)
          entry = uninitialized LibC::Passwd
          result = Pointer(LibC::Passwd).null
          error = LibC.getpwuid_r(uid, pointerof(entry), buffer.to_unsafe, buffer.size, pointerof(result))
          if result
            pointer = entry.pw_name
            return nil if pointer.null?
            name = String.new(pointer)
            return name.empty? ? nil : name
          end
          return nil unless error == Errno::ERANGE.value
          buffer_size *= 4
          return nil if buffer_size > 1024 * 1024
        end
      end
    end
  end
end
