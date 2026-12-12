package Perlier::Formatter;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Turns a tree-sitter-perl syntax tree into a Perlier::Doc. Every rule
# here only decides *where* a layout may break; whether it does is up to
# Perlier::Printer.
#
# Same code, same output: nodes without a rule of their own are printed
# token by token, spaced by the kinds of the tokens, never by the source
# (generic printing). Only what cannot be formatted safely (parse errors,
# heredocs, some comments) keeps the original text of its statement.

use Perlier::Doc qw(:all);
use Perlier::Format::Node qw(kids is_tok inside);
use Perlier::Format::Literal qw(%VERBATIM);
use Perlier::Format::Statements qw(heredoc_positions);

# The rules for kinds of nodes, by topic; their methods are the formatter's
use parent qw(
  Perlier::Format::Statements Perlier::Format::Generic Perlier::Format::Literal
  Perlier::Format::Call Perlier::Format::Binary Perlier::Format::List
  Perlier::Format::BareList Perlier::Format::Postfix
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
# keep: the statements to leave as written, by Perlier::Formatter::key.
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

# --- declarations and control flow -----------------------------------------

# Signature (or prototype) and attributes after `sub`/`sub NAME`.
sub _sub_parts($self, $n, $mode, %opt) {
  my @out;
  my $gap = ' ';
  for my $k (kids($n)) {
    my $t = $k->type;
    if    ($t eq 'block')     { push @out, ' ', $self->block($k, $mode, %opt) }
    elsif ($t eq 'signature') {
      # A hugged sub keeps its signature on the line, like Prettier's
      # parameters of a hugged function: if it does not fit, nothing is hugged.
      push @out, $gap, $opt{break} ? flat_doc($self->fmt($k)) : $self->fmt($k);
    }
    elsif (!@out && !$k->is_named) { push @out, $k->text }    # sub, method
    elsif (is_tok($k, ':'))   { push @out, ' :' }
    elsif (is_tok($k, ';'))   { push @out, ';' }    # sub f($$);
    elsif ($t eq 'attrlist')  { push @out, $k->text }
    else                      { push @out, $gap, $self->fmt($k) }
    # As Prettier's function add(x) and function (x): the parameters of a
    # named sub follow its name, those of an anonymous one a space
    $gap = $t eq 'bareword' ? '' : ' ';
  }
  return \@out;
}

sub anon_sub($self, $n, %opt) {
  return $self->_sub_parts($n, 'flat_ok', %opt);
}

$PRINTER{anonymous_subroutine_expression} = sub ($self, $n) {
  $self->anon_sub($n);
};
$PRINTER{subroutine_declaration_statement} = sub ($self, $n) {
  return $self->_sub_parts($n, 'always');
};
$PRINTER{method_declaration_statement} =
  $PRINTER{subroutine_declaration_statement};
$PRINTER{anonymous_method_expression} =
  $PRINTER{anonymous_subroutine_expression};

# if/unless/elsif/else: `} elsif (...) {` and `} else {` cuddled.
sub _conditional($self, $n) {
  my @out;
  my @kids = kids($n);
  while (my $k = shift @kids) {
    my $t = $k->type;
    if (is_tok($k, '(')) {
      my @cond;
      push @cond, shift @kids while @kids && !is_tok($kids[0], ')');
      shift @kids;
      die { unformattable => 'condition' } if @cond != 1;
      push @out,
        ' ',
        group([
          '(',
          indent([softline(), $self->fmt($cond[0])]),
          softline(),
          ')',
        ]);
    } elsif ($t eq 'block') {
      push @out, ' ', $self->block($k, 'always');
    } elsif ($k->is_named && ($t eq 'elsif' || $t eq 'else')) {
      push @out, ' ', $self->_conditional($k);
    } elsif (!$k->is_named) {
      push @out, $k->text;
    } else {
      die { unformattable => "unexpected $t in if" };
    }
  }
  return \@out;
}
$PRINTER{conditional_statement} = \&_conditional;
$PRINTER{elsif} = \&_conditional;
$PRINTER{else} = \&_conditional;

$PRINTER{loop_statement} = \&_conditional;

# for my $x (LIST) {...}: the list breaks like a call's arguments. The
# variables of `for my ($k, $v) (%h)` stay on the line.
$PRINTER{for_statement} = sub ($self, $n) {
  my @kids = kids($n);
  my ($open) = grep { is_tok($kids[$_], '(') } reverse 0 .. $#kids;
  my ($close) = grep { is_tok($kids[$_], ')') } reverse 0 .. $#kids;
  return $self->generic($n)
    if !defined $open ||
      $close < $open ||
      $kids[-1]->type ne 'block' ||
      grep { $_->type eq 'comment' } @kids[0 .. $open];
  my $head = '';
  for my $k (@kids[0 .. $open - 1]) {
    my $tight =
      $head eq '' || $head =~ /\($/ || is_tok($k, ',') || is_tok($k, ')');
    $head .= ($tight ? '' : ' ') . $k->text;
  }
  return [
    $head,
    ' ',
    $self->list_doc(
      '(',
      ')',
      [@kids[$open + 1 .. $close - 1]],
      trailing_comma => 1,
      hug => 1,
    ),
    ' ',
    $self->block($kids[-1], 'always'),
  ];
};

sub _kw_block($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 2 || $kids[1]->type ne 'block';
  return [$kids[0]->text, ' ', $self->block($kids[1], 'flat_ok')];
}
$PRINTER{do_expression} = \&_kw_block;
$PRINTER{eval_expression} = \&_kw_block;

# use Module VERSION LIST;
$PRINTER{use_statement} = sub ($self, $n) {
  my @list = grep { !is_tok($_, ';') } kids($n);
  my @head = splice @list, 0, 2;
  # A version follows the module without a comma, a list's first item with one
  push @head, shift @list
    if @list &&
      $list[0]->type =~ /^(?:number|version)$/ &&
      !(@list > 1 && is_tok($list[1], ','));
  my $head = join ' ', map { $_->text } @head;
  return [$head, ';'] if !@list;
  return [$self->bare_list_doc($head, \@list), ';'];
};

# my ($a, @b): the list breaks like any other.
$PRINTER{variable_declaration} = sub ($self, $n) {
  my @kids = kids($n);
  # my ($x) :shared: attributes are rare enough for generic printing
  return $self->generic($n)
    if !grep { is_tok($_, '(') } @kids or !is_tok($kids[-1], ')');
  my @head;
  push @head, (shift @kids)->text while @kids && !is_tok($kids[0], '(');
  return [
    join(' ', @head),
    ' ',
    $self->list_doc('(', ')', [inside($n, '(', ')')], trailing_comma => 1),
  ];
};

1;
