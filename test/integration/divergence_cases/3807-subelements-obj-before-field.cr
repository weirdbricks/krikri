describe "divergence corpus" do
  it "replays 3807-subelements-obj-before-field" do
    expected, actual, report = divergence_transcripts(3807, "subelements-obj-before-field")
    assert_equal(expected, actual, report)
  end
end
