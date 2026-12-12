describe "divergence corpus" do
  it "replays 2683-container-repr-escapes" do
    expected, actual, report = divergence_transcripts(2683, "container-repr-escapes")
    assert_equal(expected, actual, report)
  end
end
