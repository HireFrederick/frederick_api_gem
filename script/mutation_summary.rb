# frozen_string_literal: true

# Writes an Evilution JSON report as Markdown for $GITHUB_STEP_SUMMARY, or with
# --check exits 1 when any mutant survived (suppressed mutants do not count) or a
# changed file has no spec, so nothing tested it.
# usage: ruby script/mutation_summary.rb tmp/evilution.json [max_survivors | --check]
# With BASE_SUPPRESSIONS set to the target branch's .evilution-suppressions.yml,
# the summary also lists the suppressions this PR adds, for the reviewer to check.
require 'json'
require 'yaml'

def load_suppressions(path)
  File.exist?(path) ? (YAML.safe_load_file(path) || []) : []
end

def new_suppressions
  base_path = ENV['BASE_SUPPRESSIONS']
  return [] unless base_path && File.exist?('.evilution-suppressions.yml')

  current = load_suppressions('.evilution-suppressions.yml')
  known = load_suppressions(base_path).map { |entry| entry['fingerprint'].to_s }
  current.reject { |entry| known.include?(entry['fingerprint'].to_s) }
end

def print_new_suppressions
  added = new_suppressions
  return if added.empty?

  puts "**This PR adds #{added.size} suppression(s).** Each says no honest test can catch a mutant. " \
       'A reviewer who did not write it should check every reason (the checklist is in AGENTS.md).'
  puts
  puts '| File | Operator | Fingerprint | Reason |'
  puts '| --- | --- | --- | --- |'
  added.each do |entry|
    reason = entry['reason'].to_s.gsub('|', '\\|').tr("\n", ' ')
    puts "| `#{entry['file']}` | #{entry['operator']} | `#{entry['fingerprint']}` | #{reason} |"
  end
  puts
end

path, option = ARGV
check = option == '--check'
max = check ? 0 : Integer(option || 50)

unless File.exist?(path)
  puts "### Mutation testing\n\nNo report was written; see the job log."
  exit(check ? 1 : 0)
end

report = JSON.parse(File.read(path))
summary = report.fetch('summary')
survived = report.fetch('survived', [])
untested = Array(summary['unresolved_target_files'])

if check
  warn "#{survived.size} mutant(s) survived: see the job summary" unless survived.empty?
  warn "#{untested.size} changed file(s) have no spec: see the job summary" unless untested.empty?
  exit(survived.empty? && untested.empty? ? 0 : 1)
end

puts '### Mutation testing'
puts
print_new_suppressions
unless untested.empty?
  puts "No spec covers #{untested.size} changed file(s), so nothing tested them. Add a spec for each:"
  puts
  untested.each { |file| puts "- `#{file}`" }
  puts
end
if summary['total'].to_i.zero?
  exit 0 unless untested.empty?

  puts 'No Ruby code under `lib/` changed, so there was nothing to mutate.'
  exit 0
end

puts '| Mutants | Caught | Survived | Suppressed | No verdict | Score | Time |'
puts '| --- | --- | --- | --- | --- | --- | --- |'
suppressed = summary['suppressed'].to_i
no_verdict = %w[neutral errors timed_out unresolved].sum { |k| summary[k].to_i } - suppressed
puts "| #{summary['total']} | #{summary['killed']} | #{summary['survived']} | #{suppressed} | #{no_verdict} | " \
     "#{(summary['score'].to_f * 100).round(1)}% | #{(summary['duration'].to_f / 60).round(1)} min |"
puts

Array(summary['stale_suppressions']).each do |entry|
  puts "Stale suppression `#{entry['fingerprint']}` (#{entry['file']}) matches no mutant any more: remove it."
end

if survived.empty?
  if no_verdict.positive?
    puts "No mutant survived, but #{no_verdict} got no verdict (neutral, error, timeout or unresolved): " \
         'see the report artifact.'
  elsif suppressed.positive?
    puts "No unsuppressed mutant survived: #{summary['killed'].to_i} caught by a test, " \
         "#{suppressed} suppressed (not tested)."
  else
    puts 'Every mutant was caught by a test.'
  end
  exit 0
end

puts 'A survivor is a change to the code that no test noticed: a missing or too loose assertion. ' \
     'Write the test. If no honest test can catch it, add its entry below to `.evilution-suppressions.yml` ' \
     'with a reason.'
puts
puts '| Where | Operator | Change | Fingerprint |'
puts '| --- | --- | --- | --- |'
survived.first(max).each do |m|
  change = m['diff'].to_s.lines.map(&:strip).join(' ').gsub('|', '\\|')
  change = "#{change[0, 117]}..." if change.length > 120
  puts "| `#{m['file']}:#{m['line']}` | #{m['operator']} | `#{change}` | `#{m['fingerprint']}` |"
end
puts
puts "#{survived.size - max} more in the report artifact." if survived.size > max
puts
puts '<details><summary>Suppression entries for these survivors</summary>'
puts
puts '```yaml'
survived.first(max).each do |m|
  puts "- fingerprint: \"#{m['fingerprint']}\""
  puts "  file: #{m['file']}"
  puts "  subject: #{m['subject']}" if m['subject']
  puts "  operator: #{m['operator']}"
  puts '  reason: "<why no test can catch this>"'
end
puts '```'
puts
puts '</details>'
