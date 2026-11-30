# frozen_string_literal: true

# Coverage configuration for the Marketing Suite test audit.
#
# SimpleCov loads this file automatically when `require "simplecov"` runs.
# It only configures; the caller starts measurement.
SimpleCov.configure do
  command_name ENV.fetch('SIMPLECOV_COMMAND_NAME', 'rspec')
  track_files '{app,lib}/**/*.{rb,rake}'
  add_filter %w[/spec/ /features/ /config/ /db/ /vendor/ /bin/ /script/ /tmp/ /log/ /public/ /node_modules/]
  enable_coverage :branch
  merge_timeout 86_400
end
