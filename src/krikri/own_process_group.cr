module Krikri
  # Wraps a command so it runs in a process group of its own, which lets a
  # timeout kill the command together with everything it started. Linux has
  # setsid(1); macOS does not, but ships perl. With neither, the command runs
  # as it is and only the command itself can be killed.
  module OwnProcessGroup
    PERL_EXEC = "setpgrp(0, 0); exec { $ARGV[0] } @ARGV; exit 127"

    def self.argv(command : Array(String), setsid : String? = Process.find_executable("setsid"),
                  perl : String? = Process.find_executable("perl")) : Array(String)
      if setsid
        [setsid, "--"] + command
      elsif perl
        [perl, "-e", PERL_EXEC] + command
      else
        command
      end
    end
  end
end
