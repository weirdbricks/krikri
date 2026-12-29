describe "divergence corpus" do
  it "replays 3621-filter-int-float-builtins" do
    expected, actual, report = divergence_transcripts(3621, "filter-int-float-builtins")
    assert_equal(expected, actual, report)
  end
end
