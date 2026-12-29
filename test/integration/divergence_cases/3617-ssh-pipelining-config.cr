describe "divergence corpus" do
  it "replays 3617-ssh-pipelining-config" do
    expected, actual, report = divergence_transcripts(3617, "ssh-pipelining-config")
    assert_equal(expected, actual, report)
  end
end
