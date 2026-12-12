describe "divergence corpus" do
  it "replays 2662-list-for-scalar-option" do
    expected, actual, report = divergence_transcripts(2662, "list-for-scalar-option")
    assert_equal(expected, actual, report)
  end
end
