describe "divergence corpus" do
  it "replays 3569-python-lookup-templar" do
    expected, actual, report = divergence_transcripts(3569, "python-lookup-templar")
    assert_equal(expected, actual, report)
  end
end
