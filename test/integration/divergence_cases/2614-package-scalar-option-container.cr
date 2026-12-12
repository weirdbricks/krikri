describe "divergence corpus" do
  it "replays 2614-package-scalar-option-container" do
    expected, actual, report = divergence_transcripts(2614, "package-scalar-option-container")
    assert_equal(expected, actual, report)
  end
end
