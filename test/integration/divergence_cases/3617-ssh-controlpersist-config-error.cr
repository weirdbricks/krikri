describe "divergence corpus" do
  it "replays 3617-ssh-controlpersist-config-error" do
    expected, actual, report = divergence_transcripts(3617, "ssh-controlpersist-config-error")
    assert_equal(expected, actual, report)
  end
end
