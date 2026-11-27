# Load the repo's bundle so every example runs against the gem versions in
# Gemfile.lock, whether it is started with `bundle exec ruby`, `ruby`, or
# `./main.rb`, and from any directory. Without this, RubyGems picks versions
# from everything installed and can activate two versions of one gem.
ENV["BUNDLE_GEMFILE"] ||= File.expand_path("../../Gemfile", __dir__)
require "bundler/setup"

require_relative "../../lib/self_agency"

# The examples talk to a local LM Studio server (`lms server start`) through
# the ruby_llm-providers-lms gem. LM Studio loads the model on first use.
# Override the model or server with SELF_AGENCY_MODEL / LMS_API_BASE.
SelfAgency.configure do |config|
  config.provider        = :lms
  config.model           = ENV.fetch("SELF_AGENCY_MODEL", "qwen/qwen3.8-27b")
  config.api_base        = ENV.fetch("LMS_API_BASE", "http://localhost:1234/v1")
  config.request_timeout = 300
end
