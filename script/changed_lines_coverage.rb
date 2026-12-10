# frozen_string_literal: true

# Changed-lines coverage: fails when a line a pull request adds or changes in
# Ruby code is never executed by the test suite.
#
# Usage:
#   ruby script/changed_lines_coverage.rb [--base REF] [--head REF] RESULTSET...
#
#   RESULTSET  one or more SimpleCov .resultset.json files (one per shard is fine;
#              they are merged the way SimpleCov merges them)
#   --base     what the change is compared with (default HEAD^1: on a pull_request
#              run HEAD is the merge commit and its first parent is the target branch)
#   --head     the code that was measured (default HEAD)
#   Both refs must be a commit SHA, HEAD or HEAD^1; anything else is refused.
#
# Counts .rb and .rake files under lib/ (a gem has no app/). A line counts as
# covered when the suite ran it at least once; lines Ruby cannot execute
# (comments, `end`, blank lines) are ignored.
#
# The one escape hatch is reviewed in the diff: lines between two `# :nocov:`
# markers are not checked, but only when the block gives a reason, on the
# opening marker (`# :nocov: only runs against the real Mindbody API`) or in a
# comment on the line just above it. Changed lines in a block without a reason
# fail. Every changed line a block excludes is listed in the report with its
# reason, for the reviewer. A marker counts only as a real Ruby comment on a
# line of its own (marker-like text in a string or heredoc is code), and an
# opening marker with no closing marker excludes nothing.
#
# Writes a Markdown report to stdout and GitHub error annotations to stderr.
# Exit 0: every changed line is covered. 1: uncovered lines or a block without
# a reason. 2: bad input.

require 'json'
require 'open3'
require 'optparse'
require 'ripper'

