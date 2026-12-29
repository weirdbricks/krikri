describe "divergence corpus" do
  it "replays 3617-ssh-control-path-dir" do
    expected, actual, report = divergence_transcripts(3617, "ssh-control-path-dir")
    assert_equal(expected, actual, report)
  end
end
