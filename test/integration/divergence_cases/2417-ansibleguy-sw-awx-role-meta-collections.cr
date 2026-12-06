describe "divergence corpus" do
  it "replays 2417-ansibleguy-sw-awx-role-meta-collections" do
    expected, actual, report = divergence_transcripts(2417, "ansibleguy-sw-awx-role-meta-collections")
    assert_equal(expected, actual, report)
  end
end
