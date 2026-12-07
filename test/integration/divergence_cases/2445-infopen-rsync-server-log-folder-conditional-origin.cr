describe "divergence corpus" do
  it "replays 2445-infopen-rsync-server-log-folder-conditional-origin" do
    expected, actual, report = divergence_transcripts(2445, "infopen-rsync-server-log-folder-conditional-origin")
    assert_equal(expected, actual, report)
  end
end
