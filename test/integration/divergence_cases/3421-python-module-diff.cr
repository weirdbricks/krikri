describe "divergence corpus" do
  it "replays 3421-python-module-diff" do
    expected, actual, report = divergence_transcripts(3421, "python-module-diff")
    assert_equal(expected, actual, report)
  end
end
