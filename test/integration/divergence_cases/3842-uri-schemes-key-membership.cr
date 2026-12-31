describe "divergence corpus" do
  it "replays 3842-uri-schemes-key-membership" do
    expected, actual, report = divergence_transcripts(3842, "uri-schemes-key-membership")
    assert_equal(expected, actual, report)
  end
end
