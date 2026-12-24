describe "divergence corpus" do
  it "replays 3432-role-dedup-tags-never-selected" do
    expected, actual, report = divergence_transcripts(3432, "role-dedup-tags-never-selected")
    assert_equal(expected, actual, report)
  end
end
