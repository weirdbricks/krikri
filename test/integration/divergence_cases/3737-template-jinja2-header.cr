describe "divergence corpus" do
  it "replays 3737-template-jinja2-header" do
    expected, actual, report = divergence_transcripts(3737, "template-jinja2-header")
    assert_equal(expected, actual, report)
  end
end
