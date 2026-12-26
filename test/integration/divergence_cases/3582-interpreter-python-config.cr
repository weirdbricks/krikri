describe "divergence corpus" do
  it "replays 3582-interpreter-python-config" do
    expected, actual, report = divergence_transcripts(3582, "interpreter-python-config")
    assert_equal(expected, actual, report)
  end
end
