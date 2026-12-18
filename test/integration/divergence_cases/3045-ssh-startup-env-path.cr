describe "divergence corpus" do
  it "replays 3045-ssh-startup-env-path" do
    expected, actual, report = divergence_transcripts(3045, "ssh-startup-env-path")
    assert_equal(expected, actual, report)
  end
end
