# frozen_string_literal: true

require "fileutils"

module Airdrop
  # One version of a skill's source.
  #   number   0 for the method the LLM wrote first, then one per improvement round
  #   status   :original, :accepted or :rejected
  #   code     the Ruby source
  #   results  Array<SelfAgency::ExampleResult>, or nil when the code could not be run
  #   reason   why a rejected version was rejected, otherwise nil
  #   live     true for the version the planner ends up using
  Generation = Data.define(:number, :status, :code, :results, :reason, :live) do
    def passed = results ? results.count(&:passed) : nil
  end

  # Writes every generation of every skill to its own Ruby file, so the
  # source can be read and diffed from one generation to the next:
  #
  #   <dir>/wind_drift/gen0_original.rb
  #   <dir>/wind_drift/gen1_rejected.rb
  #   <dir>/wind_drift/gen2_accepted.rb
  class SkillArchive
    attr_reader :dir

    def initialize(dir)
      @dir = dir
    end

    # Write the generations in +report+ (a SelfAgency::Improvement) for
    # +skill+, where +original+ is the source the LLM wrote first.
    # Returns the paths written, in generation order.
    def record(skill, original, report, at: Time.now)
      folder = File.join(dir, skill.to_s)
      FileUtils.mkdir_p(folder)

      self.class.generations(original, report).map do |generation|
        path = File.join(folder, self.class.filename(generation))
        File.write(path, self.class.render(skill, generation, at))
        path
      end
    end

    # Turn an Improvement into its generations. The live one is the last
    # accepted round, or the original when no round was accepted.
    def self.generations(original, report)
      live = report.attempts.select { |attempt| attempt[:accepted] }.last&.fetch(:round) || 0

      first = Generation.new(number: 0, status: :original, code: original,
                             results: report.before, reason: nil, live: live.zero?)
      rest = report.attempts.map do |attempt|
        Generation.new(
          number:  attempt[:round],
          status:  attempt[:accepted] ? :accepted : :rejected,
          code:    attempt[:code],
          results: attempt[:results],
          reason:  attempt[:reason],
          live:    attempt[:round] == live
        )
      end

      [first, *rest]
    end

    def self.filename(generation) = "gen#{generation.number}_#{generation.status}.rb"

    # The file's text: a comment header describing the generation, then its source.
    def self.render(skill, generation, at)
      "#{header(skill, generation, at).map { |line| "# #{line}".rstrip }.join("\n")}\n\n#{generation.code.strip}\n"
    end

    def self.header(skill, generation, at)
      status = generation.live ? "#{generation.status} (the version the planner uses)" : generation.status.to_s
      score  = generation.results ? "#{generation.passed}/#{generation.results.size} pass" : "not run"

      [
        "#{skill}, generation #{generation.number}",
        "Status:   #{status}",
        "Examples: #{score}",
        "Written:  #{at.strftime('%F %T')}",
        *reason_lines(generation.reason),
        *result_lines(skill, generation.results)
      ]
    end

    def self.reason_lines(reason)
      return [] unless reason

      ["", "Rejected because:", *reason.lines.map { |line| "  #{line.chomp}" }]
    end

    # One line per example: PASS or FAIL, the call, and what it did.
    def self.result_lines(skill, results)
      return [] unless results

      lines = results.map do |result|
        call = "#{skill}(#{result.example[:args].map(&:inspect).join(', ')})"
        "  #{result.passed ? 'PASS' : 'FAIL'}  #{call} #{result.outcome}"
      end
      ["", "Examples:", *lines]
    end
  end
end
