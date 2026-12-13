describe "divergence corpus" do
  it "replays 2640-ufw-branch-direction-guards" do
    expected, actual, report = divergence_transcripts(2640, "ufw-branch-direction-guards")
    assert_equal(expected, actual, report)
  end
end
