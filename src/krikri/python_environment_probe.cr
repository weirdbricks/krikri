require "json"

module Krikri
  # The one-shot probe of the system Python behind the -vv startup banner's
  # version lines (python version, jinja version, pyyaml/libyaml, and where
  # ansible itself is importable). ansible-playbook derives all of these from
  # its own interpreter; the probe asks the python3 on PATH the same questions
  # instead of hardcoding the values.
  module PythonEnvironmentProbe
    # The probe printed JSON, but not the object of string values it promises.
    class ShapeError < Exception; end

    SCRIPT = <<-PY
      import json, os, sys
      out = {"python_version": sys.version.strip(), "python_executable": sys.executable}
      try:
          import ansible
          out["ansible_location"] = os.path.dirname(ansible.__file__)
      except Exception:
          pass
      try:
          import jinja2
          out["jinja_version"] = jinja2.__version__
      except Exception:
          pass
      try:
          import yaml
          s = yaml.__version__
          if getattr(yaml, "__with_libyaml__", False):
              try:
                  s += " (with libyaml v%s)" % yaml._yaml.get_version_string()
              except Exception:
                  s += " (with libyaml)"
          out["pyyaml_version"] = s
      except Exception:
          pass
      print(json.dumps(out))
      PY

    # Runs the probe and returns its values, with the reason when it failed.
    # A failed probe returns no values and the reason as the message. The
    # rescue names every error the guarded code can raise: spawning a missing
    # or non-executable python3 (File::NotFoundError and File::AccessDeniedError
    # are both IO::Error), output that is not JSON (JSON::ParseException), and
    # JSON of another shape (ShapeError). Nothing else is caught.
    def self.run : {Hash(String, String), String?}
      output = Process.run("python3", ["-c", SCRIPT],
        output: Process::Redirect::Pipe, error: Process::Redirect::Close) do |proc|
        proc.output.gets_to_end
      end
      {parse(output), nil}
    rescue error : IO::Error | JSON::ParseException | ShapeError
      {Hash(String, String).new, error.message || error.class.name}
    end

    # The probe's output as a name => value map. Every value must be a string,
    # because the script prints only strings; anything else is a shape error,
    # not something to stringify.
    def self.parse(output : String) : Hash(String, String)
      object = JSON.parse(output.strip).as_h?
      raise ShapeError.new("the probe did not print a JSON object") unless object
      object.each_with_object(Hash(String, String).new) do |(key, value), values|
        text = value.as_s?
        raise ShapeError.new("the probe's #{key} value is not a string") unless text
        values[key] = text
      end
    end
  end
end
