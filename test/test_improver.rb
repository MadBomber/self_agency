# frozen_string_literal: true

require "test_helper"

class TestImprover < Minitest::Test
  BAD_ADD  = "def sa_add(a, b)\n  a - b\nend"
  GOOD_ADD = "def sa_add(a, b)\n  a + b\nend"

  ADD_EXAMPLES = [
    { args: [2, 0], returns: 2 },
    { args: [2, 3], returns: 5 },
    { args: [1, 1], returns: 2 }
  ].freeze

  def setup
    SelfAgency.reset!
    configure_self_agency!
  end

  # Build an instance of a fresh class whose LLM is stubbed.
  # +generate+ is returned for the generate stage; +improve+ is a queue of
  # responses for successive improve rounds. Returns [object, llm_calls].
  def build(generate:, improve: [], klass: Class.new { include SelfAgency })
    obj   = klass.new
    calls = []
    queue = improve.dup
    obj.define_singleton_method(:self_agency_ask_with_template) do |name, **vars|
      calls << [name, vars]
      case name
      when :shape    then "a shaped specification"
      when :generate then generate
      when :improve  then queue.shift
      end
    end
    [obj, calls]
  end

  def improve_calls(calls) = calls.select { |name, _| name == :improve }

  # --------------------------------------------------------------------------
  # Recording examples
  # --------------------------------------------------------------------------

  def test_underscore_records_examples_for_the_generated_method
    obj, = build(generate: GOOD_ADD)
    obj._("add two numbers", examples: [{ args: [1, 2], returns: 3 }])

    assert_equal [{ args: [1, 2], kwargs: {}, returns: 3 }], obj._examples_for(:sa_add)
  end

  def test_examples_are_visible_from_another_instance_of_the_class
    obj, = build(generate: GOOD_ADD)
    obj._("add two numbers", examples: ADD_EXAMPLES)

    assert_equal 3, obj.class.new._examples_for(:sa_add).size
  end

  def test_examples_for_returns_empty_array_when_none_recorded
    obj, = build(generate: GOOD_ADD)
    obj._("add two numbers")

    assert_equal [], obj._examples_for(:sa_add)
    assert_equal [], obj._examples_for(:never_generated)
  end

  def test_underscore_rejects_malformed_examples_before_calling_the_llm
    obj, calls = build(generate: GOOD_ADD)

    assert_raises(ArgumentError) { obj._("add", examples: [{ args: [1, 2] }]) }
    assert_empty calls
  end

  # --------------------------------------------------------------------------
  # _improve — preconditions
  # --------------------------------------------------------------------------

  def test_improve_raises_without_configure
    obj, = build(generate: BAD_ADD)
    obj._("add", examples: ADD_EXAMPLES)
    SelfAgency.reset!

    assert_raises(SelfAgency::Error) { obj._improve(:sa_add) }
  end

  def test_improve_raises_for_a_method_that_was_not_generated
    obj, = build(generate: BAD_ADD)

    error = assert_raises(SelfAgency::Error) { obj._improve(:to_s) }
    assert_match(/no generated source/, error.message)
  end

  def test_improve_raises_when_no_examples_are_recorded
    obj, = build(generate: BAD_ADD)
    obj._("add")

    error = assert_raises(SelfAgency::Error) { obj._improve(:sa_add) }
    assert_match(/no examples/, error.message)
  end

  def test_improve_raises_generation_error_when_llm_returns_nil
    obj, = build(generate: BAD_ADD, improve: [nil])
    obj._("add", examples: ADD_EXAMPLES)

    error = assert_raises(SelfAgency::GenerationError) { obj._improve(:sa_add) }
    assert_equal :improve, error.stage
  end

  # --------------------------------------------------------------------------
  # _improve — outcomes
  # --------------------------------------------------------------------------

  def test_improve_makes_no_llm_call_when_every_example_passes
    obj, calls = build(generate: GOOD_ADD)
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add)

    refute report.improved?
    assert report.all_passed?
    assert_empty report.attempts
    assert_empty improve_calls(calls)
  end

  def test_improve_installs_a_version_that_fixes_failing_examples
    obj, = build(generate: BAD_ADD, improve: [GOOD_ADD])
    obj._("add", examples: ADD_EXAMPLES)
    assert_equal(-1, obj.sa_add(2, 3))

    report = obj._improve(:sa_add)

    assert report.improved?
    assert_equal :sa_add, report.method_name
    assert_equal 1, report.passed_before
    assert_equal 3, report.passed_after
    assert_equal 3, report.total
    assert_equal GOOD_ADD, report.code
    assert_equal 5, obj.sa_add(2, 3)
    assert_equal 5, obj.class.new.sa_add(2, 3)
  end

  def test_improve_records_a_new_version_and_updates_source
    obj, = build(generate: BAD_ADD, improve: [GOOD_ADD])
    obj._("add two numbers", examples: ADD_EXAMPLES)
    obj._improve(:sa_add)

    versions = obj.class._source_versions_for(:sa_add)
    assert_equal [BAD_ADD, GOOD_ADD], versions.map { |v| v[:code] }
    assert_equal %i[instance instance], versions.map { |v| v[:scope] }
    assert_equal "add two numbers", versions.last[:description]
    assert_includes obj._source_for(:sa_add), "a + b"
    assert_includes obj.class._source_for(:sa_add), "a + b"
  end

  def test_improve_fires_the_lifecycle_hook_for_the_new_version
    obj, = build(generate: BAD_ADD, improve: [GOOD_ADD], klass: Class.new(HookTracker))
    obj._("add", examples: ADD_EXAMPLES)
    obj._improve(:sa_add)

    assert_equal [BAD_ADD, GOOD_ADD], obj.generated_log.map { |entry| entry[:code] }
    assert_equal :instance, obj.generated_log.last[:scope]
  end

  def test_improve_accepts_examples_that_replace_the_recorded_ones
    obj, = build(generate: BAD_ADD, improve: [GOOD_ADD])
    obj._("add")

    report = obj._improve(:sa_add, examples: [{ args: [4, 4], returns: 8 }])

    assert report.improved?
    assert_equal 1, obj._examples_for(:sa_add).size
  end

  def test_improve_rejects_a_candidate_that_breaks_a_passing_example
    # Fixes (2, 3) and (1, 1) but breaks (2, 0), which passed before.
    trade = "def sa_add(a, b)\n  b.zero? ? 0 : a + b\nend"
    obj, = build(generate: BAD_ADD, improve: [trade])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add, rounds: 1)

    refute report.improved?
    assert_match(/broke 1 example/, report.attempts.first[:reason])
    assert_match(/sa_add\(2, 0\)/, report.attempts.first[:reason])
    assert_equal(-1, obj.sa_add(2, 3))
    assert_equal BAD_ADD, report.code
  end

  def test_improve_rejects_a_candidate_that_fixes_nothing
    obj, = build(generate: BAD_ADD, improve: ["def sa_add(a, b)\n  a - b - 0\nend"])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add, rounds: 1)

    refute report.improved?
    assert_equal "fixed none of the failing examples", report.attempts.first[:reason]
    assert_equal 1, obj.class._source_versions_for(:sa_add).size
  end

  def test_improve_accepts_a_partial_fix
    # Fixes (1, 1) only; (2, 3) still fails.
    partial = "def sa_add(a, b)\n  a == b ? a * 2 : a - b\nend"
    obj, = build(generate: BAD_ADD, improve: [partial])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add, rounds: 1)

    assert report.improved?
    refute report.all_passed?
    assert_equal 2, report.passed_after
  end

  def test_later_rounds_build_on_an_accepted_partial_fix
    partial = "def sa_add(a, b)\n  a == b ? a * 2 : a - b\nend"
    obj, calls = build(generate: BAD_ADD, improve: [partial, GOOD_ADD])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add)

    assert_equal 3, report.passed_after
    assert_equal [true, true], report.attempts.map { |a| a[:accepted] }
    assert_equal partial, improve_calls(calls).last[1][:current_code]
    # Only the final winner becomes a version.
    assert_equal [BAD_ADD, GOOD_ADD], obj.class._source_versions_for(:sa_add).map { |v| v[:code] }
  end

  def test_improve_stops_after_the_configured_number_of_rounds
    useless = "def sa_add(a, b)\n  a - b - 0\nend"
    obj, calls = build(generate: BAD_ADD, improve: [useless] * 10)
    obj._("add", examples: ADD_EXAMPLES)
    SelfAgency.configuration.improvement_rounds = 2

    report = obj._improve(:sa_add)

    assert_equal 2, improve_calls(calls).size
    assert_equal [1, 2], report.attempts.map { |a| a[:round] }
  end

  def test_attempts_carry_the_example_results_of_each_candidate
    useless = "def sa_add(a, b)\n  a - b - 0\nend"
    obj, = build(generate: BAD_ADD, improve: [useless, "this is not ruby", GOOD_ADD])
    obj._("add", examples: ADD_EXAMPLES)

    scored, unscored, winner = obj._improve(:sa_add, rounds: 3).attempts

    assert_equal ADD_EXAMPLES.size, scored[:results].size
    refute scored[:results].all?(&:passed?)
    assert_nil unscored[:results]
    assert winner[:results].all?(&:passed?)
  end

  def test_improve_stops_as_soon_as_every_example_passes
    obj, calls = build(generate: BAD_ADD, improve: [GOOD_ADD, GOOD_ADD, GOOD_ADD])
    obj._("add", examples: ADD_EXAMPLES)

    obj._improve(:sa_add, rounds: 3)

    assert_equal 1, improve_calls(calls).size
  end

  # --------------------------------------------------------------------------
  # _improve — what the LLM is told
  # --------------------------------------------------------------------------

  def test_first_round_sends_description_code_and_example_results
    obj, calls = build(generate: BAD_ADD, improve: [GOOD_ADD])
    obj._("add two numbers", examples: ADD_EXAMPLES)
    obj._improve(:sa_add)

    vars = improve_calls(calls).first[1]
    assert_equal "add two numbers", vars[:description]
    assert_equal BAD_ADD, vars[:current_code]
    assert_includes vars[:example_report], "- sa_add(2, 0) should return 2: PASSED"
    assert_includes vars[:example_report], "- sa_add(2, 3) should return 5: FAILED (returned -1)"
    assert_nil vars[:previous_code]
    assert_nil vars[:previous_error]
  end

  def test_a_rejected_candidate_is_fed_back_on_the_next_round
    useless = "def sa_add(a, b)\n  a - b - 0\nend"
    obj, calls = build(generate: BAD_ADD, improve: [useless, GOOD_ADD])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add)

    vars = improve_calls(calls).last[1]
    assert report.improved?
    assert_equal useless, vars[:previous_code]
    assert_match(/fixed none of the failing examples/, vars[:previous_error])
    assert_match(/sa_add\(2, 3\) should return 5: FAILED/, vars[:previous_error])
    assert_equal BAD_ADD, vars[:current_code]
  end

  # --------------------------------------------------------------------------
  # _improve — invariants a candidate must keep
  # --------------------------------------------------------------------------

  def assert_rejected(candidate, pattern)
    obj, = build(generate: BAD_ADD, improve: [candidate])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add, rounds: 1)

    refute report.improved?
    assert_match pattern, report.attempts.first[:reason]
    assert_equal(-1, obj.sa_add(2, 3))
  end

  def test_candidate_with_renamed_parameter_is_rejected
    assert_rejected "def sa_add(x, b)\n  x + b\nend", /parameter list changed/
  end

  def test_candidate_with_extra_parameter_is_rejected
    assert_rejected "def sa_add(a, b, c = 0)\n  a + b + c\nend", /parameter list changed/
  end

  def test_candidate_with_a_different_method_name_is_rejected
    assert_rejected "def sa_sum(a, b)\n  a + b\nend", /exactly one method named sa_add/
  end

  def test_candidate_with_an_extra_helper_method_is_rejected
    assert_rejected "def sa_add(a, b)\n  sa_h(a, b)\nend\n\ndef sa_h(a, b)\n  a + b\nend",
                    /exactly one method named sa_add/
  end

  def test_candidate_with_a_dangerous_pattern_is_rejected
    assert_rejected "def sa_add(a, b)\n  system('true')\n  a + b\nend", /dangerous pattern/
  end

  def test_candidate_with_a_syntax_error_is_rejected
    assert_rejected "def sa_add(a, b)\n  a +\nend end", /syntax error/
  end

  def test_candidate_wrapped_in_markdown_fences_is_sanitized
    obj, = build(generate: BAD_ADD, improve: ["```ruby\n#{GOOD_ADD}\n```"])
    obj._("add", examples: ADD_EXAMPLES)

    report = obj._improve(:sa_add)

    assert report.improved?
    assert_equal GOOD_ADD, report.code
  end

  # --------------------------------------------------------------------------
  # _improve — a trial never touches the live object
  # --------------------------------------------------------------------------

  def test_scoring_does_not_rebind_the_receivers_instance_variables
    klass = Class.new do
      include SelfAgency
      attr_reader :count

      def initialize = @count = 0
    end
    bad  = "def sa_bump(by)\n  @count -= by\nend"
    good = "def sa_bump(by)\n  @count += by\nend"
    obj, = build(generate: bad, improve: [good], klass: klass)
    obj._("bump", examples: [{ args: [2], returns: 2 }, { args: [5], returns: 5 }])

    report = obj._improve(:sa_bump)

    assert report.improved?
    assert_equal 0, obj.count
  end

  def test_a_recursive_candidate_calls_itself_not_the_live_version
    bad  = "def sa_fact(n)\n  n <= 1 ? 0 : n * sa_fact(n - 1)\nend"
    good = "def sa_fact(n)\n  n <= 1 ? 1 : n * sa_fact(n - 1)\nend"
    obj, = build(generate: bad, improve: [good])
    obj._("factorial", examples: [{ args: [1], returns: 1 }, { args: [5], returns: 120 }])

    report = obj._improve(:sa_fact)

    assert_equal 0, report.passed_before
    assert_equal 2, report.passed_after
    assert_equal 120, obj.sa_fact(5)
  end

  def test_improve_works_on_a_frozen_object
    obj, = build(generate: BAD_ADD, improve: [GOOD_ADD])
    obj._("add", examples: ADD_EXAMPLES)
    obj.freeze

    assert obj._improve(:sa_add).improved?
  end

  # --------------------------------------------------------------------------
  # _improve — expectations other than a plain return value
  # --------------------------------------------------------------------------

  def test_raises_examples_and_kwargs_examples
    bad  = "def sa_scale(n, by: 1)\n  n + by\nend"
    good = "def sa_scale(n, by: 1)\n  raise ArgumentError, 'by must be positive' unless by.positive?\n  n * by\nend"
    obj, calls = build(generate: bad, improve: [good])
    obj._("scale", examples: [
      { args: [3], kwargs: { by: 2 }, returns: 6 },
      { args: [3], kwargs: { by: 0 }, raises: ArgumentError }
    ])

    report = obj._improve(:sa_scale)

    assert_equal 0, report.passed_before
    assert_equal 2, report.passed_after
    report_text = improve_calls(calls).first[1][:example_report]
    assert_includes report_text, "- sa_scale(3, by: 2) should return 6: FAILED (returned 5)"
    assert_includes report_text, "- sa_scale(3, by: 0) should raise ArgumentError: FAILED (returned 3)"
  end

  def test_an_example_that_hangs_counts_as_a_failure
    SelfAgency.configuration.example_timeout = 0.05
    hang = "def sa_add(a, b)\n  loop { }\nend"
    obj, = build(generate: hang, improve: [GOOD_ADD])
    obj._("add", examples: [{ args: [1, 1], returns: 2 }])

    report = obj._improve(:sa_add)

    assert_match(/raised Timeout::Error/, report.before.first.outcome)
    assert report.improved?
  end

  def test_infinite_recursion_counts_as_a_failure
    obj, = build(generate: "def sa_add(a, b)\n  sa_add(a, b)\nend", improve: [GOOD_ADD])
    obj._("add", examples: [{ args: [1, 1], returns: 2 }])

    report = obj._improve(:sa_add)

    assert_match(/raised SystemStackError/, report.before.first.outcome)
    assert report.improved?
  end

  # --------------------------------------------------------------------------
  # _improve — other scopes
  # --------------------------------------------------------------------------

  def test_improve_singleton_scope_method
    bad  = "def sa_greet(name)\n  \"Bye, \#{name}\"\nend"
    good = "def sa_greet(name)\n  \"Hi, \#{name}\"\nend"
    obj, = build(generate: bad, improve: [good])
    obj._("greet", scope: :singleton, examples: [{ args: ["Ann"], returns: "Hi, Ann" }])

    report = obj._improve(:sa_greet)

    assert report.improved?
    assert_equal "Hi, Ann", obj.sa_greet("Ann")
    refute obj.class.new.respond_to?(:sa_greet)
    assert_equal :singleton, obj.class._source_versions_for(:sa_greet).last[:scope]
  end

  def test_improve_class_scope_method
    bad  = "def self.sa_double(n)\n  n + 2\nend"
    good = "def self.sa_double(n)\n  n * 2\nend"
    obj, = build(generate: bad, improve: [good])
    obj._("double", scope: :class, examples: [{ args: [2], returns: 4 }, { args: [5], returns: 10 }])

    report = obj._improve(:sa_double)

    assert_equal 1, report.passed_before
    assert_equal 2, report.passed_after
    assert_equal 10, obj.class.sa_double(5)
    assert_equal good, report.code
  end

  def test_improve_from_another_instance_of_the_class
    obj, = build(generate: BAD_ADD)
    obj._("add", examples: ADD_EXAMPLES)
    other, = build(generate: nil, improve: [GOOD_ADD], klass: obj.class)

    report = other._improve(:sa_add)

    assert report.improved?
    assert_equal 5, obj.sa_add(2, 3)
  end

  # --------------------------------------------------------------------------
  # Helpers — tested in isolation
  # --------------------------------------------------------------------------

  def helper = @helper ||= SampleClass.new

  def result(passed, example = { args: [1], kwargs: {}, returns: 1 })
    SelfAgency::ExampleResult.new(example: example, passed: passed, outcome: "returned 1")
  end

  def test_normalize_examples_fills_in_defaults_and_freezes
    examples = helper.send(:self_agency_normalize_examples, [{ returns: 1 }])

    assert_equal [{ args: [], kwargs: {}, returns: 1 }], examples
    assert examples.frozen?
    assert examples.first.frozen?
  end

  def test_normalize_examples_accepts_a_nil_return_value
    examples = helper.send(:self_agency_normalize_examples, [{ args: [1], returns: nil }])
    assert examples.first.key?(:returns)
  end

  def test_normalize_examples_rejects_bad_input
    [
      "not an array",
      ["not a hash"],
      [{ args: [1] }],
      [{ args: [1], returns: 1, raises: ArgumentError }],
      [{ args: 1, returns: 1 }],
      [{ kwargs: [1], returns: 1 }],
      [{ args: [1], raises: "ArgumentError" }],
      [{ args: [1], returns: 1, expect: 2 }]
    ].each do |bad|
      assert_raises(ArgumentError, "expected #{bad.inspect} to be rejected") do
        helper.send(:self_agency_normalize_examples, bad)
      end
    end
  end

  def test_judge_return_value
    example = { args: [], kwargs: {}, returns: 3 }

    assert helper.send(:self_agency_judge, example, value: 3).passed?
    refute helper.send(:self_agency_judge, example, value: 4).passed?
    refute helper.send(:self_agency_judge, example, error: TypeError.new("x")).passed?
    assert_equal "returned 4", helper.send(:self_agency_judge, example, value: 4).outcome
  end

  def test_judge_expected_exception
    example = { args: [], kwargs: {}, raises: ArgumentError }

    assert helper.send(:self_agency_judge, example, error: ArgumentError.new("x")).passed?
    refute helper.send(:self_agency_judge, example, error: TypeError.new("x")).passed?
    refute helper.send(:self_agency_judge, example, value: nil).passed?
    assert_equal "raised TypeError: x", helper.send(:self_agency_judge, example, error: TypeError.new("x")).outcome
  end

  def test_judge_truncates_a_long_outcome
    example = { args: [], kwargs: {}, returns: 3 }
    outcome = helper.send(:self_agency_judge, example, value: "x" * 500).outcome

    assert_equal SelfAgency::OUTCOME_MAX_LENGTH + 3, outcome.length
    assert outcome.end_with?("...")
  end

  def test_rejection_is_nil_for_a_strict_improvement
    assert_nil helper.send(:self_agency_rejection, :m, [result(true), result(false)], [result(true), result(true)])
  end

  def test_rejection_when_nothing_is_fixed
    reason = helper.send(:self_agency_rejection, :m, [result(true), result(false)], [result(true), result(false)])
    assert_equal "fixed none of the failing examples", reason
  end

  def test_rejection_when_a_passing_example_breaks_even_if_more_pass_overall
    before = [result(true), result(false), result(false)]
    after  = [result(false), result(true), result(true)]

    assert_match(/broke 1 example\(s\) that passed before: m\(1\)/,
                 helper.send(:self_agency_rejection, :m, before, after))
  end

  def test_signature_error
    mod = helper.send(:self_agency_trial_module, "def sa_m(a, b = 1)\n  a\nend", :instance)

    assert_nil helper.send(:self_agency_signature_error, mod, :sa_m, [%i[req a], %i[opt b]])
    assert_match(/parameter list changed/, helper.send(:self_agency_signature_error, mod, :sa_m, [%i[req a]]))
    assert_match(/exactly one method named sa_x/, helper.send(:self_agency_signature_error, mod, :sa_x, []))
  end

  def test_signature_error_counts_private_methods
    mod = helper.send(:self_agency_trial_module, "def sa_m\n  1\nend\n\nprivate def sa_h\n  2\nend", :instance)
    assert_match(/exactly one method/, helper.send(:self_agency_signature_error, mod, :sa_m, []))
  end

  def test_trial_module_installs_nothing_on_the_class
    helper.send(:self_agency_trial_module, "def sa_trial_only\n  1\nend", :instance)
    refute SampleClass.method_defined?(:sa_trial_only)
  end

  def test_trial_module_turns_class_scope_code_into_instance_methods
    mod = helper.send(:self_agency_trial_module, "def self.sa_cls\n  1\nend", :class)

    assert_equal [:sa_cls], mod.instance_methods(false)
    assert_empty mod.singleton_methods(false)
  end

  def test_trial_receiver_is_a_clone_of_the_instance_or_the_class
    instance_trial = helper.send(:self_agency_trial_receiver, :instance)
    class_trial    = helper.send(:self_agency_trial_receiver, :class)

    assert_instance_of SampleClass, instance_trial
    refute_same helper, instance_trial
    assert_kind_of Class, class_trial
    refute_same SampleClass, class_trial
  end

  def test_run_example_is_sandboxed
    mod = helper.send(:self_agency_trial_module, "def sa_shell\n  system('true')\nend", :instance)
    receiver = helper.send(:self_agency_trial_receiver, :instance)
    receiver.singleton_class.prepend(mod)

    outcome = helper.send(:self_agency_run_example, receiver, :sa_shell, { args: [], kwargs: {}, returns: true })

    refute outcome.passed?
    assert_match(/raised SecurityError: system\(\) blocked/, outcome.outcome)
  end

  def test_example_call_rendering
    assert_equal "m()", helper.send(:self_agency_example_call, :m, { args: [], kwargs: {} })
    assert_equal 'm(1, "a", by: :x)',
                 helper.send(:self_agency_example_call, :m, { args: [1, "a"], kwargs: { by: :x } })
  end

  def test_example_report_rendering
    failed = SelfAgency::ExampleResult.new(
      example: { args: ["a"], kwargs: {}, raises: TypeError }, passed: false, outcome: "returned nil"
    )
    report = helper.send(:self_agency_example_report, :m, [result(true), failed])

    assert_equal "- m(1) should return 1: PASSED\n- m(\"a\") should raise TypeError: FAILED (returned nil)", report
  end

  def test_improvement_report_helpers
    report = SelfAgency::Improvement.new(
      method_name: :m, improved: true, before: [result(false), result(true)],
      after: [result(true), result(true)], attempts: [], code: "def m; end"
    )

    assert report.improved?
    assert report.all_passed?
    assert_equal 2, report.total
    assert_equal 1, report.passed_before
    assert_equal 2, report.passed_after
  end

  # --------------------------------------------------------------------------
  # Configuration and templates
  # --------------------------------------------------------------------------

  def test_configuration_defaults
    SelfAgency.reset!

    assert_equal 3, SelfAgency.configuration.improvement_rounds
    assert_equal 5, SelfAgency.configuration.example_timeout
  end

  def test_improve_templates_exist_and_reference_their_variables
    dir    = File.join(SelfAgency.configuration.template_directory, "improve")
    system = File.read(File.join(dir, "system.txt.erb"))
    user   = File.read(File.join(dir, "user.txt.erb"))

    %w[class_name ivars methods].each { |var| assert_match(/<%=.*#{var}.*%>/, system) }
    %w[description current_code example_report previous_code previous_error].each do |var|
      assert_match(/<%.*#{var}.*%>/, user)
    end
  end
end
