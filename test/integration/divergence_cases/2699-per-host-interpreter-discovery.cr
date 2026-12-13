describe "divergence corpus" do
  it "replays 2699-per-host-interpreter-discovery" do
    expected, actual, report = divergence_transcripts(2699, "per-host-interpreter-discovery")
    assert_equal(expected, actual, report)
  end
end
