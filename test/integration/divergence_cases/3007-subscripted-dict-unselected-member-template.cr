describe "divergence corpus" do
  it "replays 3007-subscripted-dict-unselected-member-template" do
    expected, actual, report = divergence_transcripts(3007, "subscripted-dict-unselected-member-template")
    assert_equal(expected, actual, report)
  end
end
