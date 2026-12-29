describe "divergence corpus" do
  it "replays 3615-alias-warnings" do
    expected, actual, report = divergence_transcripts(3615, "alias-warnings")
    assert_equal(expected, actual, report)
  end
end
