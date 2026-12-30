describe "divergence corpus" do
  it "replays 3695-pow-float-overflow" do
    expected, actual, report = divergence_transcripts(3695, "pow-float-overflow")
    assert_equal(expected, actual, report)
  end
end
