describe "divergence corpus" do
  it "replays 2206-kawaz-postfix-relay-filter-plugin-stderr-write" do
    expected, actual, report = divergence_transcripts(2206, "kawaz-postfix-relay-filter-plugin-stderr-write")
    assert_equal(expected, actual, report)
  end
end
