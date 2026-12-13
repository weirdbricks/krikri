describe "divergence corpus" do
  it "replays 2553-dnf5-alias-overwrite" do
    expected, actual, report = divergence_transcripts(2553, "dnf5-alias-overwrite")
    assert_equal(expected, actual, report)
  end
end
