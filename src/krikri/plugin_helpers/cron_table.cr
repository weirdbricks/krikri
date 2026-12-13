require "./ansible_splitlines"

module Krikri
  module PluginHelpers
    # CronTable - pure logic for managing a named entry inside a crontab-style
    # text file, mirroring cron.py's CronTab. `read` builds `lines` with
    # splitlines() and `render` joins them with "\n", appending one trailing
    # newline when the joined text is non-empty and not already terminated -
    # so a CRLF crontab comes back LF, a file ending in blank lines keeps
    # all but the last blank line, and a no-op on a file missing its final
    # newline still rewrites it (main()'s terminating-newline change).
    # Entirely without I/O so it's unit-testable with plain strings.
    module CronTable
      MARKER_PREFIX = "#Ansible: "

      def self.marker(name : String) : String
        "#{MARKER_PREFIX}#{name}"
      end

      # Renders the 5 schedule fields, or a @special_time shorthand that
      # overrides them (matching Ansible's special_time: reboot/daily/etc).
      def self.schedule(minute : String, hour : String, day : String, month : String, weekday : String, special_time : String?) : String
        return "@#{special_time}" if special_time
        "#{minute} #{hour} #{day} #{month} #{weekday}"
      end

      # Renders the entry line itself (schedule + optional user + job),
      # commented out with a leading '#' when disabled.
      def self.render_line(schedule : String, job : String, user : String?, disabled : Bool) : String
        fields = user ? "#{schedule} #{user} #{job}" : "#{schedule} #{job}"
        disabled ? "##{fields}" : fields
      end

      # CronTab.render: '\n'.join(lines), then rstrip('\r\n') + '\n' when
      # non-empty (so lines that themselves end in '\r' lose it, and a
      # final blank line survives as one empty line before the newline).
      def self.render(lines : Array(String)) : String
        joined = lines.join("\n")
        return "" if joined.empty?
        joined.rstrip("\r\n") + "\n"
      end

      def self.split_lines(text : String) : Array(String)
        AnsibleSplitlines.split(text)
      end

      def self.render_text(text : String) : String
        render(split_lines(text))
      end

      # Finds an existing entry the way find_job does: first by the
      # "#Ansible: <name>" marker (the line AFTER the marker is the job),
      # failing that by an exact match of the whole rendered job line -
      # which then adopts the line by inserting the marker above it (or
      # renaming a "#Ansible: None" marker above it). Returns
      # {found, adopt_index, adopt_is_rename}: adopt_index is where to
      # insert/rename the marker when matched by exact job only, or -1
      # for a marker match / no match. A marker on the LAST line has no
      # following line, so find_job never matches it (present appends a
      # fresh block below it; absent leaves it).
      # Phase 1 is the marker scan; phase 2 (only when job is given) is
      # the exact-line scan, which adopts the line: the returned
      # adopt index is where to insert the marker (or, when
      # adopt_is_rename, the blank-marker line to rename). A line whose
      # previous line is another job's marker is skipped and the scan
      # continues, exactly like real's loop falling through.
      def self.find_job(lines : Array(String), name : String, job : String? = nil) : {String?, Int32, Bool}
        comment : String? = nil
        lines.each do |line|
          if comment
            return {line, -1, false} if comment == name
            comment = nil
          elsif line.starts_with?(MARKER_PREFIX)
            comment = line[MARKER_PREFIX.size..]
          end
        end

        if job
          lines.each_with_index do |line, idx|
            next unless line == job
            prev_idx = idx == 0 ? lines.size - 1 : idx - 1
            prev = lines[prev_idx]
            unless prev.starts_with?(MARKER_PREFIX)
              return {line, idx, false}
            end
            # The rename arm compares against do_comment(None), i.e. the
            # literal line "#Ansible: None" - a blank "#Ansible: " marker
            # falls through and find_job returns nothing (add_job then
            # appends a second block below it).
            if prev == marker("None")
              return {line, prev_idx, true}
            end
          end
        end

        {nil, -1, false}
      end

      # Finds/replaces/removes the {marker, entry} block for `name` inside
      # `text`, mirroring find_job/_update_job/add_job. Pass new_line: nil
      # to remove (state: absent). Returns {new_text, changed} with
      # changed as main() decides it: the entry was added, its line
      # differs, adoption inserted/renamed a marker, or (handled by the
      # caller) the file lacks a terminating newline.
      def self.upsert(text : String, name : String, new_line : String?) : {String, Bool}
        lines = split_lines(text)

        if new_line.nil?
          found, _adopt_idx, _adopt_rename = find_job(lines, name)
          return {render(lines), false} unless found
          updated, _changed = update_job(lines, name, nil)
          return {render(updated), true}
        end

        found, adopt_idx, adopt_rename = find_job(lines, name, new_line)
        if found.nil?
          return {render(lines + [marker(name), new_line]), true}
        end
        if adopt_idx >= 0
          adopted = lines.dup
          if adopt_rename
            adopted[adopt_idx] = marker(name)
          else
            adopted.insert(adopt_idx, marker(name))
          end
          return {render(adopted), true}
        end
        return {render(lines), false} if found == new_line
        updated, _changed = update_job(lines, name, new_line)
        {render(updated), true}
      end

      # _update_job: walk the lines; the line after a matching marker is
      # replaced by `job` (or dropped when job is nil), every matching
      # block is rewritten, and a trailing marker with no line after it
      # is dropped from `lines` by the walk (comment stays pending).
      def self.update_job(lines : Array(String), name : String, job : String?) : {Array(String), Bool}
        marker_line = marker(name)
        newlines = [] of String
        comment : String? = nil
        changed = false
        lines.each do |line|
          if comment
            if job
              newlines << comment
              newlines << job
              changed = true if line != job
            else
              changed = true
            end
            comment = nil
          elsif line == marker_line
            comment = line
          else
            newlines << line
          end
        end
        if job && comment
          # _update_job leaves a pending comment unwritten (the loop ends
          # with comment set, never flushed) - but main() only calls
          # update_job after find_job matched a pair, so this is dead
          # in practice; keep real's exact walk.
          changed = false
        end
        {newlines, changed}
      end

      # Every job name currently marked in the text, in file order -
      # real cron.py's get_jobnames (lines carrying the "#Ansible: "
      # marker contribute the text after it), reported as the module
      # result's `jobs` field. Unlike CronVar.var_names this reflects
      # the marker comments, not a parse of the schedule lines.
      def self.job_names(text : String) : Array(String)
        split_lines(text).compact_map do |line|
          line.starts_with?(MARKER_PREFIX) ? line[MARKER_PREFIX.size..] : nil
        end
      end

      # Every environment-variable name currently assigned in the text,
      # in file order - real cron.py's get_envnames (`^\S+=` match, the
      # name being everything before the first '='; no comment
      # exclusion, so a commented-out `#FOO=bar` still counts, exactly
      # like Ansible module), reported as the result's `envs` field.
      def self.env_names(text : String) : Array(String)
        split_lines(text).compact_map do |line|
          next nil unless line.matches?(/^\S+=/)

          line.split('=', 2)[0]
        end
      end

      # The NAME="value" line cron.py's env: yes path writes (decl is
      # always double-quoted, unlike cronvar's raw assignment).
      def self.env_decl(name : String, value : String) : String
        "#{name}=\"#{value}\""
      end

      # find_env: the first line matching `^<name>=` (NAME is a regex in
      # real, so a "." in it matches any character). Returns
      # {index, line} or nil.
      def self.find_env(lines : Array(String), name : String) : {Int32, String}?
        pattern = Regex.new("^#{name}=")
        lines.each_with_index do |line, index|
          return {index, line} if line.matches?(pattern)
        end
        nil
      end

      def self.env_line_for?(line : String, var_name : String) : Bool
        line.matches?(Regex.new("^#{var_name}="))
      end

      # Finds/replaces/removes the ENVIRONMENT-VARIABLE assignment(s) for
      # `name` inside `text` - cron.py's env: yes code path. A NEW
      # variable defaults to the TOP of the file; insertafter/
      # insertbefore position it relative to the named variable, whose
      # absence is a hard failure ("Variable named '%s' not found.")
      # only on the add path - an existing variable is updated in place
      # regardless of the insert options (add_env is never called).
      #
      # Returns {new_text, changed, missing_insert_target}.
      def self.upsert_env(text : String, name : String, decl : String?, insert_after : String?, insert_before : String?) : {String, Bool, String?}
        lines = split_lines(text)
        found = find_env(lines, name)

        if decl.nil?
          return {render(lines), false, nil} unless found
          updated = update_env(lines, name, nil)
          return {render(updated), true, nil}
        end

        if found.nil?
          target = insert_after || insert_before
          if target
            found_target = find_env(lines, target)
            return {text, false, target} unless found_target
            idx = found_target[0]
            inserted = lines.dup
            inserted.insert(insert_after ? idx + 1 : idx, decl)
            return {render(inserted), true, nil}
          end
          return {render([decl] + lines), true, nil}
        end

        return {render(lines), false, nil} if found[1] == decl
        {render(update_env(lines, name, decl)), true, nil}
      end

      # _update_env: every line matching `^name=` is replaced (or dropped
      # when decl is nil); other lines pass through.
      def self.update_env(lines : Array(String), name : String, decl : String?) : Array(String)
        newlines = [] of String
        lines.each do |line|
          if env_line_for?(line, name)
            newlines << decl if decl
          else
            newlines << line
          end
        end
        newlines
      end
    end
  end
end
