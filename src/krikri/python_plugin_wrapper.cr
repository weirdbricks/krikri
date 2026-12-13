module Krikri
  # The one place that decides which argument Jinja2 injects ahead of the
  # piped value for a controller-side Python plugin - shared by EVERY
  # wrapper (PythonFilterRunner's and PythonTestRunner's), so neither can
  # drift from the other again.
  #
  # A plugin declaring `@pass_environment` used to be called as
  # `plugin(value)`, so the piped value landed in the environment slot:
  # cchurch.admin-users exposes jinja2's own `do_unique` as
  # `admin_users_unique`, and that function is jinja2's async_variant
  # wrapper, which reads `args[0].is_async` before forwarding anything -
  # krikri therefore failed a `with_items:` that real ansible skips
  # ("'_AnsibleLazyTemplateList' object has no attribute 'is_async'",
  # issue #2483). @pass_eval_context had the same hole.
  #
  # The wording for a plugin that raises lives in PluginFailure, which
  # these wrappers' Crystal side emits.
  module PythonPluginWrapper
    extend self

    # Python source shared verbatim by both wrappers: each splices it into
    # its own WRAPPER heredoc on a line of its own, so the emitted script
    # carries one copy of the pass-argument rules. Indented like the
    # wrappers' own heredocs on purpose - the identical indent is what
    # strips back to module-level Python on both sides.
    PASS_ARG_SUPPORT = <<-PYTHON
      def _pass_arg_kind(func):
          # Which argument Jinja2 puts ahead of the piped value for this
          # function, or None for a plain one. jinja2 >= 3.0 records the
          # declaration on the function itself as `jinja_pass_arg` (a
          # _PassArg member, whose `.name` is the kind); jinja2 < 3.0's
          # decorators set a boolean marker instead. Same detection
          # jinja2's own _PassArg.from_obj does, so a plugin is dispatched
          # the way the engine would have.
          kind = getattr(getattr(func, "jinja_pass_arg", None), "name", None)
          if kind in ("context", "eval_context", "environment"):
              return kind
          for marker, marker_kind in (("contextfilter", "context"),
                                      ("evalcontextfilter", "eval_context"),
                                      ("environmentfilter", "environment")):
              if getattr(func, marker, False):
                  return marker_kind
          return None


      class _StubContext(object):
          # Minimal stand-in for jinja2.runtime.Context: covers the
          # variable-lookup patterns custom plugins actually use
          # (context.get / context.resolve / context['name'] /
          # context.vars / context.get_all) over the play vars snapshot
          # krikri passes in. Plugins reaching for environment machinery
          # beyond this are outside what a JSON-marshaled subprocess can
          # offer.
          def __init__(self, variables):
              self.vars = variables
              self.parent = variables
              self._environment = None

          @property
          def environment(self):
              # Built on first read, like jinja2's own Context.environment
              # proxy: a real AnsibleEnvironment costs an ansible import,
              # and the overwhelming majority of @pass_context plugins
              # never look at it.
              if self._environment is None:
                  self._environment = _plugin_environment()
              return self._environment

          def resolve(self, name, default=None):
              return self.vars.get(name, default)

          def get(self, key, default=None):
              return self.vars.get(key, default)

          def get_all(self):
              return self.vars

          def __getitem__(self, key):
              return self.vars[key]

          def __contains__(self, key):
              return key in self.vars


      class _StubEvalContext(object):
          # What a @pass_eval_context plugin gets: the environment it can
          # look items up in, plus the eval-time flags such a plugin
          # reads. Ansible has autoescape off for the whole run.
          autoescape = False
          volatile = False

          def __init__(self, environment):
              self.environment = environment


      class _StubEnvironment(object):
          # Only reached when jinja2 cannot be imported, which a plugin
          # declaring one of these pass-arguments could not have done
          # either - kept so the wrapper never crashes on a hand-marked
          # function.
          is_async = False
          autoescape = False

          def __init__(self):
              self.filters = {}
              self.tests = {}
              self.globals = {}

          def getitem(self, obj, argument):
              try:
                  return obj[argument]
              except (AttributeError, TypeError, LookupError):
                  if isinstance(argument, str) and hasattr(obj, argument):
                      return getattr(obj, argument)
                  return None

          def getattr(self, obj, attribute):
              try:
                  return getattr(obj, attribute)
              except AttributeError:
                  return None


      _plugin_environments = []


      def _make_environment():
          # Real ansible hands a plugin ITS AnsibleEnvironment, so a filter
          # may legitimately read `.is_async` off it (jinja2's
          # async_variant wrapper does exactly that before running the sync
          # body), resolve attribute chains through `.getitem`, or report
          # its type name - issue #2483's role surfaces the last of those.
          # Use that very class when this interpreter has it (the wrapper
          # only runs under an interpreter that can import ansible), then
          # plain jinja2 (what it subclasses), then the stub above.
          try:
              from ansible._internal._templating._jinja_bits import AnsibleEnvironment
              return AnsibleEnvironment()
          except Exception:
              pass
          try:
              import jinja2
              return jinja2.Environment()
          except Exception:
              return _StubEnvironment()


      def _plugin_environment():
          if not _plugin_environments:
              _plugin_environments.append(_make_environment())
          return _plugin_environments[0]


      def _pass_args(func, variables):
          # The leading positional arguments Jinja2 would inject, and
          # nothing at all for a plain plugin.
          kind = _pass_arg_kind(func)
          if kind == "context":
              return [_StubContext(variables)]
          if kind == "eval_context":
              return [_StubEvalContext(_plugin_environment())]
          if kind == "environment":
              return [_plugin_environment()]
          return []
      PYTHON
  end
end
