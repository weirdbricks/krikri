describe "divergence corpus" do
  it "replays 3617-ssh-args-sources" do
    expected, actual, report = divergence_transcripts(3617, "ssh-args-sources")
    assert_equal(expected, actual, report)
  end
end
