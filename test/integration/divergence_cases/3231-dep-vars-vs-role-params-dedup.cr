describe "divergence corpus" do
  it "replays 3231-dep-vars-vs-role-params-dedup" do
    expected, actual, report = divergence_transcripts(3231, "dep-vars-vs-role-params-dedup")
    assert_equal(expected, actual, report)
  end
end
