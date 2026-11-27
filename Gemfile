# frozen_string_literal: true

source "https://rubygems.org"

# Specify your gem's dependencies in self_agency.gemspec
gemspec

group :development, :test do
  gem "aigcm"

  gem "irb"
  gem "rake", "~> 13.0"

  gem "minitest", "~> 5.16"
  gem "debug_me"
  gem "simplecov", require: false

  # The default provider. Loaded on demand by SelfAgency.configure.
  gem "ruby_llm-providers-lms", require: false
end