# The check itself; see the comment above. Functions only, so the spec can call each step.
module ChangedLinesCoverage
  INCLUDE = %r{\Alib/.+\.(rb|rake)\z}m
  NOCOV = /\A\s*#\s*:nocov:(.*)\z/
  MAX_ANNOTATIONS = 50
  # The only refs handed to git: a commit SHA or the fixed defaults. Nothing
  # that starts with `-` matches, so a ref can never be read as a git option.
  REF = /\A(?:\h{7,64}|HEAD(?:\^1)?)\z/

  module_function

  # [[old path, new path]] for every file changed and not deleted, from
  # `git diff --name-status -z`. With -z git writes each path as it is (never
  # C-quoted) and ends it with a NUL, so any file name comes through whole. A
  # rename or copy has a status like R087 and two paths; anything else has one.
  def changed_files(name_status)
    fields = name_status.split("\0")
    files = []
    until fields.empty?
      status = fields.shift
      paths = fields.shift(status.match?(/\A[RC]/) ? 2 : 1)
      files << [paths.first, paths.last]
    end
    files
  end

  # The new-side line numbers a `git diff -U0` adds or changes, read only from
  # the `@@ -a,b +c,d @@` hunk headers. No other line is read: a file header,
  # or an added line whose text starts with `++ ` (shown as `+++ `), can never
  # be taken for a file name, because file names come from changed_files.
  def hunk_lines(diff)
    diff.each_line.flat_map do |line|
      m = line.match(/\A@@ -\d+(?:,\d+)? \+(\d+)(?:,(\d+))? @@/)
      next [] unless m

      start = m[1].to_i
      (start...(start + (m[2] || '1').to_i)).to_a
    end
  end

  # { "path" => [line numbers added or changed] } between two commits, for
  # changed files under lib/. One `git diff` per file, given the old and new
  # path, so a renamed file shows only the lines that changed.
  # --literal-pathspecs: a file name with *, ? or : is a path, not a pattern.
  def changed_lines(base, head)
    status = git('--literal-pathspecs', 'diff', '--name-status', '-z', '-M', '--diff-filter=d', ref!(base), ref!(head),
                 '--', 'lib').force_encoding(Encoding::UTF_8)
    changed = changed_files(status).to_h do |old, new|
      diff = git('--literal-pathspecs', 'diff', '-U0', '--no-color', '--no-ext-diff', '-M', base, head,
                 '--', *[old, new].uniq)
      [new, hunk_lines(diff)]
    end
    changed.reject { |_, lines| lines.empty? }
  end

  # SimpleCov's own rule (SimpleCov::Combine::LinesCombiner): counts add up, and a
  # line one run calls not executable stays not executable unless another ran it.
  def merge_lines(first, second)
    return second.dup if first.nil?
    return first.dup if second.nil?

    Array.new([first.size, second.size].max) do |i|
      a = first[i]
      b = second[i]
      sum = a.to_i + b.to_i
      sum.zero? && (a.nil? || b.nil?) ? nil : sum
    end
  end

  # { "absolute/path.rb" => [hits or nil per line] } from .resultset.json files.
  def load_coverage(paths)
    paths.each_with_object({}) do |path, merged|
      JSON.parse(File.read(path)).each_value do |run|
        run.fetch('coverage').each do |file, data|
          lines = data.is_a?(Hash) ? data['lines'] : data
          merged[file] = merge_lines(merged[file], lines)
        end
      end
    end
  end

  # A run where no line of lib/ ran at all did not run the suite (no
  # examples, or SimpleCov started too late); every line would look uncovered.
  def assert_measured!(coverage)
    ran = coverage.any? { |file, lines| file.match?(%r{/lib/}) && lines&.any? { |hits| hits.to_i.positive? } }
    raise ArgumentError, 'coverage has no executed line in lib/: did the test suite run?' unless ran
  end

  # Coverage keys are absolute paths on the runner that measured; match by suffix.
  def lines_for(coverage, relative)
    key = coverage.keys.find { |k| k == relative || k.end_with?("/#{relative}") }
    key && coverage[key]
  end

  # { line inside a `# :nocov:` block (markers included) => line of its opening
  # marker } and { opening marker line => [reason, line the reason is on] }.
  # Only real comment lines count as markers; an opening marker left without a
  # closing one excludes nothing, so a missing closer cannot exempt the rest of the file.
  def nocov(source_lines)
    drop_unclosed(*nocov_blocks(comments_only(source_lines)))
  end

  # An opening marker never closed excludes nothing.
  def drop_unclosed(block_of, openers, opener)
    if opener
      block_of.delete_if { |_, o| o == opener }
      openers.delete(opener)
    end
    [block_of, openers]
  end

  # The source with every line that only looks like a comment (text in a string
  # or heredoc that starts with `#`) blanked, so the marker and reason rules see
  # real Ruby comments only.
  def comments_only(source_lines)
    tokens = Ripper.lex(source_lines.join("\n"))
    comments = tokens.filter_map { |(line, _col), type| line if type == :on_comment }.to_set
    source_lines.each_with_index.map do |text, i|
      text.match?(/\A\s*#/) && !comments.include?(i + 1) ? '' : text
    end
  end

  # nocov's blocks, plus the opening marker of a block left open at the end of the file.
  def nocov_blocks(source_lines)
    block_of = {}
    openers = {}
    opener = nil
    source_lines.each_with_index do |text, i|
      number = i + 1
      if (m = text.match(NOCOV))
        openers[number] = reason(m[1], source_lines, number) unless opener
        block_of[number] = opener || number
        opener = opener ? nil : number
      elsif opener
        block_of[number] = opener
      end
    end
    [block_of, openers, opener]
  end

  # The text after the marker, else a comment on the line above (not another marker).
  def reason(after_marker, source_lines, number)
    return [after_marker.strip, number] unless after_marker.strip.empty?

    above = number > 1 ? source_lines[number - 2] : ''
    text = above.match?(NOCOV) ? '' : above[/\A\s*#(.*)\z/, 1].to_s.strip
    text.empty? ? ['', nil] : [text, number - 1]
  end

  def check(changed:, coverage:, read_source:)
    in_scope = changed.select { |file, _| file.match?(INCLUDE) }
    assert_covers!(coverage, in_scope.keys)

    result = { uncovered: {}, no_reason: {}, ignored: {}, checked: 0 }
    in_scope.each do |file, numbers|
      source = read_source.call(file).lines(chomp: true)
      check_file(result, file, numbers, matching_lines!(coverage, file, source), source)
    end
    %i[ignored no_reason].each { |k| result[k].transform_values! { |entries| entries.uniq.sort } }
    result
  end

  # .simplecov's track_files puts every lib/ file in the resultset, so a changed
  # file missing from it means the coverage is incomplete: refuse it rather than
  # pass the file unchecked.
  def assert_covers!(coverage, files)
    missing = files.select { |file| lines_for(coverage, file).nil? }
    raise ArgumentError, "coverage has no data for changed file(s): #{missing.join(', ')}" if missing.any?
  end

  # The file's coverage, which has one entry per source line. Coverage that is
  # truncated, or measured on another version of the file, would misplace lines
  # (a missing entry reads as not executable), so it is refused.
  def matching_lines!(coverage, file, source)
    lines = lines_for(coverage, file)
    return lines if lines.size == source.size

    raise ArgumentError, "coverage of #{file} has #{lines.size} lines, the file has #{source.size}: " \
                         'is it from another commit?'
  end

  def check_file(result, file, numbers, lines, source)
    block_of, openers = nocov(source)
    numbers.each do |n|
      opener = block_of[n]
      kind = classify(hits: lines[n - 1], opener: opener, reason: opener && openers[opener].first)
      result[:checked] += 1 if %i[covered uncovered].include?(kind)
      next unless result[kind].is_a?(Hash)

      (result[kind][file] ||= []).concat(with_code(shown_lines(kind, n, opener, openers), source))
    end
  end

  # [[line number, its code], ...]
  def with_code(numbers, source)
    numbers.map { |n| [n, source[n - 1]] }
  end

  # A changed line in a `# :nocov:` block is shown with the block's opening
  # marker and the line its reason is on. It is shown whatever its hit count:
  # SimpleCov records lines in a block as nil when it never loaded the file.
  def shown_lines(kind, number, opener, openers)
    return [number] if kind == :uncovered

    [openers[opener].last, opener, number].compact
  end

  # :no_reason, :ignored, :uncovered, :covered or :not_executable
  def classify(hits:, opener:, reason:)
    return :no_reason if opener && reason.empty?
    # Any changed line in a reasoned block, markers included, so a change that
    # only adds the markers still shows the exemption to the reviewer.
    return :ignored if opener
    return :not_executable if hits.nil?

    hits.zero? ? :uncovered : :covered
  end

  def failed?(result)
    result[:uncovered].any? || result[:no_reason].any?
  end

  def ranges(numbers)
    numbers.slice_when { |a, b| b != a + 1 }.map { |r| r.size == 1 ? r.first.to_s : "#{r.first}-#{r.last}" }
  end

  def code_block(file, entries)
    body = entries.map { |n, text| format('%<n>5d  %<text>s', n: n, text: text) }.join("\n")
    "**`#{file}`** line #{ranges(entries.map(&:first)).join(', ')}\n\n```ruby\n#{body}\n```\n"
  end

  def report(result)
    out = ["## Changed-lines coverage\n", headline(result)]
    result[:uncovered].each { |file, entries| out << code_block(file, entries) }
    section(out, '### Changed lines in a `# :nocov:` block without a reason', result[:no_reason])
    section(out, '### Changed lines excluded by `# :nocov:`: reviewer, check the reason', result[:ignored])
    out.join("\n")
  end

  def headline(result)
    unless failed?(result)
      return "No changed executable line in lib/ to check.\n" if result[:checked].zero?

      return "All #{result[:checked]} changed executable lines in lib/ are run by the test suite.\n"
    end

    uncovered = result[:uncovered].values.sum(&:size)
    "**#{uncovered} of #{result[:checked]} changed executable lines are not run by any test.**\n\n" \
      'Add a test that runs them. If no honest test can, wrap them in `# :nocov:` ... `# :nocov:` ' \
      "and give the reason on the opening marker or in a comment just above it; the reviewer sees it here.\n"
  end

  def section(out, title, entries_by_file)
    return if entries_by_file.empty?

    out << "#{title}\n"
    entries_by_file.each { |file, entries| out << code_block(file, entries) }
  end

  def annotations(result)
    (uncovered_annotations(result[:uncovered]) + no_reason_annotations(result[:no_reason])).first(MAX_ANNOTATIONS)
  end

  # A workflow-command property value: `,` and `:` end it and a newline ends the
  # command, so escape them (and `%`, the escape character) the way @actions/core does.
  PROPERTY_ESCAPES = { '%' => '%25', "\r" => '%0D', "\n" => '%0A', ':' => '%3A', ',' => '%2C' }.freeze

  def escape_property(value)
    value.to_s.gsub(/[%\r\n:,]/, PROPERTY_ESCAPES)
  end

  def uncovered_annotations(uncovered)
    uncovered.flat_map do |file, entries|
      entries.map(&:first).slice_when { |a, b| b != a + 1 }.map do |r|
        "::error file=#{escape_property(file)},line=#{r.first},endLine=#{r.last},title=Not covered by tests::" \
          "Changed line#{'s' if r.size > 1} #{r.first}#{"-#{r.last}" if r.size > 1} never ran in the test suite"
      end
    end
  end

  def no_reason_annotations(no_reason)
    no_reason.flat_map do |file, entries|
      entries.filter_map do |n, text|
        next unless text.match?(NOCOV)

        "::error file=#{escape_property(file)},line=#{n},title=nocov without a reason::" \
          'Say why no test can run this block'
      end
    end
  end

  def ref!(ref)
    raise ArgumentError, "not a commit SHA, HEAD or HEAD^1: #{ref.inspect}" unless ref.is_a?(String) && ref.match?(REF)

    ref
  end

  # Argument-vector form: no shell sees these arguments. Callers pass refs
  # through ref! and end the arguments with `--` before any pathspec.
  def git(*args)
    out, err, status = Open3.capture3('git', *args)
    raise "git #{args.join(' ')} failed: #{err}" unless status.success?

    out
  end

  def main(argv)
    opts, files = parse_args(argv)
    result = run(opts[:base], opts[:head], files)
    puts report(result)
    annotations(result).each { |a| warn a }
    failed?(result) ? 1 : 0
  rescue StandardError => e
    warn "::error title=Changed-lines coverage::#{e.class}: #{e.message}"
    2
  end

  def parse_args(argv)
    opts = { base: 'HEAD^1', head: 'HEAD' }
    files = OptionParser.new do |o|
      o.banner = 'usage: changed_lines_coverage.rb [--base REF] [--head REF] RESULTSET...'
      o.on('--base REF') { |v| opts[:base] = v }
      o.on('--head REF') { |v| opts[:head] = v }
    end.parse(argv)
    raise ArgumentError, 'no .resultset.json given' if files.empty?

    [opts, files]
  end

  def run(base, head, resultsets)
    ref!(base)
    ref!(head)
    check(
      changed: changed_lines(base, head),
      coverage: load_coverage(resultsets).tap { |c| assert_measured!(c) },
      read_source: ->(file) { git('show', "#{head}:#{file}", '--') }
    )
  end
end

exit ChangedLinesCoverage.main(ARGV.dup) if $PROGRAM_NAME == __FILE__
