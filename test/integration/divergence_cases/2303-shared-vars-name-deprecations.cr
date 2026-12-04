describe "divergence corpus" do
  it "replays 2303-shared-vars-name-deprecations" do
    expected, actual, report = divergence_transcripts(2303, "shared-vars-name-deprecations")
    assert_equal(expected, actual, report)
  end
end
