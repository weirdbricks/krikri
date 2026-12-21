describe "divergence corpus" do
  it "replays 3171-gitlab-async-timeout-changed" do
    expected, actual, report = divergence_transcripts(3171, "gitlab-async-timeout-changed")
    assert_equal(expected, actual, report)
  end
end
