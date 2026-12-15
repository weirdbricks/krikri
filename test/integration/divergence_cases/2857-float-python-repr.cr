describe "divergence corpus" do
  it "replays 2857-float-python-repr" do
    expected, actual, report = divergence_transcripts(2857, "float-python-repr")
    assert_equal(expected, actual, report)
  end
end
