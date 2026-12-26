from ansible.plugins.lookup import LookupBase


class LookupModule(LookupBase):
    def __init__(self, loader=None, templar=None, **kwargs):
        super(LookupModule, self).__init__(loader=loader, templar=templar, **kwargs)
        self.ctor_literal = templar.template("{{ x }}")
        self.ctor_var = templar.template(templar.available_variables.get("nested", ""))

    def run(self, terms, variables=None, **kwargs):
        return [
            "ctor_literal=%s" % self.ctor_literal,
            "ctor_var=%s" % self.ctor_var,
            "avail_x=%s" % self._templar.available_variables.get("x"),
            "avail_nested=%s" % self._templar.available_variables.get("nested"),
            "term0=%s" % self._templar.template(terms[0]),
            "var_nested=%s" % self._templar.template(variables.get("nested")),
            "var_built=%s" % self._templar.template(variables.get("built")),
            "literal=%s" % self._templar.template("{{ x }}"),
            "term_registered=%s" % self._templar.template(terms[1]),
            "var_registered=%s" % self._templar.template(variables.get("reg", {}).get("stdout")),
            "line_registered=%s" % self._templar.template(variables.get("reg", {}).get("stdout_lines")),
            "term_unsafe=%s" % self._templar.template(terms[2]),
            "var_unsafe=%s" % self._templar.template(variables.get("unsafe_var")),
        ]
