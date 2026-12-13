describe "divergence corpus" do
  it "replays 2563-known-hosts-alias-and-errors" do
    expected, actual, report = divergence_transcripts(2563, "known-hosts-alias-and-errors")
    assert_equal(expected, actual, report)
  end
end
