describe "divergence corpus" do
  it "replays 2106-gather-facts-silent-ssh-transport" do
    expected, actual, report = divergence_transcripts(2106, "gather-facts-silent-ssh-transport")
    assert_equal(expected, actual, report)
  end
end
