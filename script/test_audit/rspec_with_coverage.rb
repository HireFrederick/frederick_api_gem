# frozen_string_literal: true

# Runs RSpec with SimpleCov measuring, for repos whose spec_helper does not start SimpleCov.
#
# Usage: bundle exec ruby script/test_audit/rspec_with_coverage.rb <rspec args>
#
# SimpleCov must start before the application is loaded by spec_helper, so we start it
# here and then hand ARGV to RSpec's own executable. No test file is changed.
require 'simplecov' # also loads .simplecov from the repo root
SimpleCov.start

# `bundle exec` evaluates the gemspec before this file runs, and the gemspec requires
# lib/<gem>/version.rb, so that file was loaded before measurement started and later
# requires are cached: a version bump would look uncovered. Load every lib/ file that is
# already loaded again, now under coverage (quietly: it only redefines its constants).
lib = File.expand_path('../../lib', __dir__)
$LOADED_FEATURES.select { |file| file.start_with?("#{lib}/") }.each do |file|
  verbose = $VERBOSE
  $VERBOSE = nil
  load file
ensure
  $VERBOSE = verbose
end

load Gem.bin_path('rspec-core', 'rspec')
