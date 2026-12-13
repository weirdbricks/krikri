describe "divergence corpus" do
  it "replays 2265-sapcar-empty-chdir" do
    expected, actual, report = divergence_transcripts(2265, "sapcar-empty-chdir")
    assert_equal(expected, actual, report)
  end
end
