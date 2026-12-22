describe "divergence corpus" do
  it "replays 3185-adservice-role-name-leading-space" do
    expected, actual, report = divergence_transcripts(3185, "adservice-role-name-leading-space")
    assert_equal(expected, actual, report)
  end
end
