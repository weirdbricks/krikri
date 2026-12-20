describe "divergence corpus" do
  it "replays 3117-facts-modules-package-only" do
    expected, actual, report = divergence_transcripts(3117, "facts-modules-package-only")
    assert_equal(expected, actual, report)
  end
end
