describe "divergence corpus" do
  it "replays 2866-realpath-nonstrict" do
    expected, actual, report = divergence_transcripts(2866, "realpath-nonstrict")
    assert_equal(expected, actual, report)
  end
end
