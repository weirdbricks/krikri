require "json"
require "c/pwd"
require "c/sys/stat"
require "c/unistd"

module Krikri
  module PluginHelpers
    # ansible-core's `_internal/_templating/_template_vars.generate_ansible_template_vars`:
    # the metadata variables shared by `template:` and `lookup('template')`.
    # One generator keeps the action plugin and the lookup plugin from
    # drifting on the magic-var set (issue #3744).
    module TemplateMetadata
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
        managed = include_ansible_managed ? "Ansible managed" : nil
        destpath = dest_path ? JSON::Any.new(dest_path) : JSON::Any.new(nil)
        Metadata.new(path, fullpath, System.hostname, uid_value(uid),
          destpath, mtime, Time.local, managed)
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
