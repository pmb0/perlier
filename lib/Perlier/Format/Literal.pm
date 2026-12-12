package Perlier::Format::Literal;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Literals: what is printed as written (strings, regexps, numbers,
# heredocs), and the few literals perlier lays out itself (qw lists,
# format pictures). A role of Perlier::Formatter: its methods are the
# formatter's.

use Exporter 'import';
our @EXPORT_OK = qw(
  %VERBATIM multiline_literal holds_multiline_literal starts_multiline_literal
  qw_parts
);

use Perlier::Doc qw(:all);
use Perlier::Format::Node qw(kids);

my %PRINTER;

# Leaves of the syntax that are printed exactly as written: their insides
# are whitespace-significant or not understood by the grammar at all.
our %VERBATIM = map { $_ => 1 } qw(
  comment pod string_literal interpolated_string_literal match_regexp
  substitution_regexp quoted_regexp transliteration_expression command_string
  heredoc_token command_heredoc_token heredoc_content data_section number
  version prototype attrlist fileglob_expression unterminated_quote ERROR
);

sub leaf_text($self, $n) {
  if ($n->type eq 'ERROR' || $n->is_missing) {
    die { unformattable => 'parse error' };
  }
  return _single_quoted($n) // $n->text;
}

# As Perl::Critic's ProhibitInterpolationOfLiterals: "..." that interpolates
# and escapes nothing is '...', so that a double quote says it does
sub _single_quoted($n) {
  return undef if $n->type ne 'interpolated_string_literal';
  return $n->text =~ /\A"([^\$\@\\'"]*)"\z/ ? "'$1'" : undef;
}

# qr{\n...}x, "a\n b": a literal over several lines, printed as written
sub multiline_literal($n) {
  return !!0 if index($n->text, "\n") < 0;
  return (
    $VERBATIM{$n->type} ||
    ($n->type eq 'quoted_word_list' && !qw_parts($n))
  );
}

sub holds_multiline_literal($item) {
  my @todo = grep { index($_->text, "\n") >= 0 } @{$item->{parts}};
  while (my $n = shift @todo) {
    return !!1 if multiline_literal($n);
    push @todo, grep { index($_->text, "\n") >= 0 } kids($n)
      if !$VERBATIM{$n->type};
  }
  return !!0;
}

# $s =~ s{\n...}{...}: the right side of a binding that is such a literal
sub starts_multiline_literal($n) {
  return !!1 if multiline_literal($n);
  my @kids = grep { $_->type ne 'comment' } kids($n);
  return (
    $n->type eq 'binary_expression' &&
    @kids == 3 &&
    multiline_literal($kids[2])
  );
}

# format NAME =, then its picture lines as written, from column 0
$PRINTER{format_statement} = sub ($self, $n) {
  my @kids = kids($n);
  my $content = pop @kids;
  my @lines = split /\n/, $content->text;
  shift @lines; # the rest of the line after `=`
  return [
    join(' ', map { $_->text } @kids),
    literalline(),
    join_docs(literalline(keep_space => 1), @lines),
  ];
};

# qw(...) as Prettier's arrays of numbers: on one line if it fits, else
# filled, as many words per line as fit, the closing delimiter on a line of
# its own. Perl splits the words at any run of whitespace, and reads a `#`
# among them as a word.
sub word_list($self, $n, %opt) {
  my $qw = qw_parts($n) // return $self->leaf_text($n);
  my ($head, $close, $words) = @$qw{qw(head close words)};
  return "$head$close" if !@$words;
  return group(
    [
      $head,
      indent([softline(), fill(@{join_docs(line(), @$words)})]),
      softline(),
      $close,
    ],
    break => !!$opt{expanded},
  );
}

$PRINTER{quoted_word_list} = sub ($self, $n) { $self->word_list($n) };

# `qw` with its delimiters and words; undef for one to keep as written
sub qw_parts($n) {
  my (undef, $open, @rest) = kids($n);
  my $close = pop @rest;
  return undef
    if !$close ||
      $close->is_named ||
      grep { $_->type ne 'string_content' } @rest;
  # `qw #...`: a comment, the delimiter follows on a later line
  return undef if $open->is_named;
  my $text = $n->text;
  my $from = $n->start_char;
  my $inner = substr $text,
    $open->end_char - $from,
    $close->start_char - $open->end_char;
  # Perl's own whitespace (isSPACE); any other character belongs to a word
  my @words = grep { length } split /[ \t\n\x0B\f\r]+/, $inner;
  # qw(a\ ) must not become qw(a\), where `\)` escapes the delimiter
  return undef if @words && $words[-1] =~ /(?<!\\)(?:\\\\)*\\\z/;
  return {
    # qw xa bx: a word character as delimiter needs the space
    head => 'qw' . ($open->text =~ /\w/ ? ' ' : '') . $open->text,
    close => $close->text,
    words => \@words,
  };
}

# This module's rules, by node type, for Perlier::Formatter's dispatch
sub printers() {
  return %PRINTER;
}

# The types among them whose printers place comments among their children
# themselves
sub comment_aware() {
  return qw(quoted_word_list);
}

1;
