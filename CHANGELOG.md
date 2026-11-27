## [Unreleased]

### Changed

- **Breaking:** the default provider is now LM Studio (`provider: :lms`, `model: "qwen/qwen3.8-27b"`, `api_base: "http://localhost:1234/v1"`) instead of Ollama. The `:lms` provider comes from the `ruby_llm-providers-lms` gem, which `SelfAgency.configure` loads on demand; add it to your Gemfile, or set `provider`, `model` and `api_base` explicitly to keep using another provider
- Requires `ruby_llm` >= 2.2
- Default `request_timeout` raised from 30 to 120 seconds; a local reasoning model can take most of 30 seconds on one request

### Added

- `_improve(method_name, examples: nil, rounds: nil)` revises a generated method against examples of its expected behavior. A candidate is scored on a clone of the receiver and is installed only if it keeps the method's name and parameters, breaks no example that passed before, and fixes at least one that failed. Returns a `SelfAgency::Improvement` report
- `_(description, examples: [...])` records examples for the generated method; `_examples_for(method_name)` returns them
- Configuration options `improvement_rounds` (default `3`) and `example_timeout` (default `5` seconds)
- `improve` prompt template (`improve/system.txt.erb`, `improve/user.txt.erb`)
- Version history entries now include `:scope`
- Examples `13_self_improvement.rb` and `14_airdrop/` (a humanitarian airdrop planner whose calculation skills are LLM-generated and certified against reference physics; it saves every generation of each skill's source to a file)
- Each entry in `Improvement#attempts` now includes `:results`, the candidate's example results (`nil` when it was rejected before it could be run)

### Fixed

- `:class` scope installed only the first `def self.` method on the class; any others were defined on the sandbox module itself
- Generated methods now report a readable `source_location` and backtrace path, e.g. `(self_agency Foo#add)`, instead of `(eval at .../self_agency.rb:283)`
- Subclasses of a class that includes `SelfAgency` raised `NoMethodError` from `_()` because they had no mutex
- `_source_for` and `_source_versions_for` on a subclass now find methods generated on a parent class

## [0.0.1] - 2026-01-31

- Initial release
