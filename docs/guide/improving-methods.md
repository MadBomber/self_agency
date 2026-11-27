# Improving Methods

A generated method can be revised against evidence. You supply examples of the behavior you expect; `_improve` scores the current version against them, asks the LLM for a successor when some fail, and installs the successor only if it is measurably better.

## Recording Examples

Pass `examples:` when you generate the method:

```ruby
calc = Calculator.new

calc._(
  "an instance method named 'mean' that returns the arithmetic mean of an Array of numbers",
  examples: [
    { args: [[1, 2, 3]],  returns: 2.0 },
    { args: [[10]],       returns: 10.0 },
    { args: [[]],         raises: ArgumentError }
  ]
)
```

Each example is a Hash:

| Key | Type | Description |
|-----|------|-------------|
| `:args` | `Array` | Positional arguments (default `[]`) |
| `:kwargs` | `Hash` | Keyword arguments (default `{}`) |
| `:returns` | any | The value the call must return, compared with `==` |
| `:raises` | exception class | The call must raise this class or a subclass |

Every example needs exactly one of `:returns` or `:raises`. A malformed example raises `ArgumentError` before any LLM call is made.

When `_()` generates several methods, the examples are recorded for the first one. Use `_improve(name, examples: [...])` to record examples for any other generated method.

```ruby
calc._examples_for(:mean)  #=> the recorded examples
```

## Running an Improvement

```ruby
report = calc._improve(:mean)

report.improved?      #=> true when a better version was installed
report.passed_before  #=> 1
report.passed_after   #=> 3
report.total          #=> 3
report.all_passed?    #=> true
report.code           #=> source of the version that is now live
```

`_improve` accepts two options:

| Option | Default | Description |
|--------|---------|-------------|
| `examples:` | recorded examples | Replaces the recorded examples for this method |
| `rounds:` | `config.improvement_rounds` | Maximum number of LLM rounds |

If every example already passes, `_improve` returns without calling the LLM.

## What Makes a Candidate Acceptable

A candidate replaces the current version only when all of these hold:

1. It passes the same validation and security checks as any generated method.
2. It defines exactly one method, with the same name and the same parameter list.
3. It breaks no example that passed before.
4. It fixes at least one example that failed before.

A candidate that fixes two examples and breaks one is rejected. Each accepted candidate becomes the baseline for the next round, so the number of passing examples can only go up.

A rejected candidate, the reason it was rejected, and its own example results are sent back to the LLM on the next round.

## How Candidates Are Scored

Candidates are never installed in order to test them. Each one is evaluated into a throwaway sandboxed module, and each example runs on a `clone` of the receiver (of the class, for `:class` scope) with that module prepended. This means:

- Other threads keep calling the current version until a winner is chosen.
- A recursive method calls its own candidate version during scoring.
- Assigning an instance variable during an example does not affect the real object.

The clone is shallow. An example that mutates an object the receiver refers to (appending to an Array held in an instance variable, for instance) changes the real object's data. Override the private method `self_agency_trial_receiver(scope)` to supply a better stand-in for classes where that matters.

An example that runs longer than `config.example_timeout` seconds (default `5`), raises, or recurses without end counts as a failure.

## Inspecting the Attempts

```ruby
report.attempts.each do |attempt|
  puts "round #{attempt[:round]}: #{attempt[:accepted] ? 'accepted' : attempt[:reason]}"
end

report.before.each { |result| puts "#{result.passed? ? 'ok  ' : 'FAIL'} #{result.outcome}" }
```

Each attempt is a Hash with `:round`, `:code` (the candidate's source), `:accepted`, `:reason` (why it was rejected, or `nil`) and `:results` (the candidate's `ExampleResult`s, or `nil` when it was rejected before it could be run). That is enough to write every generation to a file; the [airdrop example](../examples/airdrop.md) does so.

The installed version is appended to the [version history](source-inspection.md) and reported through [`on_method_generated`](lifecycle-hooks.md), exactly as a regenerated method is. Intermediate candidates that were accepted and then superseded in the same call are not recorded as versions.

## Limits

- Only methods created by `_()` can be improved.
- The examples are the whole measure of "better". A method can pass every example and still be wrong for other inputs; the prompt tells the LLM not to special-case the example inputs, but nothing enforces that.
- Custom template directories need an `improve/` template pair. See [Prompt Templates](prompt-templates.md).
