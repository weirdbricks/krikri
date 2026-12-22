describe "divergence corpus" do
  it "replays 3183-ssh-argv-shape" do
    expected, actual, report = divergence_transcripts(3183, "ssh-argv-shape")
    assert_equal(expected, actual, report)
  end
end
