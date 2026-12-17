describe "divergence corpus" do
  it "replays 2973-amtega-packages-dnf-async-stderr" do
    expected, actual, report = divergence_transcripts(2973, "amtega-packages-dnf-async-stderr")
    assert_equal(expected, actual, report)
  end
end
