describe "divergence corpus" do
  it "replays 3617-ssh-use-tty-false" do
    expected, actual, report = divergence_transcripts(3617, "ssh-use-tty-false")
    assert_equal(expected, actual, report)
  end
end
