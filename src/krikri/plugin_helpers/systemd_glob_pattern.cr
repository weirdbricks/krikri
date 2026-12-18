module Krikri
  # ansible's systemd module refuses glob metacharacters in the unit name
  # before it runs any systemctl command, probing the characters in the
  # fixed order `*`, `?`, `[` (systemd_service.py's `for globpattern in
  # (r"*", r"?", r"[")` loop just after the argument spec). The service
  # action plugin dispatches to that module on a systemd host, so both
  # entry points fail with the same wording and the same first match.
  module SystemdGlobPattern
    PATTERNS = {"*", "?", "["}

    def self.rejection_message(unit : String) : String?
      PATTERNS.each do |pattern|
        if unit.includes?(pattern)
          return "This module does not currently support using glob patterns, found '#{pattern}' in service name: #{unit}"
        end
      end
      nil
    end
  end
end
