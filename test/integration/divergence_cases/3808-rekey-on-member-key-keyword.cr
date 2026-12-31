describe "divergence corpus" do
  it "replays 3808-rekey-on-member-key-keyword" do
    expected, actual, report = divergence_transcripts(3808, "rekey-on-member-key-keyword")
    assert_equal(expected, actual, report)
  end
end
