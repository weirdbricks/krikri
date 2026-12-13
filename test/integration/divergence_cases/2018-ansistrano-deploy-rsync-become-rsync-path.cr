describe "divergence corpus" do
  it "replays 2018-ansistrano-deploy-rsync-become-rsync-path" do
    expected, actual, report = divergence_transcripts(2018, "ansistrano-deploy-rsync-become-rsync-path")
    assert_equal(expected, actual, report)
  end
end
