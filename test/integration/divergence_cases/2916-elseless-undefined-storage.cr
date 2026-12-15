describe "divergence corpus" do
  it "replays 2916-elseless-undefined-storage" do
    expected, actual, report = divergence_transcripts(2916, "elseless-undefined-storage")
    assert_equal(expected, actual, report)
  end
end
