package Perlier::Formatter;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Turns a tree-sitter-perl syntax tree into a Perlier::Doc. Every rule
# (in the Perlier::Format:: roles) only decides *where* a layout may
# break; whether it does is up to Perlier::Printer.
#
# Same code, same output: nodes without a rule of their own are printed
# token by token, spaced by the kinds of the tokens, never by the source
# (generic printing). Only what cannot be formatted safely (parse errors,
# heredocs, some comments) keeps the original text of its statement.

use Perlier::Doc qw(:all);
use Perlier::Format::Literal qw(%VERBATIM);
use Perlier::Format::Statements qw(heredoc_positions);

# The rules for kinds of nodes, by topic; their methods are the formatter's
use parent qw(
  Perlier::Format::Statements Perlier::Format::Generic Perlier::Format::Literal
  Perlier::Format::Call Perlier::Format::Binary Perlier::Format::List
  Perlier::Format::BareList Perlier::Format::Postfix Perlier::Format::Control
);

# Printers that place comments among their children themselves. Any other
# node with a comment as a direct child is printed generically, which
# keeps the comment where it was relative to its neighbours.
my %COMMENT_AWARE = map { $_ => 1 } qw(
  source_file block block_statement function_call_expression
  func1op_call_expression postfix_conditional_expression postfix_loop_expression
  postfix_for_expression method_call_expression quoted_word_list
  anonymous_array_expression anonymous_hash_expression parenthesized_expression
  signature binary_expression lowprec_logical_expression equality_expression
  relational_expression return_expression
);

my %STATEMENTS = map { $_ => 1 } qw(source_file block);

# trailing_comma, bracket_spacing: Prettier's options of those names.
# keep: the statements to leave as written, by Perlier::Format::Node::key.
sub new($class, %opt) {
  return bless {
    src => $opt{src},
    trailing_comma => $opt{trailing_comma} // !!1,
    bracket_spacing => $opt{bracket_spacing} // !!1,
    keep => $opt{keep} // {},
    verbatim => [],
  }, $class;
}

# The lines after __END__ or __DATA__, as written: perl reads them as data
sub data_section($self) {
  return $self->{data_section};
}

# Regions left as written, for the report: [reason, first row, last row].
sub verbatim_regions($self) {
  my %seen;
  return grep { !$seen{join ',', @$_}++ } @{$self->{verbatim}};
}

sub format_tree($self, $root) {
  $self->{heredocs} //= heredoc_positions($root);
  my $doc = eval { [$self->statements($root), hardline()] };
  return $doc if $doc;
  my $err = $@;
  die $err if ref $err ne 'HASH';
  # Not even the statements of the file could be told apart.
  $self->{verbatim} = [[$err->{unformattable}, 1, $root->end_row + 1]];
  delete $self->{data_section};
  return $self->{src};
}

# Some of the statements of $list (the file or a block), from its children
# @$kids on, as statements() prints them; undef if they cannot be told
# apart. $root is the tree's.
sub format_statements($self, $root, $list, $kids) {
  $self->{heredocs} //= heredoc_positions($root);
  my $doc = eval { $self->statements($list, kids => $kids) };
  return $doc if $doc;
  die $@ if ref $@ ne 'HASH';
  return undef;
}

# --- dispatch -------------------------------------------------------------

my %PRINTER = (
  Perlier::Format::Statements::printers(),
  Perlier::Format::Literal::printers(),
  Perlier::Format::Call::printers(),
  Perlier::Format::Binary::printers(),
  Perlier::Format::List::printers(),
  Perlier::Format::BareList::printers(),
  Perlier::Format::Postfix::printers(),
  Perlier::Format::Control::printers(),
);

# Alternative layouts format the same node again (a hugged last item, a
# list below its head): each node's doc is made once. Docs are values, so
# sharing them is safe; a refusal (die) is not cached and recurs.
sub fmt($self, $n) {
  return $n->text if !$n->is_named;
  my $key = $n->start_char . ':' . $n->end_char . ':' . $n->type;
  return $self->{memo}{$key} //= $self->_fmt($n);
}

sub _fmt($self, $n) {
  my $type = $n->type;
  if ($type eq 'pod' || $type eq 'heredoc_content' || $type eq 'data_section') {
    die { unformattable => "$type inside an expression" };
  }
  return $self->leaf_text($n) if $VERBATIM{$type} || !$n->child_count;
  # Some nodes own text outside their children (-bareword): keep whole.
  return $self->leaf_text($n) if !$n->children_cover;
  my $printer = $PRINTER{$type};
  if (
    $printer &&
    !$COMMENT_AWARE{$type} &&
    grep { $_->type eq 'comment' } $n->child_nodes
  ) {
    $printer = undef;
  }
  return $printer ? $printer->($self, $n) : $self->generic($n);
}

# Types printed by rules of their own, or as written
sub has_printer($type) {
  return !!($PRINTER{$type} || $VERBATIM{$type});
}

1;
