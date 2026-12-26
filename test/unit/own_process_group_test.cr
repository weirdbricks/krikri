require "../minitest_helper"
require "../../src/krikri/own_process_group"

describe "OwnProcessGroup" do
  it "uses setsid where it exists" do
    Krikri::OwnProcessGroup.argv(["a", "b"], "/usr/bin/setsid", "/usr/bin/perl").must_equal(["/usr/bin/setsid", "--", "a", "b"])
  end

  it "leads its own group through perl, with the arguments and exit code intact" do
    skip "no perl" unless perl = Process.find_executable("perl")
    # Prints whether the shell leads its own process group.
    leader = ["/bin/sh", "-c", "test \"$(ps -o pgid= -p $$ | tr -d ' ')\" = $$ && echo leader; exit 3"]
    argv = Krikri::OwnProcessGroup.argv(leader, nil, perl)
    output = IO::Memory.new
    status = Process.run(argv.first, argv[1..], output: output)
    output.to_s.strip.must_equal("leader")
    status.exit_code.must_equal(3)
  end

  it "runs the command as it is with neither" do
    Krikri::OwnProcessGroup.argv(["a", "b"], nil, nil).must_equal(["a", "b"])
  end
end
