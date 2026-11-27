# frozen_string_literal: true

require "timeout"

module SelfAgency
  # Outcome of running one example against one version of a method.
  # +outcome+ is a short description such as "returned 3" or
  # "raised TypeError: nil can't be coerced into Integer".
  ExampleResult = Data.define(:example, :passed, :outcome) do
    alias_method :passed?, :passed
  end

  # Report returned by +_improve+.
  #
  #   method_name  Symbol
  #   improved     true when a better version was installed
  #   before       Array<ExampleResult> for the version that was live on entry
  #   after        Array<ExampleResult> for the version that is live on return
  #   attempts     Array<Hash> one per LLM round: :round, :code, :accepted, :reason,
  #                and :results (Array<ExampleResult>, or nil when the candidate
  #                was rejected before it could be run)
  #   code         source of the version that is live on return
  Improvement = Data.define(:method_name, :improved, :before, :after, :attempts, :code) do
    alias_method :improved?, :improved

    def total         = before.size
    def passed_before = before.count(&:passed)
    def passed_after  = after.count(&:passed)
    def all_passed?   = after.all?(&:passed)
  end

  EXAMPLE_KEYS       = %i[args kwargs returns raises].freeze
  OUTCOME_MAX_LENGTH = 200

  # ---------------------------------------------------------------------------
  # Public instance API
  # ---------------------------------------------------------------------------

  # Return the examples recorded for +method_name+, or an empty array.
  def _examples_for(method_name)
    name = method_name.to_sym
    self_agency_examples[name] ||
      self.class.self_agency_source_owner(name)&.self_agency_class_examples&.[](name) ||
      []
  end

  # Revise a generated method against its examples.
  #
  # The current version is scored first; when every example passes, no LLM
  # call is made. Otherwise the LLM is asked for a successor up to +rounds+
  # times. A candidate is scored on a clone of the receiver and never
  # becomes live unless it keeps the method's name and parameters, breaks no
  # example that passed before, and fixes at least one that failed.
  #
  # @param method_name [Symbol, String] a method created by +_()+
  # @param examples [Array<Hash>, nil] replaces the recorded examples when given
  # @param rounds [Integer, nil] LLM rounds (defaults to config.improvement_rounds)
  # @return [Improvement]
  # @raise [Error] if the method was not generated, or has no examples
  # @raise [ArgumentError] if an example is malformed
  # @raise [GenerationError] if the LLM returns nil or cannot be reached
  def _improve(method_name, examples: nil, rounds: nil)
    self.class.self_agency_mutex.synchronize do
      SelfAgency.ensure_configured!

      name    = method_name.to_sym
      current = self_agency_generated_method(name)
      self_agency_store_examples(name, self_agency_normalize_examples(examples)) if examples

      ctx = self_agency_improvement_context(name, current)
      raise Error, "no examples recorded for #{name.inspect}; pass examples:" if ctx[:examples].empty?

      before   = self_agency_score(self_agency_trial_module(current[:code], ctx[:scope]), ctx)
      best     = { code: current[:code], results: before }
      attempts = self_agency_improvement_rounds(ctx, best, rounds || SelfAgency.configuration.improvement_rounds)
      winner   = attempts.reverse.find { |attempt| attempt[:accepted] }

      self_agency_install_improvement(ctx, winner) if winner

      Improvement.new(
        method_name: name,
        improved:    !winner.nil?,
        before:      before,
        after:       winner ? winner[:results] : before,
        attempts:    attempts.map { |attempt| attempt.slice(:round, :code, :accepted, :reason, :results) },
        code:        winner ? winner[:code] : current[:code]
      )
    end
  end

  private

  # ---------------------------------------------------------------------------
  # Examples
  # ---------------------------------------------------------------------------

  def self_agency_examples
    @self_agency_examples ||= {}
  end

  def self_agency_store_examples(name, examples)
    self_agency_examples[name] = examples
    self.class.self_agency_class_examples[name] = examples
  end

  # Validate +examples+ and return them in canonical, frozen form:
  # each a Hash with :args, :kwargs, and exactly one of :returns / :raises.
  def self_agency_normalize_examples(examples)
    unless examples.is_a?(Array) && examples.all?(Hash)
      raise ArgumentError, "examples: must be an Array of Hashes"
    end

    examples.map { |example| self_agency_normalize_example(example) }.freeze
  end

  def self_agency_normalize_example(example)
    unknown = example.keys - EXAMPLE_KEYS
    raise ArgumentError, "unknown example key(s): #{unknown.inspect}" unless unknown.empty?
    unless example.key?(:returns) ^ example.key?(:raises)
      raise ArgumentError, "each example needs exactly one of returns: or raises:"
    end

    args   = example.fetch(:args, [])
    kwargs = example.fetch(:kwargs, {})
    raise ArgumentError, "example args: must be an Array" unless args.is_a?(Array)
    raise ArgumentError, "example kwargs: must be a Hash" unless kwargs.is_a?(Hash)
    if example.key?(:raises) && !(example[:raises].is_a?(Class) && example[:raises] <= Exception)
      raise ArgumentError, "example raises: must be an exception class"
    end

    { args: args, kwargs: kwargs }.merge(example.slice(:returns, :raises)).freeze
  end

  # ---------------------------------------------------------------------------
  # Looking up what is being improved
  # ---------------------------------------------------------------------------

  # Return { code:, description:, scope: } for a method created by _().
  # Singleton-scope methods live on this instance; instance- and class-scope
  # methods are shared, so the class-level record is the live one.
  def self_agency_generated_method(name)
    if self_agency_scopes[name] == :singleton
      return { code: self_agency_sources[name], description: self_agency_descriptions[name], scope: :singleton }
    end

    owner = self.class.self_agency_source_owner(name)
    unless owner
      raise Error, "no generated source for #{name.inspect}; only methods created by _() can be improved"
    end

    {
      code:        owner.self_agency_class_sources[name],
      description: owner.self_agency_class_descriptions[name],
      scope:       owner.self_agency_class_scopes[name] || :instance
    }
  end

  # Everything a round needs to know that does not change between rounds.
  # :params is the parameter list every candidate must keep.
  def self_agency_improvement_context(name, current)
    {
      name:        name,
      scope:       current[:scope],
      description: current[:description],
      examples:    _examples_for(name),
      params:      self_agency_trial_module(current[:code], current[:scope]).instance_method(name).parameters
    }
  end

  # ---------------------------------------------------------------------------
  # Scoring
  # ---------------------------------------------------------------------------

  # Evaluate +code+ into a throwaway sandboxed module. Nothing is installed
  # on the class or the instance.
  def self_agency_trial_module(code, scope)
    code = code.gsub(/\bdef\s+self\./, "def ") if scope == :class
    mod  = Module.new { include SelfAgency::Sandbox }
    mod.module_eval(code, "(self_agency trial)", 1)
    mod
  end

  # Return the object an example runs against: a clone of the instance, or
  # of the class for :class scope, so a trial cannot rebind the original's
  # instance variables. Override when your class needs a different stand-in.
  def self_agency_trial_receiver(scope)
    (scope == :class ? self.class : self).clone(freeze: false)
  end

  # Run every example against the version held in +mod+.
  def self_agency_score(mod, ctx)
    ctx[:examples].map do |example|
      receiver = self_agency_trial_receiver(ctx[:scope])
      receiver.singleton_class.prepend(mod)
      self_agency_run_example(receiver, ctx[:name], example)
    end
  end

  # Call +name+ on +receiver+ with the example's arguments and judge the result.
  def self_agency_run_example(receiver, name, example)
    value = Timeout.timeout(SelfAgency.configuration.example_timeout) do
      receiver.public_send(name, *example[:args], **example[:kwargs])
    end
    self_agency_judge(example, value: value)
  rescue StandardError, ScriptError, ::SecurityError, SystemStackError => e
    self_agency_judge(example, error: e)
  end

  # Compare what happened with what the example expects.
  def self_agency_judge(example, value: nil, error: nil)
    passed = if example.key?(:raises)
      !error.nil? && error.is_a?(example[:raises])
    else
      error.nil? && value == example[:returns]
    end
    outcome = error ? "raised #{error.class}: #{error.message}" : "returned #{value.inspect}"

    ExampleResult.new(example: example, passed: passed, outcome: self_agency_truncate(outcome))
  end

  def self_agency_truncate(text, max = OUTCOME_MAX_LENGTH)
    text.length > max ? "#{text[0, max]}..." : text
  end

  # ---------------------------------------------------------------------------
  # Selection
  # ---------------------------------------------------------------------------

  # Return nil when +after+ is a strict improvement on +before+, otherwise
  # the reason the candidate is rejected.
  def self_agency_rejection(name, before, after)
    broken = before.zip(after).select { |was, now| was.passed && !now.passed }.map(&:last)
    unless broken.empty?
      calls = broken.map { |result| self_agency_example_call(name, result.example) }.join(", ")
      return "broke #{broken.size} example(s) that passed before: #{calls}"
    end
    return "fixed none of the failing examples" unless after.count(&:passed) > before.count(&:passed)

    nil
  end

  # Return nil when +mod+ defines exactly +name+ with +params+, otherwise
  # the reason the candidate is rejected.
  def self_agency_signature_error(mod, name, params)
    defined = mod.instance_methods(false) + mod.private_instance_methods(false)
    unless defined == [name]
      return "must define exactly one method named #{name}, but defined: #{defined.join(', ')}"
    end

    actual = mod.instance_method(name).parameters
    return "parameter list changed from #{params.inspect} to #{actual.inspect}" unless actual == params

    nil
  end

  # Validate, load and score a candidate.
  # Returns [rejection_reason_or_nil, results_or_nil].
  def self_agency_assess(code, ctx, best_results)
    self_agency_validate!(code)
    mod = self_agency_trial_module(code, ctx[:scope])
    if (reason = self_agency_signature_error(mod, ctx[:name], ctx[:params]))
      return [reason, nil]
    end

    results = self_agency_score(mod, ctx)
    [self_agency_rejection(ctx[:name], best_results, results), results]
  rescue StandardError => e
    [e.message, nil]
  end

  # ---------------------------------------------------------------------------
  # The loop
  # ---------------------------------------------------------------------------

  # Ask for successors until every example passes or +rounds+ run out.
  # Returns the attempts in order; each accepted attempt builds on the last.
  def self_agency_improvement_rounds(ctx, best, rounds)
    attempts = []
    rejected = nil

    rounds.times do |index|
      break if best[:results].all?(&:passed)

      self_agency_log(:improve, "Improvement round #{index + 1}/#{rounds} for #{ctx[:name]}")
      attempt = self_agency_improvement_attempt(ctx, best, rejected).merge(round: index + 1)
      attempts << attempt
      self_agency_log(:improve, attempt[:accepted] ? "Candidate accepted" : "Candidate rejected: #{attempt[:reason]}")

      if attempt[:accepted]
        best     = attempt
        rejected = nil
      else
        rejected = attempt
      end
    end

    attempts
  end

  # One LLM round: ask for a successor to +best+ and assess it.
  def self_agency_improvement_attempt(ctx, best, rejected)
    raw = self_agency_ask_with_template(:improve, **self_agency_improvement_vars(ctx, best, rejected))
    raise GenerationError.new("Improvement failed (LLM returned nil)", stage: :improve) unless raw

    code            = self_agency_sanitize(raw)
    reason, results = self_agency_assess(code, ctx, best[:results])

    { code: code, results: results, accepted: reason.nil?, reason: reason }
  end

  # Build the variables for the improve template.
  def self_agency_improvement_vars(ctx, best, rejected)
    self_agency_generation_vars.merge(
      description:    ctx[:description],
      current_code:   best[:code],
      example_report: self_agency_example_report(ctx[:name], best[:results]),
      previous_code:  rejected && rejected[:code],
      previous_error: rejected && self_agency_rejection_feedback(ctx[:name], rejected)
    )
  end

  def self_agency_rejection_feedback(name, rejected)
    return rejected[:reason] unless rejected[:results]

    "#{rejected[:reason]}\n#{self_agency_example_report(name, rejected[:results])}"
  end

  # Make the winning candidate the live version and record it.
  def self_agency_install_improvement(ctx, winner)
    self_agency_silence_redefinition(ctx[:name], ctx[:scope])
    self_agency_eval(winner[:code], ctx[:scope])
    self_agency_record(ctx[:name], winner[:code], ctx[:description], ctx[:scope])
    passed = winner[:results].count(&:passed)
    self_agency_log(:complete, "Improved #{ctx[:name]}: #{passed}/#{winner[:results].size} examples pass")
  end

  # Replacing a method is the point of an improvement, so keep Ruby from
  # warning "method redefined" under -w. Aliasing a method to itself marks
  # it as intentionally replaceable without ever leaving it undefined.
  def self_agency_silence_redefinition(name, scope)
    mod = scope == :singleton ? self_agency_singleton_sandbox_module : self.class.self_agency_sandbox_module(scope)
    return unless mod.instance_methods(false).include?(name) || mod.private_instance_methods(false).include?(name)

    mod.alias_method(name, name)
  end

  # ---------------------------------------------------------------------------
  # Rendering examples for the LLM
  # ---------------------------------------------------------------------------

  # e.g. "add(1, 2)" or "scale(3, by: 2)"
  def self_agency_example_call(name, example)
    args = example[:args].map(&:inspect) + example[:kwargs].map { |key, value| "#{key}: #{value.inspect}" }
    "#{name}(#{args.join(', ')})"
  end

  # One line per example: the call, what it should do, and what it did.
  def self_agency_example_report(name, results)
    results.map do |result|
      example  = result.example
      expected = example.key?(:raises) ? "raise #{example[:raises]}" : "return #{example[:returns].inspect}"
      status   = result.passed ? "PASSED" : "FAILED (#{result.outcome})"
      "- #{self_agency_example_call(name, example)} should #{expected}: #{status}"
    end.join("\n")
  end
end
