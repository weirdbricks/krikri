describe "divergence corpus" do
  it "replays 3443-strict-bool-python-repr" do
    expected, actual, report = divergence_transcripts(3443, "strict-bool-python-repr")
    assert_equal(expected, actual, report)
  end
end
