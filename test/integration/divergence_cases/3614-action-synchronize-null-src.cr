describe "divergence corpus" do
  it "replays 3614-action-synchronize-null-src" do
    expected, actual, report = divergence_transcripts(3614, "action-synchronize-null-src")
    assert_equal(expected, actual, report)
  end
end
