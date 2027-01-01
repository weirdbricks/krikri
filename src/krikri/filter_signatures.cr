require "krikri-jinja/krikri_jinja"

module Krikri
  # CPython-style binding signatures for the ansible-core filter plugins
  # registered on krikri-jinja (and mirrored by the hand-rolled FilterEngine
  # dispatch).  The binding rules and error wording live once in
  # KrikriJinja::ArgValidation; these tables only describe each plugin's
  # Python callable (including the piped value as an implicit parameter).
  module FilterSignatures
    TERNARY = KrikriJinja::ArgValidation.signature(
      "ternary", min: 3, max: 4,
      keywords: ["true_val", "false_val", "none_val"],
      pos: ["true_val", "false_val", "none_val"])

    MANDATORY = KrikriJinja::ArgValidation.signature(
      "mandatory", min: 1, max: 2, keywords: ["msg"], pos: ["msg"])

    GROUPBY = KrikriJinja::ArgValidation.signature(
      "sync_do_groupby", min: 3, max: 5, implicit: 2,
      keywords: ["attribute", "default", "case_sensitive"],
      pos: ["attribute", "default", "case_sensitive"])

    FLATTEN = KrikriJinja::ArgValidation.signature(
      "flatten", min: 1, max: 3,
      keywords: ["levels", "skip_nulls"], pos: ["levels", "skip_nulls"])

    REGEX_REPLACE = KrikriJinja::ArgValidation.signature(
      "regex_replace", min: 1, max: 7,
      keywords: ["pattern", "replacement", "ignorecase", "multiline", "count", "mandatory_count"],
      pos: ["pattern", "replacement", "ignorecase", "multiline", "count", "mandatory_count"])

    JSON_DUMPS_KEYWORDS = ["skipkeys", "ensure_ascii", "check_circular", "allow_nan",
                           "cls", "indent", "separators", "default", "sort_keys",
                           "profile", "vault_to_text", "preprocess_unsafe"]
    TO_JSON = KrikriJinja::ArgValidation.signature(
      "to_json", min: 1, max: 4, keywords: JSON_DUMPS_KEYWORDS,
      pos: ["profile", "vault_to_text", "preprocess_unsafe"],
      keyword_owner: "JSONEncoder.__init__")

    ZIP         = KrikriJinja::ArgValidation.signature("zip", min: 1, max: nil)
    ZIP_LONGEST = KrikriJinja::ArgValidation.signature(
      "zip_longest", min: 1, max: nil, keywords: ["fillvalue"])
    PRODUCT = KrikriJinja::ArgValidation.signature(
      "product", min: 1, max: nil, keywords: ["repeat"])

    # union/intersect/difference/symmetric_difference are @pass_environment
    # functions `f(environment, a, b)`, so the error names 3 positional
    # parameters while the piped value is `a` and explicit arguments are `b`.
    def self.operation_signature(filter_name : String) : KrikriJinja::ArgValidation::Signature
      KrikriJinja::ArgValidation.signature(filter_name, min: 3, max: 3, implicit: 2,
        keywords: ["b"], pos: ["b"])
    end

    def self.error(sig : KrikriJinja::ArgValidation::Signature, arg_count : Int32,
                   kwargs_keys : Enumerable(String)) : String?
      KrikriJinja::ArgValidation.error_for(sig, arg_count, kwargs_keys)
    end

    # Raise the binding failure in the natural krikri shape: a bare message
    # for FilterEngine.apply to wrap as "The filter plugin ... failed", or
    # the already-wrapped PluginFailure text for engine registrations.
    def self.check!(sig : KrikriJinja::ArgValidation::Signature, arg_count : Int32,
                    kwargs_keys : Enumerable(String)) : Nil
      if message = error(sig, arg_count, kwargs_keys)
        raise message
      end
    end
  end
end
