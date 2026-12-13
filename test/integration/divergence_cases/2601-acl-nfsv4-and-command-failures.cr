describe "divergence corpus" do
  it "replays 2601-acl-nfsv4-and-command-failures" do
    expected, actual, report = divergence_transcripts(2601, "acl-nfsv4-and-command-failures")
    assert_equal(expected, actual, report)
  end
end
