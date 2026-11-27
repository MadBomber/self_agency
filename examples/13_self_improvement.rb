#!/usr/bin/env ruby
# frozen_string_literal: true

# 13_self_improvement.rb — A generated method revises itself against examples
#
# Demonstrates:
#   - Recording examples of expected behavior with _(..., examples: [...])
#   - _improve scoring the live version and asking the LLM for a successor
#   - A candidate is installed only if it fixes a failing example without
#     breaking a passing one
#   - The Improvement report and the version history
#
# Requires a running LM Studio server (lms server start) with the configured model.

require_relative "lib/setup"

class Stats
  include SelfAgency
end

stats = Stats.new

# The description says nothing about nil entries or an empty Array. The
# examples do: nils are skipped and an empty Array gives nil. The first
# version is written from the description alone, so it fails those
# examples, and _improve has to find the missing behavior from them.
names = stats._(
  "an instance method named 'median' that returns the median of an Array of numbers",
  examples: [
    { args: [[3, 1, 2]],         returns: 2 },
    { args: [[4, 1, 3, 2]],      returns: 2.5 },
    { args: [[7]],               returns: 7 },
    { args: [[]],                returns: nil },
    { args: [[1, nil, 3]],       returns: 2.0 },
    { args: [[nil, 5, nil, 1]],  returns: 3.0 },
    { args: [[nil, nil]],        returns: nil }
  ]
)
name = names.first

report  = stats._improve(name)
outcome = report.improved? ? "installed a better version" : "kept the original version"

puts <<~REPORT
  === First version ===
  #{stats.class._source_versions_for(name).first[:code]}

  === Improvement ===
  #{outcome}
  examples passing before: #{report.passed_before}/#{report.total}
  examples passing after:  #{report.passed_after}/#{report.total}

  === Rounds ===
  #{report.attempts.map { |a| "round #{a[:round]}: #{a[:accepted] ? 'accepted' : "rejected (#{a[:reason].lines.first.chomp})"}" }.join("\n")}

  === Live version ===
  #{report.code}

  === Results for the live version ===
  #{report.after.map { |r| "#{r.passed? ? 'ok  ' : 'FAIL'} #{r.example[:args].inspect} -> #{r.outcome}" }.join("\n")}

  versions recorded: #{stats.class._source_versions_for(name).size}
REPORT
