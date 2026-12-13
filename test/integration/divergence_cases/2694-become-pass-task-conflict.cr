describe "divergence corpus" do
  it "replays 2694-become-pass-task-conflict" do
    expected, actual, report = divergence_transcripts(2694, "become-pass-task-conflict")
    assert_equal(expected, actual, report)
  end
end
