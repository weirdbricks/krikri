describe "divergence corpus" do
  it "replays 3743-template-ansible-search-path" do
    expected, actual, report = divergence_transcripts(3743, "template-ansible-search-path")
    assert_equal(expected, actual, report)
  end
end
