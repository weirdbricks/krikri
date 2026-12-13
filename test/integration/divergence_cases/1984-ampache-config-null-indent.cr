describe "divergence corpus" do
  it "replays 1984-ampache-config-null-indent" do
    expected, actual, report = divergence_transcripts(1984, "ampache-config-null-indent")
    assert_equal(expected, actual, report)
  end
end
