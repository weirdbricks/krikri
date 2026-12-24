describe "divergence corpus" do
  it "replays 3333-shim-deprecate" do
    expected, actual, report = divergence_transcripts(3333, "shim-deprecate")
    assert_equal(expected, actual, report)
  end
end
