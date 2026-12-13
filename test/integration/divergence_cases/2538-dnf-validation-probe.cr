describe "divergence corpus" do
  it "replays 2538-dnf-validation-probe" do
    expected, actual, report = divergence_transcripts(2538, "dnf-validation-probe")
    assert_equal(expected, actual, report)
  end
end
