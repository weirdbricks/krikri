require "../minitest_helper"
require "../../src/krikri/krikri_jinja_filters"
require "../../src/krikri/variable_substitutor/filter_engine"
require "../../src/krikri/filters/filter_names"

private FILTER_DISPATCH_SOURCE = File.expand_path("../../src/krikri/filters/filter_dispatch.cr", __DIR__)

# The hand-written `case filter_name` labels in FilterEngine#dispatch_filter
# (top-level `when` arms only, continuation lines joined; nested inner case
# labels are indented deeper and ignored).
private def dispatch_source_filter_names : Set(String)
  lines = File.read_lines(FILTER_DISPATCH_SOURCE)
  start = lines.index { |line| line.includes?("private def dispatch_filter") }
  raise "dispatch_filter not found in #{FILTER_DISPATCH_SOURCE}" unless start
  names = Set(String).new
  i = start + 1
  while i < lines.size
    line = lines[i]
    break if line.matches?(/^      (?:private )?def /)
    if matched = line.match(/^        when\s+(.*)$/)
      text = matched[1]
      while text.rstrip.ends_with?(",") && i + 1 < lines.size
        i += 1
        text += " " + lines[i].strip
      end
      text.scan(/"([^"]+)"/) { |name_match| names << name_match[1] }
    end
    i += 1
  end
  names
end

describe "filter name registry hygiene (audit batch 3c)" do
  it "derives KNOWN_FILTER_NAMES from the single dispatch table and keeps deletions explicit" do
    Krikri::VariableSubstitutor::FilterEngine::KNOWN_FILTER_NAMES.to_a.sort
      .must_equal(Krikri::FilterNames::DISPATCH.sort)
    Krikri::FilterNames::DELETED.each do |name|
      Krikri::FilterNames::DISPATCH.includes?(name).must_equal(false)
      Krikri::VariableSubstitutor::FilterEngine::KNOWN_FILTER_NAMES.includes?(name).must_equal(false)
      Krikri::KrikriJinjaFilters::BASE_ENGINE_FILTER_NAMES.includes?(name).must_equal(false)
    end
  end

  it "pins every top-level dispatch branch to the shared dispatch table" do
    dispatch_source_filter_names.must_equal(Krikri::FilterNames::DISPATCH_SET)
  end

  it "pins engine registrations to the dispatch table plus the documented engine-only names" do
    registered = Krikri::KrikriJinjaFilters::BASE_ENGINE_FILTER_NAMES
    (Krikri::FilterNames::DISPATCH_SET - registered).empty?.must_equal(true)
    (registered - Krikri::FilterNames::DISPATCH_SET).to_a.sort
      .must_equal(Krikri::FilterNames::ENGINE_ONLY.sort)
  end
end
