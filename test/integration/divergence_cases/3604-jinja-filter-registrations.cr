describe "divergence corpus" do
  it "replays 3604-jinja-filter-registrations" do
    expected, actual, report = divergence_transcripts(3604, "jinja-filter-registrations")
    assert_equal(expected, actual, report)
  end
end
