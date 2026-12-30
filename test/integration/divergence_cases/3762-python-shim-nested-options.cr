describe "divergence corpus" do
  it "replays 3762-python-shim-nested-options" do
    expected, actual, report = divergence_transcripts(3762, "python-shim-nested-options")
    assert_equal(expected, actual, report)
  end
end
