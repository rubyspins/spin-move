# frozen_string_literal: true

require_relative "lib/spin_move/version"

Gem::Specification.new do |spec|
  spec.name = "spin-move"
  spec.version = SpinMove::VERSION
  spec.authors = ["Ruby Spins"]
  spec.summary = "Business operations for Ruby, with success and failure results."
  spec.description = "Lightweight business operations with explicit success and failure results, " \
                     "plus optional Spinoff transaction rollback integration. Works on CRuby and Spinel."
  spec.license = "MIT"
  spec.homepage = "https://github.com/rubyspins/spin-move"
  spec.metadata = {
    "changelog_uri" => "https://github.com/rubyspins/spin-move/blob/main/CHANGELOG.md",
    "source_code_uri" => "https://github.com/rubyspins/spin-move",
"rubygems_mfa_required" => "true"
  }
  spec.required_ruby_version = ">= 3.2"

  # Explicit file list works before the first git commit and ships both require spellings.
  spec.files = [
    "CHANGELOG.md",
    "LICENSE",
    "README.md",
    "spin.toml",
    "spin-move.rb",
    "spin_move.rb",
    "spin_move/spinoff.rb",
    *Dir.glob("lib/**/*.rb", base: __dir__).sort,
    *Dir.glob("sig/**/*.rbs", base: __dir__).sort
  ].uniq
  spec.require_paths = ["lib"]
  # rbs -I sig validate checks the signatures in sig/ (bin/verify runs it).
  spec.add_development_dependency "rbs", ">= 3.4", "< 5"
end
