describe "divergence corpus" do
  it "replays 3154-sudoers-full-audit" do
    expected, actual, report = divergence_transcripts(3154, "sudoers-full-audit")
    assert_equal(expected, actual, report)
  end
end
