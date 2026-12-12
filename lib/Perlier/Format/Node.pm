package Perlier::Format::Node;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# What every part of the formatter asks of syntax tree nodes: where they
# are, what they hold, which text they were written as.

use Exporter 'import';
our @EXPORT_OK = qw(
  key kids is_tok last_row written lines inside do_loop_condition
);

# What names a node across formatters of the same source
sub key($n) {
  return $n->start_char . ':' . $n->end_char;
}

# Children in source order. Heredoc bodies are not among them: they are
# printed with their tokens.
sub kids($n) {
  return grep { $_->type ne 'heredoc_content' } $n->child_nodes;
}

sub is_tok($n, $text) {
  return !$n->is_named && $n->text eq $text;
}

sub last_row($n) {
  # A node ending with its newline ends on the row before.
  my $row = $n->end_row;
  return $row > $n->start_row && $n->end_column == 0 ? $row - 1 : $row;
}

# The text of the nodes from $first to $last. A statement the grammar
# closes with a made-up token, as `)`, ends where that token was put: after
# the whitespace that follows the code. POD keeps all its text.
sub written($src, $first, $last, %opt) {
  my $text = substr $src,
    $first->start_char,
    $last->end_char - $first->start_char;
  my $end = $opt{keep_space} ? qr/\n\z/ : qr/\s+\z/;
  return $text =~ s/$end//r;
}

# The first and last line of that text, counted from 1
sub lines($src, $first, $last = $first) {
  my $rows = written($src, $first, $last) =~ tr/\n//;
  return ($first->start_row + 1, $first->start_row + 1 + $rows);
}

# Children strictly between the first $open and the last $close token.
sub inside($n, $open, $close) {
  my @kids = kids($n);
  my ($from) = grep { is_tok($kids[$_], $open) } 0 .. $#kids;
  my ($to) = grep { is_tok($kids[$_], $close) } reverse 0 .. $#kids;
  return if !defined $from || !defined $to || $to <= $from;
  return @kids[$from + 1 .. $to - 1];
}

# The parenthesized condition of do {...} while (COND), a loop's as that of
# while (COND) {...}
sub do_loop_condition($n) {
  my $loop = $n->parent;
  return !!0
    if $n->type ne 'parenthesized_expression' ||
      !$loop ||
      $loop->type ne 'postfix_loop_expression';
  my ($body) = grep { $_->type ne 'comment' } kids($loop);
  my @inner = inside($n, '(', ')');
  return (
    $body->type eq 'do_expression' &&
    @inner == 1 &&
    $inner[0]->type ne 'comment'
  );
}

1;
