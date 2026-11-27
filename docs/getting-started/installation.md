# Installation

## Requirements

- Ruby >= 3.2.0
- An LLM provider ([LM Studio](https://lmstudio.ai) recommended for local development)

## Add to Your Project

Add SelfAgency to your Gemfile:

```ruby
gem "self_agency"
```

Then install:

```bash
bundle install
```

Or install directly:

```bash
gem install self_agency
```

## Dependencies

SelfAgency depends on:

| Gem | Purpose |
|-----|---------|
| `ruby_llm` (>= 2.2) | LLM provider communication |
| `ruby_llm-template` | ERB prompt template management |
| `method_source` | Source code retrieval for file-defined methods |

These are installed automatically when you install the gem.

## LLM Provider Setup

SelfAgency uses [ruby_llm](https://github.com/crmne/ruby_llm) under the hood, which supports multiple providers. The default configuration targets a local LM Studio server.

### LM Studio (Default)

The `:lms` provider is supplied by the [ruby_llm-providers-lms](https://github.com/madbomber/ruby_llm-providers-lms) gem. It is not installed with SelfAgency, so add it alongside:

```ruby
gem "self_agency"
gem "ruby_llm-providers-lms"
```

`SelfAgency.configure` loads it when the provider is `:lms`, and raises `SelfAgency::Error` if it is missing.

Install [LM Studio](https://lmstudio.ai), then download a model and start the server:

```bash
# Download a model
lms get qwen/qwen3.8-27b

# Start the server (http://localhost:1234/v1)
lms server start
```

LM Studio loads the model on the first request.

### Other Providers

Any provider supported by ruby_llm works. Set the `provider`, `model`, and `api_base` in your configuration:

```ruby
SelfAgency.configure do |config|
  config.provider = :openai
  config.model    = "gpt-4o"
  config.api_base = "https://api.openai.com/v1"
end
```

See [Configuration](../guide/configuration.md) for all options.
