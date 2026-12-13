describe "divergence corpus" do
  it "replays 2523-deferred-scalar-name-origin" do
    expected, actual, report = divergence_transcripts(2523, "deferred-scalar-name-origin")
    assert_equal(expected, actual, report)
  end
end
