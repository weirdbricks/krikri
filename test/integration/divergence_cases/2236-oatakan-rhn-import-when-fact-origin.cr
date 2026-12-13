describe "divergence corpus" do
  it "replays 2236-oatakan-rhn-import-when-fact-origin" do
    expected, actual, report = divergence_transcripts(2236, "oatakan-rhn-import-when-fact-origin")
    assert_equal(expected, actual, report)
  end
end
